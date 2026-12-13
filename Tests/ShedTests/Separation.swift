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
  let real = try Model.read(registry)
  let file = dir.appendingPathComponent("fixture")
  try bytes.write(to: file)
  return Model(
    id: real.id, displayName: real.displayName, sha256: try Track.digest(file),
    codeLicense: real.codeLicense, weightsLicenseSummary: real.weightsLicenseSummary,
    url: file, upstreamURL: real.upstreamURL, sizeBytes: bytes.count)
}

private func local(_ model: Model, _ range: Range<Int>) throws -> Data {
  try Data(contentsOf: model.url).subdata(in: range)
}

private func fixtureSplit(_ song: PCM, _ p: Project, _ progress: ProgressHandler) throws
  -> [StemAsset]
{
  try SegmentPipeline.split(song, source: p.primarySource, generator: "fake", progress: progress) {
    input in
    let n = SegmentPipeline.length
    let left = Array(input.prefix(n))
    let right = Array(input.suffix(n))
    return [left, right, left, right, left, right, left, right]
  }
}

extension StemTests {
  @Test func downloadResumeAndReverify() async throws {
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
      if attempt == 2 { throw URLError(.networkConnectionLost) }
      return try local(m, r)
    }
    #expect(try manager.installed() == nil)
    await #expect(throws: URLError.self) { try await manager.download { _ in } }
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
      #expect(throws: Error.self) { try Model.read(file) }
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
    p.engine = .bungee
    let updates = Mutex<[Double]>([])
    let assets = try fixtureSplit(song, p) { f in updates.withLock { $0.append(f) } }
    #expect(updates.withLock { $0.count >= 6 && $0.last == 1 })
    p.stems = assets.map(\.track)
    #expect(p.stems.map(\.kind) == StemKind.allCases)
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
      #expect(abs(pcm.left[300001] - song.left[300001]) < 0.02)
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
      let manager = try ModelDownloadManager(registry: registry)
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
        stems = try await separator.split(song, source: project.primarySource) { _ in }
      } else {
        stems = try fixtureSplit(song, project) { _ in }
      }
      times.append(ProcessInfo.processInfo.systemUptime - start)
      var usage = rusage()
      try #require(getrusage(RUSAGE_SELF, &usage) == 0)
      memory.append(Double(usage.ru_maxrss) / 1_048_576)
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
      "unexpected.txt",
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
    let package = try Demucs.unpack(archive, in: stage)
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
