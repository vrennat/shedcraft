import Accelerate
import CoreML
import Foundation
import ShedAudio
import ShedCore
import Synchronization
import Testing

@testable import ShedAnalysis

private let registry = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
  .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
    "Models/registry.json")

private func fakeModel(_ dir: URL, _ bytes: Data) throws -> Model {
  let real = try Model.read(registry, id: .demucs)
  let file = dir.appendingPathComponent("fixture")
  try bytes.write(to: file)
  return Model(
    id: real.id, displayName: real.displayName, sha256: try Track.digest(file),
    url: file, sizeBytes: bytes.count)
}

private func local(_ model: Model, _ range: Range<Int>) throws -> Data {
  try Data(contentsOf: model.url).subdata(in: range)
}

private func fixtureSplit(_ song: PCM, _ p: Project, _ progress: ProgressHandler) throws
  -> [StemAsset]
{
  let raw = try SegmentPipeline.rawStems(song, source: p.primarySource, model: .four, progress: progress) {
    input in
    let n = SegmentPipeline.length
    // A lossy model: every stem is an eighth of the song.
    let left = input.prefix(n).map { $0 / 8 }
    let right = input.suffix(n).map { $0 / 8 }
    return [left, right, left, right, left, right, left, right]
  }
  return try SegmentPipeline.assets(
    raw, mix: song, source: p.primarySource, model: .four, progress: progress)
}

private var installedArchiveExists: Bool {
  guard let model = try? Model.read(registry, id: .demucs) else { return true }
  let path = URL.applicationSupportDirectory
    .appendingPathComponent("Shedcraft/Models/\(model.id)/\(model.sha256).zip")
  return FileManager.default.fileExists(atPath: path.path)
}

private func checkReconstruction(_ song: PCM, _ assets: [StemAsset]) {
  for key in [\PCM.left, \PCM.right] {
    let mix = song[keyPath: key]
    var residual = mix
    for asset in assets {
      let stem = asset.pcm[keyPath: key]
      for i in mix.indices { residual[i] -= stem[i] }
    }
    func energy(_ x: [Float]) -> Double { x.reduce(0.0) { $0 + Double($1 * $1) } }
    let relative = sqrt(energy(residual) / energy(mix))
    print("Relative RMS residual", relative)
    #expect(relative < 0.001)
  }
}

extension StemTests {
  @Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_VERIFY_SIX_DOWNLOAD"] == "1"))
  func publishedSixStemModel() async throws {
    try await verifyPublished(.six)
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_VERIFY_DETAILED_DOWNLOAD"] == "1"))
  func publishedDetailedModel() async throws {
    try await verifyPublished(.detailed)
  }

  private func verifyPublished(_ variant: SeparationModel) async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let model = try Model.read(registry, id: variant.modelID)
    let manager = ModelDownloadManager(model, support: dir, block: 4 << 20, fetch: HTTPS.fetch)
    try #require(try manager.installed() == nil)
    let data = try await manager.download { _ in }
    try #require(try manager.installed() == data)
    print("Verified", data.count, "bytes, SHA-256", model.sha256)
    let separator = try model.separator(archive: data)
    let song = fixture(0.5)
    let source = try await makeProject(dir, song).primarySource
    let assets = try await separator.split(song, source: source) { _ in }
    try #require(assets.map(\.track.kind) == variant.sources)
    #expect(assets.allSatisfy { $0.pcm.left.count == song.left.count })
    checkReconstruction(song, assets)
  }

  @Test(.enabled(if: installedArchiveExists))
  func installedDemucs() async throws {
    let manager = try ModelDownloadManager(registry: registry, id: .demucs)
    let archive = try #require(try manager.installed())
    let model = try Demucs(model: manager.model, archive: archive)
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    // A short stereo phrase with shared bass, panned notes and kick transients.
    var left = [Float]()
    var right = [Float]()
    for note in [110.0, 146.83, 164.81, 130.81, 110, 98, 146.83, 110] {
      for i in 0..<22050 {
        let t = Double(i) / 44100
        let phase = 2 * Double.pi * note * t
        let bass = 0.22 * sin(phase) * exp(-6 * t)
        let kick = 0.24 * sin(t * 360 + 6 * (1 - exp(-50 * t))) * exp(-24 * t)
        let chord = 0.08 * (sin(3 * phase) + sin(4 * phase)) * exp(-8 * t)
        left.append(Float(bass + kick + chord))
        right.append(Float(bass + kick + 0.6 * chord))
      }
    }
    let song = PCM(rate: 44100, left: left, right: right)
    let p = try await makeProject(dir, song)
    let assets = try await model.split(song, source: p.primarySource) { _ in }
    try #require(assets.map(\.track.kind) == [.drums, .bass, .other, .vocals])
    try #require(
      assets.allSatisfy {
        $0.pcm.rate == song.rate && $0.pcm.left.count == left.count
          && $0.pcm.right.count == right.count
      })
    checkReconstruction(song, assets)
  }

  @Test func sixSourceOrderAndUnity() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let song = fixture(0.3)
    let source = try await makeProject(dir, song).primarySource
    let updates = Mutex<[Double]>([])
    let progress: ProgressHandler = { value in updates.withLock { $0.append(value) } }
    let audio = try SegmentPipeline.rawStems(song, source: source, model: .six, progress: progress) { _ in
      (0..<12).map { [Float](repeating: Float($0) / 256, count: SegmentPipeline.length) }
    }
    let assets = try SegmentPipeline.assets(audio, mix: song, source: source, model: .six, progress: progress)
    #expect(assets.map(\.track.kind) == [.drums, .bass, .other, .vocals, .guitar, .piano])
    #expect(SeparationModel.six.slots == [.drums, .bass, .vocals, .other, .guitar, .piano])
    for i in [0, 1, 3, 4, 5] {
      #expect(abs(audio[i].left[500] - Float(i * 2) / 256) < 0.0001)
      #expect(abs(audio[i].right[500] - Float(i * 2 + 1) / 256) < 0.0001)
    }
    let upper = try #require(AnalysisActor.upperHarmony(assets, source: source))
    #expect(abs(upper.left[500] - song.left[500] + 8 / 256) < 0.0001)
    let harmony = try #require(AnalysisActor.harmony(assets, source: source))
    #expect(abs(harmony.left[500] - song.left[500] + 6 / 256) < 0.0001)
    #expect(AnalysisActor.harmony(Array(assets.dropLast()), source: source) == nil)
    #expect(updates.withLock { $0 == $0.sorted() && $0.last == 1 })
    checkReconstruction(song, assets)
    #expect(throws: Error.self) {
      try SegmentPipeline.rawStems(song, source: source, model: .six, progress: progress) { _ in
        Array(repeating: [Float](repeating: 0, count: SegmentPipeline.length), count: 8)
      }
    }
  }

  @Test func complexSpectrum() throws {
    let n = SegmentPipeline.length
    let transform = try DemucsSpectrum()
    let spectrum = try MLMultiArray(shape: [1, 4, 2048, 336], dataType: .float32)
    let wave = try MLMultiArray(shape: [1, 2, NSNumber(value: n)], dataType: .float32)
    wave.withUnsafeMutableBufferPointer(ofType: Float.self) { samples, _ in
      samples.update(repeating: 0.125)
    }
    let block = (0..<n * 2).map { i -> Float in
      let phase = Double(i % n) * .pi / 16
      return Float(i < n ? cos(phase) : sin(phase))
    }
    try transform.encode(block, into: spectrum)
    // A bin-centered sinusoid yields 4096 / (2 * 2 * sqrt(4096)).
    for (c, value) in [16.0, 0, 0, -16].enumerated() {
      let bin = spectrum[[0, NSNumber(value: c), 128, 10]].doubleValue
      #expect(abs(bin - value) < 0.0001)
    }
    let result = try transform.decode(spectrum, adding: wave)
    for c in 0..<2 {
      let error = (2048..<n - 2048).map { abs(result[c][$0] - block[c * n + $0] - 0.125) }
      #expect(error.max()! < 0.00001)
    }
  }

  @Test(arguments: [false, true])
  func downloadResumeAndReverify(serverError: Bool) async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let bytes = Data(0..<29)
    let model = try fakeModel(dir, bytes)
    let starts = Mutex<[Int]>([])
    let manager = ModelDownloadManager(model, support: dir, block: 10) { m, r in
      let attempt = starts.withLock {
        $0.append(r.lowerBound)
        return $0.count
      }
      if attempt == 2 {
        if serverError { throw DownloadError.response }
        throw URLError(.networkConnectionLost)
      }
      return try local(m, r)
    }
    #expect(try manager.installed() == nil)
    await #expect(throws: Error.self) { try await manager.download { _ in } }
    #expect(try manager.installed() == nil)
    let progress = Mutex<[Double]>([])
    let data = try await manager.download { f in progress.withLock { $0.append(f) } }
    #expect(data == bytes)
    #expect(starts.withLock { $0 } == [0, 10, 10, 20])
    #expect(progress.withLock { $0.last } == 1)
    #expect(try manager.installed() == bytes)
    let file = dir.appendingPathComponent("Shedcraft/Models/\(model.id)/\(model.sha256).zip")
    try Data(repeating: 1, count: bytes.count).write(to: file)
    #expect(throws: DownloadError.self) { try manager.installed() }
  }

  @Test func rejectBadPinAndCancel() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let model = try fakeModel(dir, Data(0..<20))
    let bad = ModelDownloadManager(model, support: dir, block: 10) { _, r in
      Data(repeating: 1, count: r.count)
    }
    await #expect(throws: DownloadError.self) { try await bad.download { _ in } }
    #expect(try bad.installed() == nil)
    let folder = dir.appendingPathComponent("Shedcraft/Models/\(model.id)")
    let manager = ModelDownloadManager(model, support: dir, block: 10, fetch: local)
    let job = Task {
      try await manager.download { _ in withUnsafeCurrentTask { $0?.cancel() } }
    }
    await #expect(throws: CancellationError.self) { try await job.value }
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    #expect(throws: DownloadError.self) { try Demucs(model: model, archive: Data()) }
  }

  @Test func rejectModelPathEscapes() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let text = try String(contentsOf: registry, encoding: .utf8)
    for (a, b) in [
      ("htdemucs_v4_4stem", "../escape"), ("https://", "http://"), ("https://", "file://"),
    ] {
      let file = dir.appendingPathComponent("bad.json")
      try text.replacingOccurrences(of: a, with: b).write(
        to: file, atomically: true, encoding: .utf8)
      #expect(throws: Error.self) { try Model.read(file, id: .demucs) }
    }
    let model = try fakeModel(dir, Data([1, 2, 3]))
    try FileManager.default.createSymbolicLink(
      at: dir.appendingPathComponent("Shedcraft"), withDestinationURL: dir)
    let manager = ModelDownloadManager(model, support: dir, block: 10, fetch: local)
    await #expect(throws: Error.self) { try await manager.download { _ in } }
    #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("Models").path))
  }

  @Test func splitCacheAndReopen() async throws {
    let dir = try temporary()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: dir) }
    let song = fixture(8.123)
    let file = dir.appendingPathComponent("source.wav")
    try song.write(file)
    let input = try await Track.open(file)
    var p = input.project
    let updates = Mutex<[Double]>([])
    let assets = try fixtureSplit(song, p) { f in updates.withLock { $0.append(f) } }
    #expect(updates.withLock { $0.count >= 6 && $0.last == 1 })
    p.separationModel = .four
    p.stems = assets.map(\.track)
    #expect(p.stems.map(\.kind) == SeparationModel.four.sources)
    p.stems[1].gainDB = 3
    p.stems[1].octaveUpMonitor = true
    p.stems[2].isSoloed = true
    p.stems[3].isMuted = true
    let root = dir.appendingPathComponent("Split.shed")
    try input.save(
      p, to: root, assets: Dictionary(uniqueKeysWithValues: assets.map { ($0.track.id, $0) }))
    let loaded = try await Track.open(root)
    #expect(loaded.project == p)
    #expect(loaded.reusedPeaks && loaded.peaks == input.peaks)
    #expect(loaded.assets.count == 4)
    for stem in p.stems {
      let pcm = try PCM.read(root.appendingPathComponent("cache/stems/\(stem.filename)"))
      #expect(pcm.left.count == song.left.count && pcm.rate == song.rate)
      // "Other" also takes what the model lost.
      let share: Float = stem.kind == .other ? 5 / 8 : 1 / 8
      #expect(abs(pcm.left[300001] - song.left[300001] * share) < 0.01)
    }
    try fm.removeItem(at: root.appendingPathComponent("cache"))
    let missing = try await Track.open(root)
    #expect(!missing.reusedPeaks && missing.assets.isEmpty && missing.project == p)
    let regenerated = try await Track.open(root)
    #expect(regenerated.reusedPeaks)
    #expect(try Track.digest(file) == p.primarySource.sha256)
  }

  @Test func cancelDuringSplit() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let song = fixture()
    let project = try await makeProject(dir, song)
    let job = Task {
      try fixtureSplit(song, project) { f in
        if f > 0.81 { withUnsafeCurrentTask { $0?.cancel() } }
      }
    }
    await #expect(throws: CancellationError.self) { try await job.value }
  }

  @Test func externalOffsetAndPadding() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    var x = [Float](repeating: 0, count: 48000)
    x[14000] = 0.9
    let song = PCM(rate: 48000, left: x, right: x)
    let p = try await makeProject(dir, song)
    for lag in [-1321, 2560] {
      var y = [Float](repeating: 0, count: 32000)
      y[14000 + lag] = 0.9
      let file = dir.appendingPathComponent("\(lag).wav")
      try PCM(rate: 48000, left: y, right: y).write(file)
      let asset = try await ExternalStem.load(file, kind: .drums, source: p.primarySource)
      #expect(asset.pcm.left.count == x.count)
      #expect(try ExternalStem.offset(mix: song, stem: asset.pcm) == Int64(-lag))
      #expect(try Track.digest(file) == asset.track.external?.sha256)
    }
  }

  @Test func cachePublicationConflictAndRetry() async throws {
    let dir = try temporary()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: dir) }
    let p = try await makeProject(dir, fixture())
    let root = dir.appendingPathComponent("Race.shed")
    #expect(throws: Error.self) {
      try PackageStore.save(p, to: root) { _ in throw CocoaError(.fileWriteOutOfSpace) }
    }
    #expect(!fm.fileExists(atPath: root.path))
    let saved = dir.appendingPathComponent("Owned.shed")
    try PackageStore.save(p, to: saved)
    var newer = p
    newer.bpm = 119
    let json = try JSONEncoder().encode(newer)
    #expect(throws: Error.self) {
      try PackageStore.save(p, to: saved, replacing: p) { _ in
        try json.write(to: saved.appendingPathComponent("project.json"), options: .atomic)
      }
    }
    #expect(try PackageStore.read(saved).bpm == 119)
  }

  @Test func oversizedPartialRecovery() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let bytes = Data(0..<10)
    let model = try fakeModel(dir, bytes)
    let manager = ModelDownloadManager(model, support: dir, block: 5, fetch: local)
    #expect(try manager.installed() == nil)
    let path = dir.appendingPathComponent(
      "Shedcraft/Models/\(model.id)/\(model.sha256).zip.partial")
    try Data(0..<11).write(to: path)
    let result = try await manager.download { _ in }
    #expect(result == bytes)
  }

  @Test func redirectPolicy() {
    #expect(HTTPS.allowed(URL(string: "https://cas-bridge.xethub.hf.co/file")))
    for address in [
      "http://huggingface.co/", "https://hf.co.invalid/", "https://fakehf.co/",
      "https://127.0.0.1/",
      "https://huggingface.co:1234/",
    ] {
      #expect(!HTTPS.allowed(URL(string: address)))
    }
  }

  // Opt-in because this exercises hundreds of MB of PCM and disk per trial.
  // Real mode only reads an already verified installation. It never downloads.
  @Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_SPLIT_BENCH"] != nil))
  func splitBenchmark() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let mode = ProcessInfo.processInfo.environment["SHED_SPLIT_BENCH"]!
    let song: PCM
    let project: Project
    let separator: Demucs?
    if mode == "fixture" {
      let samples = [Float](repeating: 0.125, count: 44100 * 300)
      song = PCM(rate: 44100, left: samples, right: samples)
      project = try await makeProject(dir, song)
      separator = nil
    } else {
      let input = try await Track.open(URL(fileURLWithPath: mode))
      song = input.pcm
      project = input.project
      let manager = try ModelDownloadManager(registry: registry, id: .demucs)
      let data = try #require(try manager.installed())
      separator = try Demucs(model: manager.model, archive: data)
    }
    var times = [Double]()
    var memory = [Double]()
    let trials = ProcessInfo.processInfo.environment["SHED_ONE_TRIAL"] == "1" ? 1 : 5
    for _ in 0..<trials {
      let start = ProcessInfo.processInfo.systemUptime
      let stems: [StemAsset]
      if let separator {
        var inference = 0.0
        stems = try await separator.split(song, source: project.primarySource, progress: { _ in }) {
          inference += $0
        }
        print("Trial prediction", inference)
      } else {
        stems = try fixtureSplit(song, project) { _ in }
      }
      times.append(ProcessInfo.processInfo.systemUptime - start)
      var usage = rusage()
      try #require(getrusage(RUSAGE_SELF, &usage) == 0)
      memory.append(Double(usage.ru_maxrss) / 1_048_576)
      if separator != nil { checkReconstruction(song, stems) }
      #expect(
        stems.count == 4
          && stems.allSatisfy { $0.pcm.left.count == song.left.count && $0.pcm.rate == song.rate })
    }
    for (metric, values) in [("seconds", times), ("process high-water MiB", memory)] {
      if trials == 1 {
        print("Trial", metric, values[0])
        continue
      }
      let mean = values.reduce(0, +) / 5
      let sd = sqrt(values.map { pow($0 - mean, 2) }.reduce(0, +) / 4)
      print(separator == nil ? "FAKE" : "HTDemucs", metric, values, "n=5", mean, "±", sd)
    }
  }

  @Test func fixedArchivePaths() throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let tree = "Test.mlpackage/Data/com.apple.CoreML/"
    let members = [
      "Test.mlpackage/Manifest.json", tree + "model.mlmodel", tree + "weights/weight.bin",
      "unexpected.txt", "BeatThis.mlmodelc/model.mil", "BeatThis.mlmodelc/metadata.json",
      "BeatThis.mlmodelc/weights/weight.bin", "BeatThis.mlmodelc/coremldata.bin",
      "BeatThis.mlmodelc/analytics/coremldata.bin", "BeatThis.mlmodelc/unexpected.txt",
    ]
    for member in members {
      let url = dir.appendingPathComponent(member)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(member.utf8).write(to: url)
    }
    let zip = Process()
    zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    zip.currentDirectoryURL = dir
    zip.arguments = ["-q", "test.zip"] + members
    try zip.run()
    zip.waitUntilExit()
    try #require(zip.terminationStatus == 0)
    let archive = try Data(contentsOf: dir.appendingPathComponent("test.zip"))
    let stage = try temporary()
    defer { try? FileManager.default.removeItem(at: stage) }
    let beatStage = try temporary()
    defer { try? FileManager.default.removeItem(at: beatStage) }
    let beatBundle = try ModelID.beats.unpack(archive, in: beatStage)
    let mil = try Data(contentsOf: beatBundle.appendingPathComponent("model.mil"))
    #expect(mil == Data("BeatThis.mlmodelc/model.mil".utf8))
    #expect(!FileManager.default.fileExists(atPath: beatBundle.appendingPathComponent("unexpected.txt").path))
    let package = try ModelID.demucs.unpack(archive, in: stage)
    let bytes = try Data(
      contentsOf: package.appendingPathComponent("Data/com.apple.CoreML/weights/weight.bin"))
    #expect(bytes == Data(members[2].utf8))
    #expect(
      !FileManager.default.fileExists(atPath: stage.appendingPathComponent("unexpected.txt").path))
  }

  @Test func cacheSymlinksAndCopyRecovery() async throws {
    let dir = try temporary()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: dir) }
    let song = fixture()
    let file = dir.appendingPathComponent("recording.wav")
    try song.write(file)
    let input = try await Track.open(file)
    var p = input.project
    let asset = try StemAsset(song, kind: .other, generator: "fixture", source: p.primarySource)
    p.stems = [asset.track]
    let root = dir.appendingPathComponent("Test.shed")
    try input.save(p, to: root, assets: [asset.track.id: asset])
    let loaded = try await Track.open(root)
    let cache = root.appendingPathComponent("cache")
    let stems = cache.appendingPathComponent("stems")
    try fm.removeItem(at: stems)
    try fm.createSymbolicLink(at: stems, withDestinationURL: dir)
    #expect(throws: Error.self) { try loaded.save(p, to: root, replacing: p) }
    let copy = dir.appendingPathComponent("Restored.shed")
    try loaded.save(p, to: copy)
    let restored = try await Track.open(copy)
    #expect(restored.assets.count == 1)
    #expect(try Track.digest(file) == p.primarySource.sha256)
  }
}

// Read the pinned archive directly. The download manager can create directories.
private func localDemucs(_ model: Model) throws -> Demucs {
  let archive = URL.applicationSupportDirectory
    .appendingPathComponent("Shedcraft/Models/\(model.id)/\(model.sha256).zip")
  return try Demucs(model: model, archive: Data(contentsOf: archive))
}

// Read the original via its project bookmark. Opening the package as a Track could
// rebuild caches, and finishing the normal split would stage WAVs.
extension StemTests {
  @Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_STEM_PROJECT"] != nil))
  func measureRawStems() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["SHED_STEM_PROJECT"])
    struct Recording: Decodable { let primarySource: AudioSourceRef }
    let json = URL(fileURLWithPath: path).appending(path: "project.json")
    let source = try JSONDecoder().decode(Recording.self, from: Data(contentsOf: json)).primarySource
    var stale = false
    let url = try URL(
      resolvingBookmarkData: source.bookmark,
      options: [.withoutMounting, .withoutUI, .withoutImplicitStartAccessing],
      relativeTo: nil, bookmarkDataIsStale: &stale)
    guard url.isFileURL, try Track.digest(url) == source.sha256 else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let song = try await PCM.decode(url)
    try #require(song.rate == source.sampleRate && song.left.count == source.frameCount)
    let archive = ProcessInfo.processInfo.environment["SHED_SIX_ARCHIVE"]
    let variant: SeparationModel = archive == nil ? .four : .six
    let model = try Model.read(registry, id: variant.modelID)
    let start = ProcessInfo.processInfo.systemUptime
    let demucs = try archive.map {
      try Demucs(model: model, archive: Data(contentsOf: URL(fileURLWithPath: $0)))
    } ?? localDemucs(model)
    var windows = 0, inference = 0.0
    let stems = try await demucs.rawStems(song, source: source, progress: { _ in }) { seconds in
      windows += 1
      inference += seconds
    }
    let elapsed = ProcessInfo.processInfo.systemUptime - start
    var usage = rusage()
    try #require(getrusage(RUSAGE_SELF, &usage) == 0)
    print("Split", Double(song.left.count) / song.rate, song.rate, windows, elapsed, usage.ru_maxrss)
    print("Prediction seconds", inference)
    try #require(stems.count == variant.sources.count)
    let balanced = SegmentPipeline.balanced(stems, against: song, order: variant.sources)
    let slots = zip(variant.sources, balanced).sorted { $0.0.slot < $1.0.slot }
    for key in [\PCM.left, \PCM.right] {
      var sum = [Float](repeating: 0, count: song.left.count)
      for (_, part) in slots { vDSP.add(sum, part[keyPath: key], result: &sum) }
      let original = song[keyPath: key]
      let error = vDSP.subtract(sum, original)
      let relative = vDSP.rootMeanSquare(error) / vDSP.rootMeanSquare(original)
      print("Unity relative RMS", relative, "peak", vDSP.maximumMagnitude(error))
      #expect(relative < 0.00001)
    }
    let attacks = onsets(song)
    for (kind, stem) in zip(variant.sources, stems) {
      let bands = try energyShares(stem)
      let rises = onsets(stem)
      let similarity = vDSP.dot(rises, attacks)
        / sqrt(vDSP.sumOfSquares(rises) * vDSP.sumOfSquares(attacks))
      try #require(similarity.isFinite)
      print("Output", kind.rawValue, bands.low, bands.mid, bands.high, bands.center, bands.side, similarity)
    }
  }
}

// Cosine similarity to the mix's positive changes in 10 ms stereo RMS.
private func onsets(_ pcm: PCM) -> [Float] {
  let hop = max(1, Int(pcm.rate / 100))
  var previous: Float = 0
  return stride(from: 0, through: pcm.left.count - hop, by: hop).map { i in
    let range = i..<(i + hop)
    let level = sqrt(vDSP.sumOfSquares(pcm.left[range]) + vDSP.sumOfSquares(pcm.right[range]))
    defer { previous = level }
    return max(0, level - previous)
  }
}

// Fractions of stereo power below 250 Hz, 250–4000 Hz, above 4000 Hz, in the centered 200–4000 Hz band,
// and in the stereo difference. The bands deliberately overlap.
private func energyShares(_ pcm: PCM) throws -> (low: Double, mid: Double, high: Double, center: Double, side: Double) {
  let n = 2048
  let fft = try #require(vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(n), .FORWARD))
  defer { vDSP_DFT_DestroySetup(fft) }
  let hann = vDSP.window(
    ofType: Float.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
  let zero = [Float](repeating: 0, count: n)
  var x = zero, real = zero, imag = zero
  var total = 0.0, low = 0.0, mid = 0.0, high = 0.0, center = 0.0, side = 0.0
  for start in stride(from: 0, through: pcm.left.count - n, by: n / 2) {
    for sign: Float in [1, -1] {
      for i in 0..<n {
        x[i] = (pcm.left[start + i] + sign * pcm.right[start + i]) * hann[i]
      }
      vDSP_DFT_Execute(fft, x, zero, &real, &imag)
      for k in 1..<(n / 2) {
        let hz = Double(k) * pcm.rate / Double(n)
        let power = Double(real[k] * real[k] + imag[k] * imag[k])
        total += power
        if hz < 250 { low += power }
        else if hz <= 4000 { mid += power }
        else { high += power }
        if sign == 1 && (200...4000).contains(hz) { center += power }
        if sign == -1 { side += power }
      }
    }
  }
  try #require(total > 0)
  return (low / total, mid / total, high / total, center / total, side / total)
}

// Four aligned, labeled WAVs are a stronger order check than band energy alone.
// Sum the references in memory, then compare each raw output with all four inputs.
extension StemTests {
  @Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_STEM_REFERENCES"] != nil))
  func checkStemOrder() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["SHED_STEM_REFERENCES"])
    let folder = URL(fileURLWithPath: path)
    let files = SeparationModel.four.sources.map { folder.appending(path: "\($0.rawValue).wav") }
    let refs = try files.map(PCM.read)
    let first = try #require(refs.first)
    let count = first.left.count
    try #require(refs.allSatisfy { $0.rate == first.rate && $0.left.count == count })
    var left = [Float](repeating: 0, count: count)
    var right = left
    for ref in refs {
      vDSP.add(left, ref.left, result: &left)
      vDSP.add(right, ref.right, result: &right)
    }
    let mix = PCM(rate: first.rate, left: left, right: right)
    let format = try AudioSourceRef(
      url: files[0], hash: "", rate: mix.rate, frames: Int64(count), tuning: 0)
    let model = try Model.read(registry, id: .demucs)
    let demucs = try localDemucs(model)
    let stems = try await demucs.rawStems(
      mix, source: format, progress: { _ in }, predictionTime: { _ in })
    func dot(_ a: PCM, _ b: PCM) -> Float {
      vDSP.dot(a.left, b.left) + vDSP.dot(a.right, b.right)
    }
    try #require(stems.count == refs.count)
    for (i, stem) in stems.enumerated() {
      let power = dot(stem, stem)
      let scores = refs.map { dot(stem, $0) / sqrt(power * dot($0, $0)) }
      print("Similarity", SeparationModel.four.sources[i].rawValue, scores)
      try #require(scores.allSatisfy { $0.isFinite })
      #expect(scores.indices.allSatisfy { $0 == i || scores[i] > scores[$0] })
    }
  }
}

@Test func separatedPeaksSurviveCacheAndSaveACopy() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let mix = PCM(rate: 44100, left: [0.75, -0.8], right: [0.25, 0.5])
  let file = dir.appending(path: "mix.wav")
  try mix.write(file)
  let track = try await Track.open(file)
  let source = track.project.primarySource
  let lead = PCM(rate: mix.rate, left: [1.25, -1.5], right: [0.5, -1.125])
  let rest = PCM(rate: mix.rate, left: [0, 0], right: [0, 0])
  let parts = try SegmentPipeline.assets(
    [rest, rest, rest, rest, lead, rest], mix: mix, source: source, model: .six,
    progress: { _ in })
  var p = track.project
  p.stems = parts.map(\.track)
  let package = dir.appending(path: "Song.shed")
  try track.save(p, to: package, assets: Dictionary(uniqueKeysWithValues: parts.map { ($0.track.id, $0) }))
  let opened = try await Track.open(package)
  let copy = dir.appending(path: "Backup.shed")
  try opened.save(opened.project, to: copy)
  let saved = try await Track.open(copy)
  for channel in [\PCM.left, \PCM.right] {
    let guitar = try #require(saved.assets[p.stems[4].id]).pcm[keyPath: channel]
    let other = try #require(saved.assets[p.stems[2].id]).pcm[keyPath: channel]
    #expect(guitar == lead[keyPath: channel])
    for i in guitar.indices {
      #expect(abs(guitar[i] + other[i] - mix[keyPath: channel][i]) < 0.000001)
    }
  }
}
