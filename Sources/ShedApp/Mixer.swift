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

  var canSeparateStems: Bool { p.stems.allSatisfy { $0.external == nil } }

  /// Auto found no sound outside the parts, so a new part has to come from the recording itself.
  static func splitsAgain(_ project: Project) -> Bool {
    project.automaticParts?.contains(.other) == false
  }

  static var instrumentPackage: URL? {
    Bundle.main.url(forResource: "Mega", withExtension: "mlmodelc")
  }

  var isolationChoices: [StemKind] {
    let available = Self.instrumentPackage.map { InstrumentModel.mega($0).instruments }
      ?? SeparationModel.six.slots.filter { $0 != .other }
    let canSplit = p.stems.isEmpty || (!missingStems && p.stems.contains {
      $0.kind == .other && $0.external == nil && $0.alignmentOffsetFrames == 0
    }) || (hasStems && canSeparateStems && Self.splitsAgain(p))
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
      separate(isolating: kind)
    }
  }

  func separate(isolating target: StemKind? = nil) {
    guard target != nil || canSeparateStems else { return }
    let start = p
    run("Preparing stems") { session in
      let model = try await session.automaticModel(isolating: Self.splitsAgain(start) ? nil : target)
      try await session.splitAutomatically(model, startedWith: start, isolating: target)
    }
  }

  private func automaticModel(isolating target: StemKind? = nil) async throws -> InstrumentModel {
    let local = try await InstrumentModel.automatic(
      package: Self.instrumentPackage, target: target, installed: downloaded)
    return try await Self.resolveSeparation(local, isolating: target) { try await self.fetch(.demucs6) }
  }

  /// A full split can use the same Standard download as 0.1.0. Keep the
  /// bundled model usable offline and skip downloads for isolated parts.
  static func resolveSeparation(
    _ local: InstrumentModel?, isolating target: StemKind?,
    standard: () async throws -> (model: Model, archive: Data)
  ) async throws -> InstrumentModel {
    try Task.checkCancellation()
    guard let local else {
      // Unpackaged development builds have no bundled instrument model.
      let file = try await standard()
      return .archive(file.model, file.archive)
    }
    guard case .mega(let package) = local, target == nil else { return local }
    do {
      let file = try await standard()
      return .hybrid(package, file.model, file.archive)
    } catch {
      try Task.checkCancellation()
      if error is CancellationError { throw error }
      return local
    }
  }

  func splitAutomatically(
    _ model: InstrumentModel, startedWith start: Project, isolating target: StemKind? = nil
  ) async throws {
    try Task.checkCancellation()
    let input: PCM
    let again = Self.splitsAgain(start)
    if target != nil && !start.stems.isEmpty && !again {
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
    let additions = try await model.split(
      input, source: start.primarySource, isolating: again ? nil : target,
      including: again ? target : nil, originalMix: start.stems.isEmpty ? nil : track.pcm,
      progress: report(title))
    try installAutomatic(additions, startedWith: start, isolating: target)
  }

  func detectBeats() {
    let initial = p
    run("Checking model") { session in
      let file = try await session.fetch(.beats)
      session.fraction = 0
      let prediction = try await session.predictBeats(file.model, file.archive)
      try await session.applyBeats(prediction, startedWith: initial)
    }
  }

  func downloadPitch() {
    run("Checking model") { session in
      let file = try await session.fetch(.pitch)
      session.rollCache.use(file.model, file.archive)
    }
  }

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
      let keepTiming = keepTiming || before.beatGrid != nil || !session.chosen.isEmpty
      let beats = keepTiming ? nil : try await session.importModel(.beats, index: 1)
      // A resumed import keeps every finished split, including user replacements.
      var automatic: InstrumentModel?
      if before.stems.isEmpty {
        session.checkingModel(index: 2)
        do { automatic = try await session.automaticModel() }
        catch {
          try Task.checkCancellation()
          session.importProgress?.failures[.stems] = error.localizedDescription
        }
      }

      if let beats {
        try await session.stage(.beats) {
          let prediction = try await session.predictBeats(beats.model, beats.archive)
          if session.chosen.isEmpty {
            try session.installBeats(prediction, startedWith: before)
          } else {
            session.message = "Kept your newer tempo settings."
          }
          if session.timing.generatorID != ModelID.beats.rawValue {
            session.importProgress?.failures[.beats] = session.message
          }
        }
      }
      if let automatic {
        try await session.stage(.stems) {
          try await session.splitAutomatically(automatic, startedWith: before)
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

  private func checkingModel(index: Int) {
    reportID += 1
    importProgress?.modelIndex = index
    phase = "Checking models"
    fraction = 0
  }

  private func importModel(_ id: ModelID, index: Int) async throws -> (model: Model, archive: Data)?
  {
    checkingModel(index: index)
    do { return try await fetch(id) } catch {
      try Task.checkCancellation()
      let name = id == .pitch ? "Notes" : "Beats"
      let issue = "\(name) model unavailable."
      let previous = importProgress?.failures[.models] ?? ""
      importProgress?.failures[.models] = previous + issue + " "
      if id == .beats { importProgress?.failures[.beats] = error.localizedDescription }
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
      prediction.beats, downbeats: prediction.downbeats, unsteady: prediction.unsteady,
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

  func installExternal(_ asset: StemAsset) throws {
    try Task.checkCancellation()
    guard !suspended else { return }
    let part = asset.track
    guard part.external != nil else { throw CocoaError(.fileReadCorruptFile) }
    var next = p
    let complete = next.automaticParts != nil || next.stems.count == next.separationModel.sources.count
    if let layout = next.automaticParts {
      guard layout.contains(part.kind) else { throw CocoaError(.featureUnsupported) }
    } else if !next.separationModel.sources.contains(part.kind) {
      guard next.stems.allSatisfy({ $0.external != nil }) else {
        throw CocoaError(.featureUnsupported)
      }
      next.separationModel = .six
    }
    next.stems.removeAll { $0.kind == part.kind }
    if !complete || next.separationModel != p.separationModel {
      next.originalMix = next.stems.count + 1 < next.separationModel.sources.count
    }
    try commitMix(next, adding: [asset])
  }

  func installAutomatic(
    _ additions: [StemAsset], startedWith start: Project, isolating target: StemKind? = nil
  ) throws {
    try Task.checkCancellation()
    guard sameParts(as: start),
      additions.count >= 2, additions.allSatisfy({ $0.track.external == nil }),
      // Isolating changes the solos, so it must not override newer ones.
      target.map({ kind in
        start.originalMix == p.originalMix
          && start.stems.map(\.isSoloed) == p.stems.map(\.isSoloed)
          && additions.contains { $0.track.kind == kind }
      }) != false
    else { throw InstrumentError.changed }
    var next = p
    if let target, !Self.splitsAgain(start) {
      guard additions.map(\.track.kind) == [target, .other],
        !p.stems.contains(where: { $0.kind == target }),
        p.stems.isEmpty || (!missingStems && p.stems.contains {
          $0.kind == .other && $0.external == nil && $0.alignmentOffsetFrames == 0
        }) else { throw InstrumentError.changed }
      next.stems.removeAll { $0.kind == .other }
    } else {
      guard canSeparateStems else { throw InstrumentError.imported }
      // commitMix carries current settings forward only for retained parts.
      // Auto can omit a part in a saved fixed layout or on a repeat split.
      let retained = Set(additions.map(\.track.kind))
      for (old, current) in zip(start.stems, p.stems) where !retained.contains(current.kind) {
        guard old == current else { throw InstrumentError.changed }
        if current.isMuted || current.isSoloed || current.gainDB != 0 || current.equalizer != nil
          || current.octaveUpMonitor || current.followsGlobalPitch != (current.kind != .drums)
          || current.alignmentOffsetFrames != 0 || p.practice?.target == current.kind
          || p.noteParts[current.kind] != nil
        {
          throw InstrumentError.missingEditedPart(current.kind)
        }
      }
      next.stems = []
      if p.stems.isEmpty { next.originalMix = false }
    }
    next.automaticParts = (next.stems.map(\.kind) + additions.map(\.track.kind))
      .sorted { $0.slot < $1.slot }
    try commitMix(next, adding: additions, isolating: target)
  }

  func commitMix(_ base: Project, adding additions: [StemAsset], isolating target: StemKind? = nil)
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
      try session.installExternal(asset)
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
