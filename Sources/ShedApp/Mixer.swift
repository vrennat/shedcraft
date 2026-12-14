import AppKit
import ShedAnalysis
import ShedAudio
import ShedCore
import SwiftUI
import UniformTypeIdentifiers

struct EnginePicker: View {
  let label: String
  @Binding var selection: StretchEngine
  var body: some View {
    Picker(label, selection: $selection) {
      ForEach(StretchEngine.allCases, id: \.self) { Text($0.rawValue).tag($0) }
    }
  }
}

extension Session {
  var monitor: Project {
    var result = p
    result.beatGrid = timing
    if missingStems { result.stems = [] }
    return result
  }
  var missingStems: Bool { p.stems.contains { assets[$0.id] == nil } }
  var audio: StemAudio {
    var current = StemAudio()
    for stem in p.stems { current[stem.id] = assets[stem.id]?.pcm }
    return current
  }

  func change(_ kind: StemKind, _ body: (inout StemTrack) -> Void) {
    edit { project in
      guard let index = project.stems.firstIndex(where: { $0.kind == kind }) else { return }
      let old = project.stems[index]
      body(&project.stems[index])
      // Using a stem control means wanting to hear it. Re-timing a stem doesn't.
      var new = project.stems[index]
      new.alignmentOffsetFrames = old.alignmentOffsetFrames
      if new != old { project.originalMix = false }
    }
  }

  func separate() { runModel(.demucs) }
  func detectBeats() { runModel(.beats) }

  func analyze() {
    // Chords are read beat by beat. Find the beats first if nothing has placed them,
    // or every chord lands on the provisional tempo grid.
    if p.beatGrid == nil && runModel(.beats, thenChart: true) { return }
    run("Analyzing chords and sections") { try await $0.chart() }
  }

  private func chart(after lead: String = "") async throws {
    phase = "Analyzing chords and sections"
    fraction = 0
    let stems = p.stems.compactMap { assets[$0.id] }
    let result = try await AnalysisActor().analyze(
      track.pcm, project: p, stems: stems, progress: report("Analyzing chords and sections"))
    try Task.checkCancellation()
    guard !suspended else { return }
    let next = try result.applying(to: p)
    edit { $0 = next }
    // The chart is where chords appear, so show it.
    chartVisible = true
    let found =
      next.sections.count > 1
      ? "Chords and \(next.sections.count) sections are in the chart."
      : "Chords are in the chart. No distinct sections were found."
    let tip =
      stems.contains { $0.track.external == nil }
      ? "Automatic results need checking."
      : "Separate stems first for better chords."
    message = [lead, found, tip].filter { !$0.isEmpty }.joined(separator: " ")
  }

  @discardableResult
  func runModel(_ id: ModelID, thenChart: Bool = false) -> Bool {
    guard job == nil, !suspended,
      let url = Bundle.main.url(forResource: "registry", withExtension: "json")
    else { return false }
    do {
      let manager = try ModelDownloadManager(registry: url, id: id)
      let initial = p
      let input = rollInput
      let range = rollRange
      let pcm = rollPCM
      run("Checking model") { session in
        let data = await Task.detached(priority: .utility) { try? manager.installed() }.value
        try Task.checkCancellation()
        let archive: Data
        if let data {
          archive = data
        } else {
          guard !session.suspended, let window = NSApp.keyWindow else { return }
          let sheet = NSAlert()
          let m = manager.model
          sheet.messageText = "Download \(m.displayName)?"
          sheet.informativeText = """
            \(m.weightsLicenseSummary)

            Code license · \(m.codeLicense)
            \(m.upstreamURL.absoluteString)

            \(ByteCountFormatter.string(fromByteCount: Int64(m.sizeBytes), countStyle: .file)) from \(m.url.host ?? ""). The model stays in Application Support until you remove it.
            """
          sheet.addButton(withTitle: "Download model")
          sheet.addButton(withTitle: "Cancel")
          guard await sheet.beginSheetModal(for: window) == .alertFirstButtonReturn else { return }
          try Task.checkCancellation()
          archive = try await manager.download(progress: session.report("Downloading"))
        }
        try Task.checkCancellation()
        session.fraction = 0
        switch id {
        case .pitch:
          session.phase = "Detecting notes"
          let notes = try await BasicPitch.notes(pcm.delayed(by: input.offset), range: range,
            model: manager.model, archive: archive, progress: session.report("Detecting notes"))
          try Task.checkCancellation()
          guard !session.suspended, session.rollInput == input, session.rollRange == range else {
            session.message = "Source or loop changed. Run note detection again."
            return
          }
          session.noteInput = input
          session.noteRange = range
          session.pitchNotes = notes
          session.message = notes.isEmpty ? "No notes detected." : "Detected \(notes.count) notes."
        case .demucs:
          try await session.splitStems(manager.model, archive)
        case .beats:
          let prediction = try await session.predictBeats(manager.model, archive)
          try await session.applyBeats(prediction, startedWith: initial, thenChart: thenChart)
        }
      }
    } catch { stemMessage = error.localizedDescription }
    return true
  }

  private func splitStems(_ model: Model, _ archive: Data) async throws {
    phase = "Preparing HTDemucs"
    let separator = try Demucs(model: model, archive: archive)
    let result = try await separator.split(
      track.pcm, source: p.primarySource, progress: report("Separating stems"))
    try Task.checkCancellation()
    install(result)
  }

  private func predictBeats(_ model: Model, _ archive: Data) async throws -> BeatPrediction {
    phase = "Detecting beats"
    let tracker = try await Task.detached(priority: .utility) {
      try BeatThis(model: model, archive: archive)
    }.value
    try Task.checkCancellation()
    let prediction = try await tracker.track(track.pcm, progress: report("Detecting beats"))
    try Task.checkCancellation()
    return prediction
  }

  /// A model already on this Mac. Never downloads or asks.
  private func downloaded(_ id: ModelID) async throws -> (model: Model, archive: Data)? {
    guard let url = Bundle.main.url(forResource: "registry", withExtension: "json") else {
      return nil
    }
    let manager = try ModelDownloadManager(registry: url, id: id)
    let data = await Task.detached(priority: .utility) { try? manager.installed() }.value
    try Task.checkCancellation()
    return data.map { (manager.model, $0) }
  }

  /// What a new recording gets without being asked: beats and a first chart, then stems,
  /// then the chart read again from the stems.
  func autoAnalyze(after tempo: Task<Void, Never>) {
    run("Listening to the recording") { session in
      await tempo.value
      try Task.checkCancellation()
      var missing = [String]()
      if let beats = try await session.downloaded(.beats) {
        let before = session.p
        let prediction = try await session.predictBeats(beats.model, beats.archive)
        try session.installBeats(prediction, startedWith: before)
        if session.p.beatGrid != nil { try await session.chart(after: session.message) }
      } else {
        missing.append("beat")
      }
      if let demucs = try await session.downloaded(.demucs) {
        try await session.splitStems(demucs.model, demucs.archive)
        if session.p.chartOrigin != nil {
          let shown = session.chartVisible
          try await session.chart()
          session.chartVisible = shown
        }
      } else {
        missing.append("stem")
      }
      if !missing.isEmpty {
        session.message =
          "Download the \(missing.joined(separator: " and ")) models once to analyze new recordings automatically."
      }
    }
  }

  /// Installs detected beats, then reads any generated chart again: it belongs to the old beats.
  func applyBeats(_ prediction: BeatPrediction, startedWith initial: Project, thenChart: Bool = false)
    async throws
  {
    let before = timing
    try installBeats(prediction, startedWith: initial)
    if thenChart || p.chartOrigin != nil && timing != before { try await chart(after: message) }
  }

  func installBeats(_ prediction: BeatPrediction, startedWith initial: Project) throws {
    guard !suspended, initial.id == p.id, initial.primarySource.sha256 == p.primarySource.sha256,
      initial.grid == p.grid, initial.bpm == p.bpm,
      (initial.beatGrid?.generatorID ?? "manual") == timing.generatorID
    else {
      message = "Kept your newer tempo settings."
      return
    }
    guard !prediction.beats.isEmpty else {
      message = "No beats detected. Keeping the current grid."
      return
    }
    let detected = try BeatGrid.detected(prediction.beats, downbeats: prediction.downbeats,
      generator: ModelID.beats.rawValue, source: p.primarySource)
    edit { project in
      do {
        try project.replaceGrid(detected)
        message =
          "Detected \(detected.beats.count) beats. Bar lines now follow the recording (Undo to revert)."
      } catch let error as GridEditError { message = error.localizedDescription }
      catch { message = "Detected beats conflict with locked bars. Keeping the current grid." }
    }
  }

  private func install(_ additions: [StemAsset]) {
    guard !suspended else { return }
    for asset in additions { assets[asset.track.id] = asset }
    edit { project in
      for asset in additions {
        var next = asset.track
        if let old = project.stems.first(where: { $0.kind == next.kind }) {
          next.gainDB = old.gainDB
          next.isMuted = old.isMuted
          next.isSoloed = old.isSoloed
          next.followsGlobalPitch = old.followsGlobalPitch
          next.octaveUpMonitor = old.octaveUpMonitor
          if old.external?.sha256 == next.external?.sha256 {
            next.alignmentOffsetFrames = old.alignmentOffsetFrames
          }
        }
        project.stems.removeAll { $0.kind == next.kind }
        project.stems.append(next)
      }
      project.stems.sort { $0.kind.slot < $1.kind.slot }
    }
  }
  func importFile(_ kind: StemKind) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.audio, .movie]
    guard panel.runModal() == .OK, let file = panel.url else { return }
    run("Importing \(kind.rawValue)") { session in
      let asset = try await ExternalStem.load(file, kind: kind, source: session.p.primarySource)
      try Task.checkCancellation()
      session.install([asset])
    }
  }
  func align(_ stem: StemTrack) {
    guard let asset = assets[stem.id] else { return }
    run("Matching timing") { session in
      let mix = session.track.pcm
      let lag = try await Task.detached { try ExternalStem.offset(mix: mix, stem: asset.pcm) }.value
      try Task.checkCancellation()
      session.change(stem.kind) { if $0.id == stem.id { $0.alignmentOffsetFrames = lag } }
    }
  }
  private func run(_ title: String, _ work: @escaping @MainActor (Session) async throws -> Void) {
    guard job == nil, !suspended else { return }
    phase = title
    stemMessage = ""
    fraction = 0
    job = Task {
      defer {
        job = nil
        phase = ""
      }
      do { try await work(self) } catch {
        stemMessage = Task.isCancelled ? "Cancelled" : error.localizedDescription
      }
    }
  }
  private func report(_ title: String) -> ProgressHandler {
    { [weak self] value in
      Task { @MainActor in
        guard let self, self.job != nil else { return }
        self.phase = title
        self.fraction = value
      }
    }
  }
}

/// What is being worked out in the background, where its result will appear.
struct JobProgress: View {
  let s: Session
  var body: some View {
    VStack(spacing: 4) {
      Text(s.phase).font(.caption).foregroundStyle(.secondary)
      ProgressView(value: s.fraction > 0 ? s.fraction : nil)
        .progressViewStyle(.linear).frame(maxWidth: 220)
    }.frame(maxWidth: .infinity)
  }
}

struct Mixer: View {
  @Bindable var s: Session
  @AppStorage("sidebar.stems") private var open = true
  var body: some View {
    SidebarHeader(title: "Stems", open: $open) {
      if s.job == nil && !s.p.stems.isEmpty {
        Menu {
          Button("Separate Again…") { s.separate() }
          Menu("Import Stem…") { imports }
        } label: {
          Image(systemName: "ellipsis.circle")
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
          .accessibilityLabel("Stem options")
      }
    }
    if open { stems }
  }

  @ViewBuilder private var stems: some View {
    if s.job != nil && s.p.stems.isEmpty { JobProgress(s: s) }
    if s.job == nil && s.p.stems.isEmpty {
      Button("Separate Stems…") { s.separate() }
      Menu("Import Stem…") { imports }
    }
    if s.missingStems {
      Text(
        "Stem cache missing or damaged. Playing the original. Separate again or reimport the missing tracks."
      )
    } else if !s.p.stems.isEmpty {
      Picker(
        "Playback source",
        selection: Binding(
          get: { s.p.originalMix }, set: { value in s.edit { $0.originalMix = value } })
      ) {
        Text("Stems").tag(false)
        Text("Original mix").tag(true)
      }.pickerStyle(.segmented).labelsHidden()
    }
    ForEach(s.p.stems) { stem in
      Strip(s: s, stem: stem).disabled(s.assets[stem.id] == nil).opacity(s.p.originalMix ? 0.6 : 1)
    }
  }
  @ViewBuilder private var imports: some View {
    ForEach(StemKind.allCases, id: \.self) { kind in
      Button(kind.rawValue.capitalized) { s.importFile(kind) }
    }
  }
}

private struct Strip: View {
  let s: Session
  let stem: StemTrack
  private func binding<T>(_ key: WritableKeyPath<StemTrack, T>) -> Binding<T> {
    Binding(
      get: { stem[keyPath: key] },
      set: { value in s.change(stem.kind) { $0[keyPath: key] = value } })
  }
  private var color: Color {
    switch stem.kind {
    case .drums: .drums
    case .bass: .bass
    case .vocals: .vocals
    case .other: .other
    }
  }
  var body: some View {
    let title = stem.kind.rawValue.capitalized
    let slot = stem.kind.slot
    let meters = s.meters, gain = stem.gainDB
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 4) {
        Circle().fill(color).frame(width: 8, height: 8)
        Text(title).bold()
        Spacer(minLength: 4)
        if stem.kind == .bass {
          Chip(title: "8va", isOn: binding(\.octaveUpMonitor))
            .tip(
              "Octave up", "Hear the bass an octave higher to pick out notes. The file is unchanged.",
              keys: ["⌘8"]
            )
            .accessibilityLabel("Bass up one octave")
        }
        Chip(title: "♯♭", isOn: binding(\.followsGlobalPitch))
          .tip(
            "Follow pitch shift",
            "When on, this stem moves with the song's semitone and fine tuning controls."
          )
          .accessibilityLabel("\(title) follows global pitch")
        Chip(title: "M", isOn: binding(\.isMuted), color: .mute)
          .tip("Mute \(title.lowercased())", keys: ["⌥\(slot + 1)"])
          .accessibilityLabel("Mute \(title)")
        Chip(title: "S", isOn: binding(\.isSoloed), color: .solo)
          .tip("Solo \(title.lowercased())", keys: ["⌘\(slot + 1)"])
          .accessibilityLabel("Solo \(title)")
      }
      HStack(spacing: 6) {
        MeterFader(
          meters: meters, slot: slot,
          position: Binding(
            get: { GainTaper.position(of: stem.gainDB) },
            set: { value in
              let next = GainTaper.decibels(at: value)
              if next != stem.gainDB { s.change(stem.kind) { $0.gainDB = next } }
            }), color: color
        )
        .tip("\(title) level", "Drag to set the volume. Double-click for 0 dB.") {
          AnyView(StemReadout(meters: meters, slot: slot, gain: gain))
        }
        .accessibilityLabel("\(title) gain")
        .accessibilityValue(String(format: "%.1f decibels", stem.gainDB))
        Text(stem.gainDB <= -96 ? "Off" : String(format: "%+.1f", stem.gainDB))
          .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
          .frame(width: 34, alignment: .trailing)
      }
      if let external = stem.external {
        Text(external.name).font(.caption).lineLimit(1).truncationMode(.middle)
          .foregroundStyle(.secondary)
        HStack {
          TextField("Frames", value: binding(\.alignmentOffsetFrames), format: .number)
            .accessibilityLabel("Offset in frames, positive delays playback")
          Button("Auto-align") { s.align(stem) }.disabled(s.job != nil)
        }
      }
    }
    .controlSize(.small).padding(.vertical, 2)
  }
}
