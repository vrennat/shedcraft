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
    if missingStems {
      result.stems = []
      result.clearMissingTarget()
    }
    return result
  }
  var missingStems: Bool { p.stems.contains { assets[$0.id] == nil } }
  var hasStems: Bool { !p.stems.isEmpty && !missingStems }
  var audio: StemAudio { audio(for: p) }

  func audio(for project: Project) -> StemAudio {
    var current = StemAudio()
    for stem in project.stems { current[stem.id] = assets[stem.id]?.pcm }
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

  func separate(_ model: SeparationModel? = nil) {
    runModel((model ?? p.separationModel).modelID)
  }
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
      track.pcm, project: p, stems: stems, progress: report(phase))
    try Task.checkCancellation()
    guard !suspended else { return }
    let next = try result.applying(to: p)
    edit(arriving: true) { $0 = next }
    // The chart is where chords appear, so show it.
    if !rollVisible { chartVisible = true }
    let found = next.sections.count > 1 ? "" : "No distinct sections were found."
    let tip =
      stems.contains { $0.track.external == nil } ? "" : "Separate stems first for better chords."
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
      run("Checking model") { session in
        let archive = try await session.archive(manager)
        try Task.checkCancellation()
        session.fraction = 0
        switch id {
        case .pitch:
          session.rollCache.use(manager.model, archive)
        case .demucs, .demucs6:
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
    let separator = try await Task.detached(priority: .utility) {
      try Demucs(model: model, archive: archive)
    }.value
    try Task.checkCancellation()
    let result = try await separator.split(
      track.pcm, source: p.primarySource, progress: report("Separating stems"))
    try Task.checkCancellation()
    guard let variant = SeparationModel(rawValue: model.id) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    try install(result, replacingWith: variant)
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
  func downloaded(_ id: ModelID) async throws -> (model: Model, archive: Data)? {
    guard let url = Bundle.main.url(forResource: "registry", withExtension: "json") else {
      return nil
    }
    let manager = try ModelDownloadManager(registry: url, id: id)
    let data = await Task.detached(priority: .utility) { try? manager.installed() }.value
    try Task.checkCancellation()
    return data.map { (manager.model, $0) }
  }

  /// The model's archive, downloading it first when this Mac doesn't have it yet.
  private func archive(_ manager: ModelDownloadManager) async throws -> Data {
    let data = await Task.detached(priority: .utility) { try? manager.installed() }.value
    try Task.checkCancellation()
    if let data { return data }
    let name = manager.model.displayName
    let size = ByteCountFormatter.string(
      fromByteCount: Int64(manager.model.sizeBytes), countStyle: .file)
    phase = "Downloading \(name) (\(size))"
    fraction = 0
    let downloaded = try await manager.download(progress: report("Downloading \(name) (\(size))"))
    try Task.checkCancellation()
    return downloaded
  }

  private func fetch(_ id: ModelID) async throws -> (model: Model, archive: Data) {
    guard let url = Bundle.main.url(forResource: "registry", withExtension: "json") else {
      throw CocoaError(.fileNoSuchFile)
    }
    let manager = try ModelDownloadManager(registry: url, id: id)
    return (manager.model, try await archive(manager))
  }

  /// Finishes a remembered import that was cut short. Beats are detected again
  /// only while the timing is still the default or the estimate, never over a
  /// tempo or bar one set by hand.
  @discardableResult func resumeImport() -> Task<Void, Never> {
    let pcm = track.pcm
    let start = p
    return Task { [weak self] in
      let found = await Task.detached(priority: .utility) { TempoEstimate.find(pcm) }.value
      guard let self, !suspended else { return }
      let estimated = found.map { $0.bpm == start.bpm && $0.barOne == start.grid } ?? false
      let fresh = start.bpm == Project.defaultBPM && start.grid == 0
      if start.beatGrid == nil && p == start && (fresh || estimated) {
        autoAnalyze(after: estimateTempo())
      } else {
        autoAnalyze(after: Task {}, keepTiming: true)
      }
    }
  }

  func autoAnalyze(after tempo: Task<Void, Never>, keepTiming: Bool = false) {
    guard job == nil, !suspended else { return }
    importProgress = ImportProgress()
    // The chart takes its place at once, so nothing moves when the chords arrive.
    if !rollVisible { chartVisible = true }
    run("Estimating tempo") { session in
      defer { session.importProgress = nil }
      await tempo.value
      try Task.checkCancellation()
      let before = session.p
      let pitch = try await session.importModel(.pitch, index: 0)
      if let pitch { session.rollCache.use(pitch.model, pitch.archive) }
      let beats = keepTiming ? nil : try await session.importModel(.beats, index: 1)
      // Resuming an interrupted import must not replace parts the musician supplied.
      let hasImports = before.stems.contains { $0.external != nil }
      let demucs = hasImports ? nil
        : try await session.importModel(before.separationModel.modelID, index: 2)

      if let beats {
        try await session.stage(.beats) {
          let prediction = try await session.predictBeats(beats.model, beats.archive)
          try session.installBeats(prediction, startedWith: before)
          if session.timing.generatorID != ModelID.beats.rawValue {
            session.importProgress?.failures[.beats] = session.message
          }
        }
      }
      if let demucs {
        try await session.stage(.stems) {
          try await session.splitStems(demucs.model, demucs.archive)
        }
      }
      // The DSP chart works without stems, and on an estimated or hand-edited grid.
      try await session.stage(.chart) {
        try await session.chart()
        session.chartLanded = .now
      }
      if let progress = session.importProgress, !progress.failures.isEmpty {
        session.message = progress.summary
      }
    }
  }

  private func importModel(_ id: ModelID, index: Int) async throws -> (model: Model, archive: Data)?
  {
    reportID += 1
    importProgress?.modelIndex = index
    phase = "Checking models"
    fraction = 0
    do {
      return try await fetch(id)
    } catch {
      try Task.checkCancellation()
      let name = id == .pitch ? "Notes" : id == .beats ? "Beats" : "Stems"
      let issue = "\(name) model unavailable."
      let previous = importProgress?.failures[.models] ?? ""
      importProgress?.failures[.models] = previous + issue + " "
      if id != .pitch {
        importProgress?.failures[id == .beats ? .beats : .stems] = error.localizedDescription
      }
      return nil
    }
  }

  private func stage(
    _ stage: ImportProgress.Stage, work: @MainActor () async throws -> Void
  ) async throws {
    try Task.checkCancellation()
    reportID += 1
    importProgress?.active = stage
    fraction = 0
    do { try await work() } catch {
      try Task.checkCancellation()
      importProgress?.failures[stage] = error.localizedDescription
    }
  }

  /// Installs detected beats, then reads any generated chart again: it belongs to the old beats.
  func applyBeats(
    _ prediction: BeatPrediction, startedWith initial: Project, thenChart: Bool = false
  )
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
    let detected = try BeatGrid.detected(
      prediction.beats, downbeats: prediction.downbeats,
      generator: ModelID.beats.rawValue, source: p.primarySource)
    edit(arriving: true) { project in
      do {
        try project.replaceGrid(detected)
        message =
          "Detected \(detected.beats.count) beats. Bar lines now follow the recording (Undo to revert)."
      } catch let error as GridEditError { message = error.localizedDescription } catch {
        message = "Detected beats conflict with locked bars. Keeping the current grid."
      }
    }
  }

  // A fresh split owns every slot, including previously imported replacements.
  // Only a single external file merges into the current set. Undo retains the old assets.
  func install(_ additions: [StemAsset], replacingWith model: SeparationModel?) throws {
    try Task.checkCancellation()
    guard !suspended else { return }
    var next = p
    let complete = next.stems.count == next.separationModel.sources.count
    if let model {
      guard additions.map(\.track.kind) == model.sources,
        additions.allSatisfy({ $0.track.generatorID == model.rawValue && $0.track.external == nil })
      else { throw CocoaError(.fileReadCorruptFile) }
      next.separationModel = model
      next.stems = []
    } else {
      guard additions.count == 1, let part = additions.first?.track, part.external != nil else {
        throw CocoaError(.fileReadCorruptFile)
      }
      if !next.separationModel.sources.contains(part.kind) {
        guard next.stems.allSatisfy({ $0.external != nil }) else {
          throw CocoaError(.featureUnsupported)
        }
        next.separationModel = .six
      }
      next.stems.removeAll { $0.kind == part.kind }
    }
    for asset in additions {
      var part = asset.track
      if let old = p.stems.first(where: { $0.kind == part.kind }) {
        part.gainDB = old.gainDB
        part.isMuted = old.isMuted
        part.isSoloed = old.isSoloed
        part.followsGlobalPitch = old.followsGlobalPitch
        part.octaveUpMonitor = old.octaveUpMonitor
        part.equalizer = old.equalizer
        if let hash = part.external?.sha256, old.external?.sha256 == hash {
          part.alignmentOffsetFrames = old.alignmentOffsetFrames
        }
      }
      next.stems.append(part)
    }
    next.stems.sort { $0.kind.slot < $1.kind.slot }
    next.clearMissingTarget()
    if !complete || (model == nil && next.separationModel != p.separationModel) {
      next.originalMix = next.stems.count < next.separationModel.sources.count
    }
    try next.validate()
    for asset in additions { assets[asset.track.id] = asset }
    edit(arriving: true) { $0 = next }
    if p != next {
      for asset in additions { assets[asset.track.id] = nil }
      throw CocoaError(.featureUnsupported)
    }
  }

  func importFile(_ kind: StemKind) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.audio, .movie]
    guard panel.runModal() == .OK, let file = panel.url else { return }
    run("Importing \(kind.rawValue)") { session in
      let asset = try await ExternalStem.load(file, kind: kind, source: session.p.primarySource)
      try Task.checkCancellation()
      try session.install([asset], replacingWith: nil)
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
        reportID += 1
        job = nil
        phase = ""
      }
      do { try await work(self) } catch {
        stemMessage = Task.isCancelled ? "Cancelled" : error.localizedDescription
      }
    }
  }
  private func report(_ title: String) -> ProgressHandler {
    reportID += 1
    let id = reportID
    return { [weak self] value in
      Task { @MainActor in
        guard let self, self.job != nil, self.reportID == id else { return }
        if self.phase != title { self.phase = title }
        self.fraction = max(self.fraction, min(1, value))
      }
    }
  }
}
