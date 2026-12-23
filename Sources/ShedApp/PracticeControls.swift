import AVFoundation
import AppKit
import ShedAudio
import ShedCore
import SwiftUI

protocol PracticeInput: AnyObject {
  var inputRunning: Bool { get }
  func startInput() throws -> Bool
  func stopInput()
  func restartOnDropout(_ enabled: Bool)
  func inputLevels() -> [InputLevel]
}
extension Player: PracticeInput {}

/// Owns the microphone for the features that listen to it. It runs while any of
/// them is on. What it hears stays in memory for a few seconds at most.
@MainActor @Observable final class MicControl {
  enum Use { case restart, timing }
  /// What the practice timer shows. It changes once a second at most.
  struct Summary: Equatable {
    var elapsed = 0, playing = 0, percent = 0
  }
  static let idleKey = "idleAlertMinutes"

  private weak var input: (any PracticeInput)?
  private(set) var pending: Task<Void, Never>?
  private(set) var uses = Set<Use>()
  var enabled: Bool { uses.contains(.restart) }
  var timing: Bool { uses.contains(.timing) }
  var bluetooth = false
  var armed = false
  var signalPresent = false
  var message = ""
  /// The practice session under way, or the last one.
  private(set) var summary: Summary?
  @ObservationIgnored private var time = PracticeTime()
  /// How much of the session its day’s total already holds.
  @ObservationIgnored private var logged = PracticeLog.Day()
  /// Changes when the totals do.
  private(set) var logChanges = 0
  /// The last attempt to save the totals failed. The next one includes its time.
  private(set) var logFailed = false
  let log: PracticeLog
  /// Keeps the timer and its alert running while another app is in front.
  @ObservationIgnored private var activity: (any NSObjectProtocol)?
  @ObservationIgnored var idleMinutes: () -> Int = {
    UserDefaults.standard.integer(forKey: MicControl.idleKey)
  }
  @ObservationIgnored var alert: () -> Void = { NSSound(named: "Glass")?.play() }

  init(log: PracticeLog = .standard()) { self.log = log }

  func stop() {
    if timing { record() }
    pending?.cancel()
    pending = nil
    input?.stopInput()
    input = nil
    uses = []
    bluetooth = false
    armed = false
    signalPresent = false
    message = ""
    rest()
  }
  private func rest() {
    if let activity { ProcessInfo.processInfo.endActivity(activity) }
    activity = nil
  }

  /// Moves the time since the last call into today’s total.
  private func record() {
    let now = PracticeLog.Day(elapsed: Int(time.elapsed), playing: Int(time.playing))
    guard now != logged else { return }
    do {
      try log.add(.init(elapsed: now.elapsed - logged.elapsed, playing: now.playing - logged.playing))
      logged = now
      logFailed = false
      logChanges += 1
    } catch { logFailed = true }
  }
  func clearLog() {
    do {
      try log.clear()
      logFailed = false
    } catch { logFailed = true }
    logChanges += 1
  }

  /// Takes in the latest levels and notices an input that went away.
  func update() {
    guard let input else { return }
    if timing {
      for level in input.inputLevels() { time.hear(level) }
      publish()
      let minutes = idleMinutes()
      if minutes > 0 && time.pauseReached(Double(minutes) * 60) { alert() }
    }
    if !input.inputRunning {
      stop()
      message = "Input changed. Check Sound settings and enable the mic again."
    }
  }
  private func publish() {
    let next = Summary(
      elapsed: Int(time.elapsed), playing: Int(time.playing),
      percent: Int((100 * time.share).rounded()))
    guard summary?.elapsed != next.elapsed else { return }
    summary = next
    // A crash loses a minute at most.
    if next.elapsed - logged.elapsed >= 60 { record() }
  }

  func toggle(
    _ device: any PracticeInput, for use: Use = .restart,
    permission: @escaping @MainActor () async -> Bool = {
      await AVCaptureDevice.requestAccess(for: .audio)
    }
  ) {
    if uses.contains(use) {
      update()
      guard uses.contains(use) else { return }  // The input had gone away.
      if use == .timing { record() }
      uses.remove(use)
      if uses.isEmpty { return stop() }
      if use == .timing { rest() } else { listen() }
      return
    }
    if use == .timing {
      time = PracticeTime()
      logged = .init()
      summary = nil
    }
    start(use, on: device, permission: permission)
  }
  /// Keeps a practice session going in the next song.
  func continueTiming(from previous: MicControl, on device: any PracticeInput) {
    previous.update()
    if previous.timing { previous.record() }
    time = previous.time
    logged = previous.logged
    summary = previous.summary
    guard previous.timing else { return }
    previous.stop()
    start(.timing, on: device) { true }
  }

  private func start(
    _ use: Use, on device: any PracticeInput, permission: @escaping @MainActor () async -> Bool
  ) {
    uses.insert(use)
    if use == .timing && activity == nil {
      activity = ProcessInfo.processInfo.beginActivity(
        options: .userInitiatedAllowingIdleSystemSleep, reason: "Timing a practice session")
    }
    if let input {
      // Levels from before the session are not part of it.
      if use == .timing { _ = input.inputLevels() } else { listen() }
      return
    }
    message = ""
    guard pending == nil else { return }
    pending = Task { [weak self, weak device] in
      let allowed = await permission()
      guard !Task.isCancelled, let self else { return }
      pending = nil
      guard allowed else {
        stop()
        message = "Allow Shedcraft in System Settings → Privacy & Security → Microphone."
        return
      }
      guard let device else { return stop() }
      do {
        bluetooth = try device.startInput()
        input = device
        listen()
      } catch {
        stop()
        message = "Could not start raw input. Check Sound settings and try again."
      }
    }
  }
  private func listen() {
    input?.restartOnDropout(enabled)
    if !enabled {
      armed = false
      signalPresent = false
    }
  }
}

struct PracticeControls: View {
  let s: Session
  @State private var open = false
  private func setting<T>(_ key: WritableKeyPath<PracticeConfig, T>) -> Binding<T> {
    Binding(
      get: { s.p.resolvedPractice[keyPath: key] },
      set: { value in
        s.edit { project in
          var config = project.resolvedPractice
          config[keyPath: key] = value
          project.practice = config
        }
      })
  }
  var body: some View {
    HStack(spacing: 2) {
      MicToggle(s: s)
      Button {
        open.toggle()
      } label: {
        Image(
          systemName: s.mic.bluetooth || !s.mic.message.isEmpty
            ? "exclamationmark.triangle.fill" : "chevron.down"
        )
        .foregroundStyle(s.mic.bluetooth || !s.mic.message.isEmpty ? Color.cue : .ink)
      }.accessibilityLabel("Mic Auto-Restart settings")
        .tip(
          "Mic Auto-Restart",
          s.mic.message.isEmpty
            ? "Set the target, dropout and restart count-in." : s.mic.message
        )
        .popover(isPresented: $open) {
          VStack(alignment: .leading, spacing: 12) {
            Text("Mic Auto-Restart").font(.headline)
            MicNotice(mic: s.mic)
            details
          }.padding(16).frame(width: 280)
        }
    }
  }

  @ViewBuilder private var details: some View {
    let mic = s.mic
    let config = s.p.resolvedPractice
    if mic.enabled && mic.message.isEmpty {
      if !s.p.loop || !s.playing {
        Text("Play a loop to listen for notes.")
      } else {
        Text(mic.armed ? "Armed" : "Listening for two notes…")
      }
    }
    Text("Speakers work, but headphones are more exact.").font(.callout).foregroundStyle(.secondary)
    if s.hasStems {
      Picker("Target", selection: setting(\.target)) {
        Text("Whole loop").tag(StemKind?.none)
        ForEach(s.p.stems.map(\.kind), id: \.self) { kind in
          Text(kind.rawValue.capitalized).tag(Optional(kind))
        }
      }
    } else {
      Text("Target · Whole loop").foregroundStyle(.secondary)
    }
    LabeledContent("Dropout") {
      ScrubValue.linear(
        "Dropout", String(format: "%.1f beats", config.holdBeats),
        value: setting(\.holdBeats), range: 0.5...4, step: 0.5, reset: 1.5, perPoint: 0.04
      )
      .frame(width: 90)
    }
    LabeledContent("Restart count-in") {
      ScrubValue.integer(
        "Restart count-in", "\(config.countIn) beats",
        value: setting(\.countIn), range: 1...4, reset: 2
      ).frame(width: 90)
    }
  }
}

/// Times a practice session and shows how much of it was spent playing.
struct PracticeTimer: View {
  let s: Session
  @AppStorage(MicControl.idleKey) private var idle = 0
  @State private var open = false

  var body: some View {
    let mic = s.mic
    HStack(spacing: 2) {
      Toggle(isOn: Binding(get: { mic.timing }, set: { _ in s.perform(.practice) })) {
        HStack(spacing: 5) {
          Image(systemName: "timer")
          Text(mic.timing ? "\(mic.summary?.percent ?? 0)%" : "Practice").monospacedDigit()
        }
      }
      .toggleStyle(DeckToggle(color: .cycle))
      .accessibilityLabel("Practice session")
      .tip(
        "Practice session",
        "Listens for your playing and shows how much of the session you spent on it.",
        keys: ["⇧⌘P"])
      Button {
        open.toggle()
      } label: {
        Image(systemName: "chevron.down").foregroundStyle(Color.ink)
      }
      .accessibilityLabel("Practice session details")
      .tip("Practice session", "See your playing time and set an idle alert.")
      .popover(isPresented: $open) { PracticeSummary(mic: mic, idle: $idle) }
    }
    // Stopping is when the result matters.
    .onChange(of: mic.timing) { _, timing in if !timing && mic.summary != nil { open = true } }
  }
}

struct PracticeSummary: View {
  let mic: MicControl
  @Binding var idle: Int

  static func clock(_ seconds: Int) -> String {
    let minutes = String(format: "%d:%02d", seconds / 60 % 60, seconds % 60)
    return seconds < 3600 ? minutes : String(
      format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(mic.timing || mic.summary == nil ? "Practice session" : "Last practice session")
        .font(.headline)
      MicNotice(mic: mic)
      if let summary = mic.summary {
        VStack(alignment: .leading, spacing: 5) {
          HStack(alignment: .firstTextBaseline) {
            Text("\(summary.percent)%").font(.system(size: 27, weight: .bold))
            Text("playing").foregroundStyle(.secondary)
            Spacer()
            Text("\(Self.clock(summary.playing)) of \(Self.clock(summary.elapsed))")
          }.monospacedDigit()
          ProgressView(value: Double(summary.percent), total: 100).tint(.cycle)
        }
        .accessibilityElement(children: .combine)
      } else {
        Text(mic.timing ? "Listening…" : "Start a session to see how much of it you spend playing.")
      }
      Picker("Idle alert", selection: $idle) {
        Text("Off").tag(0)
        ForEach([1, 2, 3, 5, 10, 15], id: \.self) { Text("After \($0) min").tag($0) }
      }
      .tip("Idle alert", "Plays a sound when you haven’t played for this long.")
      Text("Rests under \(Int(PracticeTime.rest)) seconds count as playing. Speakers work, but headphones are more exact.")
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      PracticeHistory(mic: mic)
    }.padding(16).frame(width: 280)
  }
}

/// How long each day’s sessions were and how much of them was playing, a week at a time.
struct PracticeHistory: View {
  let mic: MicControl
  @State private var weeksBack = 0
  @State private var week: PracticeLog.Week?
  @State private var unreadable = false
  @State private var clearing = false
  private static let height = 44.0

  private static func time(_ seconds: Int) -> String {
    Duration.seconds(seconds).formatted(
      .units(allowed: [.hours, .minutes], width: .narrow, fractionalPart: .hide(rounded: .down)))
  }
  private func load() {
    week = try? mic.log.week(weeksBack)
    unreadable = week == nil
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if let week, week.hasEarlier || weeksBack > 0 || week.total.elapsed > 0 {
        Divider()
        HStack(spacing: 4) {
          Text(title(week)).font(.headline)
          Spacer()
          step("Earlier week", "chevron.left", by: 1).disabled(!week.hasEarlier)
          step("Later week", "chevron.right", by: -1).disabled(weeksBack == 0)
        }
        bars(week)
        HStack {
          Text("\(Self.time(week.total.playing)) playing of \(Self.time(week.total.elapsed))")
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
          Spacer()
          clear
        }
      }
      if mic.logFailed || unreadable {
        HStack {
          Text(unreadable ? "Could not read your practice history." : "Could not save your practice history.")
            .fixedSize(horizontal: false, vertical: true)
          Spacer()
          if unreadable { clear }
        }
      }
    }
    .onAppear { load() }
    .onChange(of: mic.logChanges) { load() }
    .onChange(of: weeksBack) { load() }
    .alert("Clear your practice history?", isPresented: $clearing) {
      Button("Cancel", role: .cancel) {}
      Button("Clear", role: .destructive) {
        weeksBack = 0
        mic.clearLog()
      }
    } message: {
      Text("This deletes the practice time of every day from this Mac.")
    }
  }

  private var clear: some View {
    Button("Clear…") { clearing = true }.controlSize(.small)
      .accessibilityLabel("Clear practice history")
  }

  private func title(_ week: PracticeLog.Week) -> String {
    guard weeksBack > 0, let first = week.days.first, let last = week.days.last else {
      return "Last 7 days"
    }
    return (first.date..<last.date).formatted(.interval.month(.abbreviated).day())
  }

  private func step(_ name: String, _ image: String, by weeks: Int) -> some View {
    Button { weeksBack += weeks } label: { Image(systemName: image) }
      .buttonStyle(.borderless).accessibilityLabel(name)
  }

  private func bars(_ week: PracticeLog.Week) -> some View {
    let longest = Double(max(1, week.days.map(\.time.elapsed).max() ?? 0))
    return HStack(alignment: .bottom, spacing: 8) {
      ForEach(week.days, id: \.date) { day in
        VStack(spacing: 3) {
          ZStack(alignment: .bottom) {
            Rectangle().fill(.quaternary)
              .frame(height: Self.height * Double(day.time.elapsed) / longest)
            Rectangle().fill(Color.cycle)
              .frame(height: Self.height * Double(day.time.playing) / longest)
          }
          .frame(height: Self.height, alignment: .bottom)
          Text(day.date, format: .dateTime.weekday(.narrow)).font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(day.date, format: .dateTime.weekday(.wide)))
        .accessibilityValue(
          "\(Self.time(day.time.playing)) playing of \(Self.time(day.time.elapsed))")
        .help("\(Self.time(day.time.playing)) playing of \(Self.time(day.time.elapsed))")
      }
    }
  }
}

struct MicToggle: View {
  let s: Session
  var body: some View {
    let mic = s.mic
    Toggle(isOn: Binding(get: { mic.enabled }, set: { _ in s.perform(.microphone) })) {
      HStack(spacing: 5) {
        Image(systemName: mic.signalPresent ? "waveform" : "mic.fill")
        Text(mic.armed ? "Armed" : "Auto")
      }
    }.toggleStyle(DeckToggle(color: .cycle)).controlSize(.small)
      .tip(
        "Mic Auto-Restart",
        "Listens while you play and restarts the loop when you stop. Speakers work, but headphones are more exact.",
        keys: ["⇧⌘L"]
      )
      .accessibilityLabel("Mic Auto-Restart")
      .accessibilityValue(mic.signalPresent ? "Signal" : "Quiet")
  }
}

struct MicNotice: View {
  let mic: MicControl
  var body: some View {
    if mic.bluetooth {
      Label(
        "Bluetooth mic may switch playback to mono (HFP). Use a built-in or USB mic.",
        systemImage: "exclamationmark.triangle.fill"
      )
      .padding(8).background(.orange.opacity(0.18), in: RoundedRectangle(cornerRadius: 6))
    } else if !mic.message.isEmpty {
      Text(mic.message)
    }
  }
}
