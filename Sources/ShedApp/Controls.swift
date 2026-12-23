import ShedCore
import SwiftUI

extension Color {
  static let signal = Color(red: 1, green: 0.54, blue: 0.25)
  static let cycle = Color(red: 0.32, green: 0.86, blue: 0.73)
  static let desk = adaptive(dark: 0x17191D, light: 0xFCFCFD)
  static let console = adaptive(dark: 0x23252A, light: 0xE6E9EE)
  static let ink = adaptive(dark: 0xADB5C2, light: 0x465263)
  static let cue = adaptive(dark: 0xFF914B, light: 0xA43C00)
  static let loopInk = adaptive(dark: 0x52DBBA, light: 0x006957)

  private static func adaptive(dark: Int, light: Int) -> Color {
    Color(
      nsColor: NSColor(name: nil) { appearance in
        let rgb = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        return NSColor(
          srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
          blue: CGFloat(rgb & 255) / 255, alpha: 1)
      })
  }

  private static let palette: [Color] = [
    adaptive(dark: 0x63BEEB, light: 0x005983), .loopInk,
    adaptive(dark: 0xC7ABFF, light: 0x67419E), adaptive(dark: 0xFFBF66, light: 0x884800),
    adaptive(dark: 0xFF94B3, light: 0x942851),
  ]

  static func section(_ section: SongSection, in project: Project) -> Color {
    self.section(section, in: project.sections)
  }

  static func section(_ section: SongSection, in sections: [SongSection]) -> Color {
    // Reprises share their color even if the lengths differ.
    let index = sections.firstIndex { $0.label == section.label } ?? 0
    return palette[index % palette.count]
  }
}

struct Deck: View {
  let s: Session
  @AppStorage(LayoutPreference.waveShare) private var waveShare = 0.0
  @AppStorage(LayoutPreference.equalizerHeight) private var equalizerHeight = 0.0
  var body: some View {
    GeometryReader { window in
      workspace(short: window.size.height < 760, height: window.size.height)
    }
    .frame(minWidth: 960, minHeight: 600)
    .background(Color.desk).tint(Color.signal)
  }

  private func workspace(short: Bool, height: CGFloat) -> some View {
    VStack(spacing: 0) {
      TransportBar(s: s)
      if !s.timelineSections.isEmpty {
        SectionStrip(
          s: s, sections: s.timelineSections, song: s.timeline.song, selected: s.timelineLoop
        )
        .modifier(ResultArrival(animate: s.revealing))
      } else if s.importProgress != nil {
        Color.primary.opacity(0.04).frame(height: 20).accessibilityHidden(true)
      }
      Wave(s: s, overview: true).frame(height: detailed ? 24 : 46)
        .overlay { TimelineInput(s: s, lane: .overview) }
        .tip("Song overview", "Drag the box to pan or its edges to resize. Click to seek.")
      LoopBar(s: s)
      GeometryReader { geo in
        tracks(height: geo.size.height)
      }
      if !detailed { ViewBar(s: s) }
      Divider()
      ConsoleView(
        s: s,
        equalizer: Self.equalizerHeight(
          equalizerHeight, short: short, window: height, detailed: detailed),
        range: Self.equalizerRange(window: height, detailed: detailed)
      ) { equalizerHeight = Double($0) }
      if s.job != nil || !s.playbackFailure.isEmpty || !s.stemMessage.isEmpty || !s.message.isEmpty {
        ProjectStatus(s: s)
      }
    }
  }

  /// The waveform can shrink to a strip or take most of the space, leaving the chart or
  /// piano roll room for its bar and a line.
  static func waveRange(_ height: CGFloat) -> ClosedRange<CGFloat> { span(56, height - 120) }
  /// A quarter of the space, kept between 72 and 164 points until a drag sets a share.
  static func waveHeight(_ height: CGFloat, share: Double) -> CGFloat {
    let preferred = share > 0 ? height * share : min(164, max(72, height * 0.25))
    return waveRange(height).hold(preferred)
  }

  private func tracks(height: CGFloat) -> some View {
    let wave = Self.waveHeight(height, share: waveShare)
    return VStack(spacing: 0) {
      VStack(spacing: 0) {
        HStack(spacing: 0) {
          if detailed { Color.clear.frame(width: PianoRoll.gutter, height: 1) }
          BarRuler(s: s)
        }.background(Color.console)
        Wave(s: s, overview: false)
          .overlay { TimelineInput(s: s, lane: .waveform) }
          .padding(.leading, detailed ? PianoRoll.gutter : 0)
          .frame(height: detailed ? wave : nil)
          .frame(maxHeight: detailed ? nil : .infinity)
      }
      if detailed {
        Divider()
          .overlay {
            SplitHandle(value: wave, range: Self.waveRange(height), direction: 1) {
              waveShare = Double($0 / max(1, height))
            }
          }
        VStack(spacing: 0) {
          ViewBar(s: s)
          if s.chartVisible { ChordChart(s: s) }
          if s.rollVisible { PianoRoll(s: s) }
          if s.notationVisible { Notation(s: s) }
        }.frame(maxHeight: .infinity)
      }
    }
  }

  /// From compact to tall, leaving the transport, the waveform and, when shown, a line of the
  /// chart or piano roll on screen.
  static func equalizerRange(window: CGFloat, detailed: Bool) -> ClosedRange<CGFloat> {
    span(110, window - 270 - (detailed ? 170 : 70))
  }
  static func equalizerHeight(_ saved: Double, short: Bool, window: CGFloat, detailed: Bool)
    -> CGFloat
  {
    equalizerRange(window: window, detailed: detailed)
      .hold(saved > 0 ? saved : short ? 150 : 185)
  }

  private var detailed: Bool {
    s.rollVisible || s.notationVisible
      || (s.chartVisible && (s.importProgress == nil || !s.chart.lines.isEmpty))
  }
}

struct DeckToggle: ToggleStyle {
  @Environment(\.isEnabled) private var enabled
  let color: Color

  func makeBody(configuration: Configuration) -> some View {
    Button {
      configuration.isOn.toggle()
    } label: {
      configuration.label
        .font(.system(size: 11.5, weight: .semibold))
        .padding(.horizontal, 8).frame(height: 22)
        .foregroundStyle(configuration.isOn ? Color.black : .ink)
        .background(
          configuration.isOn ? color : Color.primary.opacity(0.07),
          in: .rect(cornerRadius: 5)
        )
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain).opacity(enabled ? 1 : 0.45)
    .accessibilityAddTraits(.isToggle)
    .accessibilityValue(configuration.isOn ? "On" : "Off")
  }
}

private struct ViewBar: View {
  @Bindable var s: Session
  var body: some View {
    HStack(spacing: 8) {
      Toggle(isOn: $s.chartVisible) { Label("Chart", systemImage: "music.note.list") }
        .tip("Chord chart", "Show or hide the chart.", keys: ["C"])
      Toggle(isOn: $s.rollVisible) { Label("Piano roll", systemImage: "pianokeys") }
        .tip("Piano roll", "Double-click to add. Drag a note to move it or its right edge to resize. Delete removes the selection.", keys: ["P"])
      Toggle(isOn: $s.notationVisible) { Label("Notation", systemImage: "music.quarternote.3") }
        .tip("Notation", "Show or hide notation.", keys: ["N"])
      Spacer(minLength: 4)
      if s.chartVisible && !s.p.chords.isEmpty { ChartOptions(s: s) }
      if s.rollVisible || s.notationVisible { RollOptions(s: s) }
    }
    .controlSize(.small).toggleStyle(DeckToggle(color: Color(red: 0.77, green: 0.81, blue: 0.87)))
    .padding(.horizontal, 12).frame(height: 30).background(Color.console)
  }
}

private struct LoopBar: View {
  @Bindable var s: Session
  @State private var saving = false

  var body: some View {
    HStack(spacing: 8) {
      Toggle(isOn: s.binding(\.loop)) { Label("Loop", systemImage: "repeat") }
        .toggleStyle(DeckToggle(color: .cycle))
        .disabled(!s.p.validLoop(s.p.a, s.p.b))
        .tip("Loop", "Repeats from A to B.", keys: ["L"])
      boundary("A", frame: s.p.a, action: .start, key: "I")
      boundary("B", frame: s.p.b, action: .end, key: "O")
      Button {
        saving.toggle()
      } label: {
        Label("Save loop", systemImage: "bookmark")
      }
      .labelStyle(.iconOnly)
      .tip("Save loop", "Keep this A–B range in the project.")
      .popover(isPresented: $saving) { saveLoop }
      ScrollView(.horizontal) {
        HStack(spacing: 5) {
          ForEach(s.p.savedLoops) { loop in
            Button(loop.name) { s.select(loop.a, loop.b, fixedRange: loop.fixedRange) }
              .tip(
                loop.name,
                "Loop from \(clockTime(loop.a, rate: s.rate)) to \(clockTime(loop.b, rate: s.rate))."
              )
          }
        }
      }.scrollIndicators(.hidden).fixedSize(horizontal: false, vertical: true)
      if let part = s.alternating {
        Button {
          s.alternate(nil)
        } label: {
          HStack(spacing: 5) {
            Text(s.backingPass ? "Play" : "Listen").frame(width: 34)
            Text(part.rawValue.capitalized).bold()
            Image(systemName: "xmark").imageScale(.small)
          }.foregroundStyle(Color.loopInk)
        }
        .accessibilityLabel("Stop alternating \(part.rawValue)")
        .tip("Stop alternating", "Restore the stem mix. Mute or solo also ends alternating.")
      }
      PracticeControls(s: s)
      PracticeTimer(s: s)
      markers
      TimelineControls(s: s)
    }
    .controlSize(.small).padding(.horizontal, 12).frame(height: 30)
    .background(Color.console)
  }

  private func boundary(_ title: String, frame: SourceFrame, action: Action, key: String)
    -> some View
  {
    Button {
      s.perform(action)
    } label: {
      HStack(spacing: 5) {
        Text(title).bold().foregroundStyle(s.p.loop ? Color.loopInk : .ink)
        Text(clockTime(frame, rate: s.rate)).monospacedDigit()
      }.contentShape(Rectangle())
    }
    .buttonStyle(.plain).accessibilityLabel("Set \(title)")
    .accessibilityValue(clockTime(frame, rate: s.rate))
    .tip(action.rawValue, "Sets \(title) at the playhead.", keys: [key])
  }

  private var markers: some View {
    Menu {
      Button("Split Section at Playhead") { s.splitAtPlayhead() }
      Divider()
      Button("+ Section Marker") { s.perform(.section) }
      Button("+ Bar") { s.perform(.bar) }
      Button("+ Beat") { s.perform(.beat) }
      Section("Jump to marker") {
        ForEach(s.p.markers.sorted { $0.sourceFrame < $1.sourceFrame }) { marker in
          Button(marker.label) { s.seek(marker.sourceFrame) }
        }
      }
    } label: {
      Label("Markers", systemImage: "flag")
    }
    .fixedSize().accessibilityLabel("Add or jump to marker")
    .tip("Markers", "Add a section (⇧M), bar (M) or beat (B), or jump to a marker.")
  }

  private var saveLoop: some View {
    HStack {
      TextField("Loop name", text: $s.loopName)
      Button("Save loop") {
        s.edit { p in
          let name = s.loopName.isEmpty ? "Loop \(p.savedLoops.count + 1)" : s.loopName
          p.savedLoops.append(SavedLoop(name, p.a, p.b, fixedRange: p.fixedLoopRange))
        }
        s.loopName = ""
        saving = false
      }.disabled(!s.p.validLoop(s.p.a, s.p.b))
    }.padding(14).frame(width: 280)
  }
}

private struct ProjectStatus: View {
  let s: Session

  var body: some View {
    HStack(spacing: 8) {
      if !s.playbackFailure.isEmpty {
        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.cue)
        Text(s.playbackFailure).lineLimit(1).tip("Playback", s.playbackFailure)
        Button("Dismiss", systemImage: "xmark") { s.playbackFailure = "" }
          .labelStyle(.iconOnly).buttonStyle(.plain)
      } else if s.job != nil {
        if let progress = s.importProgress {
          ImportStatus(progress: progress, detail: s.phase, fraction: s.fraction)
        } else {
          Text(s.phase)
          ProgressView(value: s.fraction > 0 ? s.fraction : nil)
            .progressViewStyle(.linear).frame(maxWidth: 180)
        }
        Button("Cancel") { s.job?.cancel() }
      } else if !s.stemMessage.isEmpty || !s.message.isEmpty {
        let warning = !s.stemMessage.isEmpty
        let message = warning ? s.stemMessage : s.message
        Image(systemName: warning ? "exclamationmark.triangle" : "info.circle")
          .foregroundStyle(warning ? Color.signal : .ink)
        Text(message).lineLimit(1).tip("Project", message)
          .accessibilityLabel(message)
        if warning || s.libraryFailure == nil || s.location != nil {
          Button("Dismiss", systemImage: "xmark") {
            if warning { s.stemMessage = "" } else { s.message = "" }
          }.labelStyle(.iconOnly).buttonStyle(.plain)
        }
      }
      Spacer(minLength: 2)
    }
    .font(.caption).foregroundStyle(Color.ink).controlSize(.small)
    .padding(.horizontal, 12).frame(height: 26).background(Color.console)
  }
}

struct SpeedTrainer: View {
  let s: Session
  var body: some View {
    Panel {
      PanelRow(title: "Speed trainer") {
        Toggle("Speed trainer", isOn: s.binding(\.trainer)).toggleStyle(.switch)
      }
      .tip("Speed trainer", "Speeds up a loop step by step after a set number of passes.")
      Divider()
      Group {
        PanelRow(title: "Speed up by") {
          ScrubValue.integer(
            "Speed up by", "\(s.p.step)%", value: s.binding(\.step), range: 1...10, reset: 5
          ).frame(width: 90)
        }
        PanelRow(title: "Every") {
          ScrubValue.integer(
            "Passes per step", s.p.passes == 1 ? "1 pass" : "\(s.p.passes) passes",
            value: s.binding(\.passes), range: 1...100, reset: 3
          ).frame(width: 90)
        }
        PanelRow(title: "Up to") {
          ScrubValue.integer(
            "Target speed", "\(s.p.target)%", value: s.binding(\.target), range: 25...200,
            reset: 100
          ).frame(width: 90)
        }
      }.disabled(!s.p.trainer)
      if s.p.trainer && !s.p.loop {
        Button {
          s.edit { $0.loop = true }
        } label: {
          Text("Turn on Loop").frame(maxWidth: .infinity)
        }.disabled(!s.p.validLoop(s.p.a, s.p.b))
      }
    }
  }
}

private struct TimelineControls: View {
  let s: Session

  var body: some View {
    HStack(spacing: 6) {
      Button("Zoom out", systemImage: "minus.magnifyingglass") { s.zoomTime(0.5) }
        .tip("Zoom out", "Scroll to pan. Pinch or ⌘/⌥-scroll to zoom at the pointer.", keys: ["⌘−"])
      Button("Zoom in", systemImage: "plus.magnifyingglass") { s.zoomTime(2) }
        .tip("Zoom in", "Zoom around the playhead or the center of the view.", keys: ["⌘+"])
      Button("Fit A–B", systemImage: "arrow.left.and.right.square") {
        s.timeline.fit(s.p.a..<s.p.b)
      }.tip("Fit A–B", "Zoom to the selected loop.", keys: ["Z"])
      Button("Restore view", systemImage: "arrow.uturn.backward") {
        s.timeline.restore()
      }.disabled(s.timeline.previous == nil)
        .tip("Restore view", "Return to the view before fitting A–B.", keys: ["X"])
      Toggle(
        isOn: Binding(
          get: { s.timeline.follows && !s.timeline.paused },
          set: { _ in s.timeline.toggleFollow(s.frame) })
      ) {
        Label("Follow", systemImage: s.timeline.paused ? "pause.fill" : "arrow.right.to.line")
      }.toggleStyle(DeckToggle(color: .cycle))
        .tip("Follow playhead", "Panning pauses follow until playback starts again.", keys: ["F"])
    }.labelStyle(.iconOnly)
  }
}
