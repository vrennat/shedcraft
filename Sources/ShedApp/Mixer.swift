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
    if p.originalMix == true || missingStems { result.stems = [] }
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
      body(&project.stems[index])
    }
  }

  func separate() { runModel(.demucs) }
  func detectBeats() { runModel(.beats) }

  func analyze() {
    run("Analyzing chords and sections") { session in
      let result = try await AnalysisActor().analyze(session.track.pcm, project: session.p,
        progress: session.report("Analyzing chords and sections"))
      try Task.checkCancellation()
      guard !session.suspended else { return }
      let next = try result.applying(to: session.p)
      session.edit { $0 = next }
    }
  }

  func runModel(_ id: ModelID) {
    guard job == nil, let url = Bundle.main.url(forResource: "registry", withExtension: "json")
    else { return }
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
          session.phase = "Preparing HTDemucs"
          let separator = try Demucs(model: manager.model, archive: archive)
          let result = try await separator.split(
            session.track.pcm, source: session.p.primarySource,
            progress: session.report("Separating"))
          try Task.checkCancellation()
          session.install(result)
        case .beats:
          session.phase = "Detecting beats"
          let tracker = try await Task.detached(priority: .utility) {
            try BeatThis(model: manager.model, archive: archive)
          }.value
          try Task.checkCancellation()
          let prediction = try await tracker.track(session.track.pcm, progress: session.report("Detecting beats"))
          try Task.checkCancellation()
          try session.installBeats(prediction, startedWith: initial)
        }
      }
    } catch { stemMessage = error.localizedDescription }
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
      do { try project.replaceGrid(detected) }
      catch let error as GridEditError { message = error.localizedDescription }
      catch { message = "Detected beats conflict with locked bars. Keeping the current grid." }
    }
  }

  private func install(_ additions: [StemAsset]) {
    guard !suspended else { return }
    for asset in additions { assets[asset.track.id] = asset }
    edit { project in
      project.originalMix = nil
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

struct Mixer: View {
  @Bindable var s: Session
  var body: some View {
    EnginePicker(label: "Engine", selection: s.binding(\.engine))
    Divider()
    Picker("Meter", selection: Binding(get: { s.timing.meter }, set: { s.setMeter($0) })) {
      ForEach(Meter.choices, id: \.self) { meter in
        Text("\(meter.numerator)/\(meter.denominator)").tag(meter)
      }
    }
    Button("Detect Beats…") { s.detectBeats() }.disabled(s.job != nil)
    Button("Analyze Chords & Sections") { s.analyze() }.disabled(s.job != nil)
    if s.job != nil {
      ProgressView(value: s.fraction > 0 ? s.fraction : nil) { Text(s.phase) }
      Button("Cancel") { s.job?.cancel() }
    } else {
      Divider()
      Text("Stems").font(.headline)
      Button("Separate Stems…") { s.separate() }
      Menu("Import stem…") {
        ForEach(StemKind.allCases, id: \.self) { kind in
          Button(kind.rawValue.capitalized) { s.importFile(kind) }
        }
      }
    }
    if !s.stemMessage.isEmpty { Text(s.stemMessage).font(.callout) }
    if s.missingStems {
      Text(
        "Stem cache missing or damaged. Playing the original. Separate again or reimport the missing tracks."
      )
    } else if !s.p.stems.isEmpty {
      Toggle(
        "Play original mix",
        isOn: Binding(
          get: { s.p.originalMix == true }, set: { value in s.edit { $0.originalMix = value } }))
    }
    ForEach(s.p.stems) { stem in
      Strip(s: s, stem: stem).disabled(s.assets[stem.id] == nil || s.p.originalMix == true)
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
  var body: some View {
    let title = stem.kind.rawValue.capitalized
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(title).bold()
        Spacer()
        Toggle("M", isOn: binding(\.isMuted)).accessibilityLabel("Mute \(title)")
        Toggle("S", isOn: binding(\.isSoloed)).accessibilityLabel("Solo \(title)")
        if stem.kind == .bass { Toggle("+8va", isOn: binding(\.octaveUpMonitor)).accessibilityLabel("Bass up one octave") }
      }.toggleStyle(.button)
      HStack {
        Slider(value: binding(\.gainDB), in: -96...12, step: 0.5).accessibilityLabel(
          "\(title) gain").accessibilityValue(String(format: "%.1f decibels", stem.gainDB))
        Text(String(format: "%+.1f dB", stem.gainDB)).monospacedDigit()
      }
      Toggle("Follow Global Pitch", isOn: binding(\.followsGlobalPitch)).accessibilityLabel(
        "\(title) follows global pitch")
      if let external = stem.external {
        Text(external.name).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
        HStack {
          TextField("Frames", value: binding(\.alignmentOffsetFrames), format: .number)
            .accessibilityLabel("Offset in frames, positive delays playback")
          Button("Auto-align") { s.align(stem) }.disabled(s.job != nil)
        }
      }
    }.controlSize(.small)
  }
}
