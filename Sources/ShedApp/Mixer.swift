import AppKit
import ShedAnalysis
import ShedAudio
import ShedCore
import SwiftUI
import UniformTypeIdentifiers

extension Session {
  var monitor: Project {
    var result = p
    result.beatGrid = timing
    if missingStems {
      result.stems = []
      result.automaticParts = nil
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
    if let model { runModel(model.modelID) }
    else if p.usesAuto { separateAutomatically() }
    else { runModel(p.separationModel.modelID) }
  }
  static var instrumentPackage: URL? {
    Bundle.main.url(forResource: "Mega", withExtension: "mlmodelc")
  }

  var isolationChoices: [StemKind] {
    let available = Self.instrumentPackage.map { InstrumentModel.mega($0).instruments }
      ?? SeparationModel.six.slots.filter { $0 != .other }
    let canSplit = p.stems.isEmpty || (!missingStems && p.stems.contains {
      $0.kind == .other && $0.external == nil && $0.alignmentOffsetFrames == 0
    })
    return StemKind.allCases.filter { kind in
      (canSplit && available.contains(kind)) || (hasStems && kind != .other
        && p.stems.contains { $0.kind == kind })
    }
  }

  func isolate(_ kind: StemKind) {
    guard job == nil, isolationChoices.contains(kind) else { return }
    if p.stems.contains(where: { $0.kind == kind }) {
      alternate(nil)
      guard alternating == nil else { return }
      edit { $0.isolate(kind) }
    } else {
      separateAutomatically(isolating: kind)
    }
  }

  func separateAutomatically(isolating target: StemKind? = nil) {
    let start = p
    run("Preparing stems") { session in
      let model: InstrumentModel
      if let available = try await InstrumentModel.automatic(
        package: Self.instrumentPackage, target: target, installed: session.downloaded
      ) {
        model = available
      } else {
        let archive = try await session.fetch(.demucs6)
        model = .archive(archive.model, archive.archive)
      }
      try await session.splitAutomatically(model, startedWith: start, isolating: target)
    }
  }

  func splitAutomatically(
    _ model: InstrumentModel, startedWith start: Project, isolating target: StemKind? = nil
  ) async throws {
    try Task.checkCancellation()
    let input: PCM
    if target != nil && !start.stems.isEmpty {
      guard let other = start.stems.first(where: { $0.kind == .other }),
        other.external == nil, other.alignmentOffsetFrames == 0,
        let previous = assets[other.id]?.pcm else { throw InstrumentError.changed }
      input = previous
    } else {
      guard start.stems.allSatisfy({ $0.external == nil }) else { throw InstrumentError.imported }
      input = track.pcm
    }
    fraction = 0
    let title = target.map { "Isolating \($0.rawValue)" } ?? "Separating instruments"
    phase = title
    let additions = try await model.split(input, source: start.primarySource, isolating: target,
                                          progress: report(title))
    try installAutomatic(additions, startedWith: start, isolating: target)
  }

  func detectBeats() { runModel(.beats) }

  func analyze() {
    // Analyze on the displayed grid. Detect Beats is an explicit, separate command.
    run("Analyzing chords and sections") { try await $0.chart() }
  }

  private func chart() async throws {
    phase = "Analyzing chords and sections"
    fraction = 0
    let stems = missingStems ? [] : p.stems.compactMap { assets[$0.id] }
    let initial = p
    let result = try await AnalysisActor().analyze(
      track.pcm, project: initial, stems: stems, progress: report(phase))
    try Task.checkCancellation()
    guard !suspended else { return }
    // Saving a copy changes the document ID while this session and recording
    // stay the same. Still verify the live source and grid and merge live edits.
    var live = p
    live.id = initial.id
    var next = try result.applying(to: live)
    next.id = p.id
    edit(arriving: true) { $0 = next }
    // The chart is where chords appear, so show it.
    if !rollVisible && !notationVisible { chartVisible = true }
    message = next.sections.count > 1 ? "" : "No distinct sections found."
  }

  func runModel(_ id: ModelID) {
    guard job == nil, !suspended,
      let url = Bundle.main.url(forResource: "registry", withExtension: "json")
    else { return }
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
        case .demucs, .demucs6, .roformer:
          try await session.splitStems(manager.model, archive, startedWith: initial)
        case .beats:
          let prediction = try await session.predictBeats(manager.model, archive)
          try await session.applyBeats(prediction, startedWith: initial)
        }
      }
    } catch { stemMessage = error.localizedDescription }
  }

  private func splitStems(_ model: Model, _ archive: Data, startedWith start: Project) async throws {
    guard let variant = SeparationModel(rawValue: model.id) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    phase = "Preparing stems"
    let separator = try await Task.detached(priority: .utility) {
      try model.separator(archive: archive)
    }.value
    try Task.checkCancellation()
    let result = try await separator.split(
      track.pcm, source: p.primarySource, progress: report("Separating stems"))
    try Task.checkCancellation()
    guard sameParts(as: start) else { throw InstrumentError.changed }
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
      let found = start.beatGrid == nil
        ? await Task.detached(priority: .utility) { TempoEstimate.find(pcm) }.value : nil
      guard let self, !suspended else { return }
      let estimated = found.map { $0.bpm == start.bpm && $0.barOne == start.grid } ?? false
      let fresh = start.bpm == Project.defaultBPM && start.grid == 0
      if start.beatGrid == nil && p == start && (fresh || estimated) {
        if let found { applyEstimate(found, startedWith: start) }
        autoAnalyze(after: Task {})
      } else {
        autoAnalyze(after: Task {}, keepTiming: true)
      }
    }
  }

  func autoAnalyze(after tempo: Task<Void, Never>, keepTiming: Bool = false) {
    guard job == nil, !suspended else { return }
    importProgress = ImportProgress()
    // Keep the waveform expanded until the chart has chords to show.
    if !rollVisible && !notationVisible { chartVisible = true }
    run("Estimating tempo") { session in
      defer { session.importProgress = nil }
      await tempo.value
      try Task.checkCancellation()
      let before = session.p
      let pitch = try await session.importModel(.pitch, index: 0)
      if let pitch { session.rollCache.use(pitch.model, pitch.archive) }
      let beats = keepTiming || before.beatGrid != nil ? nil : try await session.importModel(.beats, index: 1)
      // A resumed import keeps every finished split, including user replacements.
      let needsSplit = before.stems.isEmpty
      let automatic = needsSplit && before.usesAuto
        ? try await InstrumentModel.automatic(package: Self.instrumentPackage, installed: session.downloaded)
        : nil
      let separator = needsSplit && automatic == nil
        ? try await session.importModel(before.separationModel.modelID, index: 2) : nil

      if let beats {
        try await session.stage(.beats) {
          let prediction = try await session.predictBeats(beats.model, beats.archive)
          try session.installBeats(prediction, startedWith: before)
          if session.timing.generatorID != ModelID.beats.rawValue {
            session.importProgress?.failures[.beats] = session.message
          }
        }
      }
      if needsSplit, automatic != nil || separator != nil {
        try await session.stage(.stems) {
          if let automatic {
            try await session.splitAutomatically(automatic, startedWith: before)
          } else if let separator {
            if before.usesAuto {
              try await session.splitAutomatically(.archive(separator.model, separator.archive),
                                                     startedWith: before)
            } else {
              try await session.splitStems(separator.model, separator.archive, startedWith: before)
            }
          }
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
      // Only an explicit split may fetch the larger, optional piano model.
      if id == .roformer { return try await downloaded(id) }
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
    _ prediction: BeatPrediction, startedWith initial: Project
  )
    async throws
  {
    let before = timing
    try installBeats(prediction, startedWith: initial)
    if p.chartOrigin != nil && timing != before { try await chart() }
  }

  func installBeats(_ prediction: BeatPrediction, startedWith initial: Project) throws {
    guard !suspended, initial.primarySource.sha256 == p.primarySource.sha256,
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
        message = ""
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
    let complete = next.automaticParts != nil || next.stems.count == next.separationModel.sources.count
    if let model {
      guard additions.map(\.track.kind) == model.sources,
        additions.allSatisfy({ $0.track.generatorID == model.rawValue && $0.track.external == nil })
      else { throw CocoaError(.fileReadCorruptFile) }
      next.automaticParts = nil
      next.separationModel = model
      next.stems = []
    } else {
      guard additions.count == 1, let part = additions.first?.track, part.external != nil else {
        throw CocoaError(.fileReadCorruptFile)
      }
      if let layout = next.automaticParts {
        guard layout.contains(part.kind) else { throw CocoaError(.featureUnsupported) }
      } else if !next.separationModel.sources.contains(part.kind) {
        guard next.stems.allSatisfy({ $0.external != nil }) else {
          throw CocoaError(.featureUnsupported)
        }
        next.separationModel = .six
      }
      next.stems.removeAll { $0.kind == part.kind }
    }
    if !complete || (model == nil && next.separationModel != p.separationModel) {
      next.originalMix = next.stems.count + additions.count < next.separationModel.sources.count
    }
    try commitMix(next, adding: additions)
  }

  func installAutomatic(
    _ additions: [StemAsset], startedWith start: Project, isolating target: StemKind? = nil
  ) throws {
    try Task.checkCancellation()
    guard sameParts(as: start),
      additions.count >= 2, additions.allSatisfy({ $0.track.external == nil }),
      additions.last?.track.generatorID == StemTrack.residualID
    else { throw InstrumentError.changed }
    var next = p
    if let target {
      guard start.originalMix == p.originalMix,
        start.stems.map(\.isSoloed) == p.stems.map(\.isSoloed),
        additions.map(\.track.kind) == [target, .other],
        !p.stems.contains(where: { $0.kind == target }),
        p.stems.isEmpty || (!missingStems && p.stems.contains {
          $0.kind == .other && $0.external == nil && $0.alignmentOffsetFrames == 0
        }) else { throw InstrumentError.changed }
      next.stems.removeAll { $0.kind == .other }
    } else {
      guard p.stems.allSatisfy({ $0.external == nil }) else { throw InstrumentError.imported }
      // commitMix carries current settings forward only for retained parts.
      // Never discard edits made while the model was running.
      let retained = Set(additions.map(\.track.kind))
      for (old, current) in zip(start.stems, p.stems) where !retained.contains(current.kind) {
        if old != current || (p.practice?.target == current.kind && start.practice?.target != current.kind) {
          throw InstrumentError.changed
        }
      }
      next.stems = []
      if p.stems.isEmpty { next.originalMix = false }
    }
    next.automaticParts = (next.stems.map(\.kind) + additions.map(\.track.kind))
      .sorted { $0.slot < $1.slot }
    try commitMix(next, adding: additions, isolating: target)
  }

  private func commitMix(_ base: Project, adding additions: [StemAsset], isolating target: StemKind? = nil)
    throws
  {
    var next = base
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
    if let target { next.isolate(target) }
    try next.validate()
    for asset in additions { assets[asset.track.id] = asset }
    edit(arriving: true) { $0 = next }
    if p != next {
      for asset in additions { assets[asset.track.id] = nil }
      throw CocoaError(.featureUnsupported)
    }
  }

  private func sameParts(as start: Project) -> Bool {
    !suspended && start.primarySource.sha256 == p.primarySource.sha256
      && start.stems.map(\.id) == p.stems.map(\.id)
  }

  func importFile(_ kind: StemKind) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.audio, .movie]
    guard panel.runModal() == .OK, let file = panel.url else { return }
    let start = p
    run("Importing \(kind.rawValue)") { session in
      let asset = try await ExternalStem.load(file, kind: kind, source: start.primarySource)
      try Task.checkCancellation()
      guard session.sameParts(as: start) else { throw InstrumentError.changed }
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
        stemMessage = Task.isCancelled ? "" : error.localizedDescription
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

private extension Project {
  mutating func isolate(_ kind: StemKind) {
    originalMix = false
    for i in stems.indices {
      stems[i].isSoloed = stems[i].kind == kind
      if stems[i].isSoloed { stems[i].isMuted = false }
    }
  }
}
