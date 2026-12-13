import Foundation
import ShedCore
import ShedDSP
import Testing

@testable import ShedAudio

func fixture(_ seconds: Double = 1, _ cents: Double = 0) -> PCM {
  let frequency = 440 * pow(2, cents / 1200)
  let x = (0..<Int(48000 * seconds)).map {
    Float(sin(2 * .pi * frequency * Double($0) / 48000) * 0.5)
  }
  return PCM(rate: 48000, left: x, right: x)
}
func temporary() throws -> URL {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
  return url
}
@Test func roundTrip() throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appendingPathComponent("music.wav")
  let root = dir.appendingPathComponent("Song.shed")
  try fixture().write(file)
  let before = try Track.digest(file)
  let mtime = try file.resourceValues(forKeys: [.contentModificationDateKey])
    .contentModificationDate
  var p = try Track.open(file).project
  p.markers.append(Marker(.section, "Intro", 124))
  p.savedLoops.append(SavedLoop("Bar", 100, 3000))
  try PackageStore.save(p, to: root)
  let original = p
  p.speedRatio = 0.55
  p.snap = true
  p.eq[2] = 8
  try PackageStore.save(p, to: root, replacing: original)
  #expect(throws: Error.self) { try PackageStore.save(original, to: root, replacing: original) }
  let loaded = try Track.open(root)
  #expect(loaded.project == p)
  #expect(loaded.project.markers.first?.sourceFrame == 124)
  #expect(try Track.digest(file) == before)
  #expect(
    try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == mtime
  )
  #expect(throws: Error.self) { try fixture().write(file) }
}
@Test func tap() {
  var tempo = TapTempo()
  var result: Double?
  for i in 0..<5 { result = tempo.tap(at: 0.5 * Double(i)) }
  #expect(result == 120)
}

func makeProject(_ dir: URL, _ pcm: PCM) throws -> Project {
  let file = dir.appendingPathComponent("test.wav")
  try pcm.write(file)
  return try Track.open(file).project
}
func frequency(_ samples: [Float]) -> Double {
  let crossings = (12000..<(samples.count - 12000)).filter {
    samples[$0 - 1] <= 0 && samples[$0] > 0
  }
  guard crossings.count > 1 else { return 0 }
  return 48000 * Double(crossings.count - 1) / Double(crossings.last! - crossings.first!)
}
@Test func pitchAndDuration() throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let pcm = fixture(2)
  var p = try makeProject(dir, pcm)
  for speed in [0.25, 0.5, 1.5] {
    p.speedRatio = speed
    let result = try Bounce.render(pcm, p, loop: false)
    #expect(abs(Double(result.left.count) * speed / 96000 - 1) < 0.005)
    #expect(result.left.suffix(4800).contains { abs($0) > 0.1 })
  }
  p.speedRatio = 1
  for semitones in [-7, 7] {
    p.semitones = semitones
    let actual = frequency(try Bounce.render(pcm, p, loop: false).left)
    let error = 1200 * log2(actual / 440) - Double(semitones) * 100
    #expect(abs(error) <= 1)
  }
}
@Test func tuningAndSnap() throws {
  for detune in [-35.0, -12, 15, 42] {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let pcm = fixture(2, detune)
    var p = try makeProject(dir, pcm)
    #expect(abs(p.primarySource.detectedTuningCents - detune) < 5)
    p.snap = true
    let actual = frequency(try Bounce.render(pcm, p, loop: false).left)
    #expect(abs(1200 * log2(actual / 440)) < 5)
  }
}
@Test func loopExport() throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let pcm = fixture(11)
  var p = try makeProject(dir, pcm)
  p.a = 24000
  p.b = 504000
  p.speedRatio = 0.5
  let result = try Bounce.render(pcm, p, loop: true)
  for ext in ProcessInfo.processInfo.environment["SHED_TEST_AAC"] == "1" ? ["wav", "m4a"] : ["wav"]
  {
    let url = dir.appendingPathComponent("test-out." + ext)
    try result.write(url)
    let decoded = try PCM.read(url)
    #expect(abs(Double(decoded.left.count) / decoded.rate - 20) < 0.05)
    #expect(decoded.left.contains { abs($0) > 0.1 })
  }
}
@Test func matrixAndEQ() throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let pcm = fixture()
  var p = try makeProject(dir, pcm)
  p.mode = .side
  let side = try Bounce.render(pcm, p, loop: false)
  #expect(side.left.allSatisfy { abs($0) < 0.0001 })
  p.mode = .mono
  p.eq[1] = 12
  let boosted = try Bounce.render(pcm, p, loop: false)
  #expect(boosted.left.max()! > 0.6)
}
@Test func loopAndTrainer() throws {
  let x = (0..<4800).map { Float($0) / 48000 }
  let g = try #require(shedCreate(48000, x, x, 4800))
  defer { shedDestroy(g) }
  var s = ShedSettings()
  s.speed = 1
  s.bpm = 120
  s.a = 0
  s.b = 2400
  s.loop = true
  s.step = 0.05
  s.passes = 2
  s.target = 1.08
  #expect(shedSend(g, s, 0, 1))
  var l = [Float](repeating: 0, count: 4800)
  var r = l
  func render(_ n: Int32) -> ShedStatus {
    shedRender(g, &l, &r, n)
    var status = ShedStatus()
    #expect(shedPoll(g, &status))
    return status
  }
  let first = render(4799)
  #expect(first.wraps == 1 && first.speed == 1)
  #expect(abs(l[2399] - l[2400]) < 0.001)
  #expect(render(1).speed == 1.05)
  #expect(render(4571).speed == 1.05)
  #expect(render(1).speed == 1.08)
}
@Test func repeatedSeek() throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let wav = dir.appendingPathComponent("music.wav")
  try fixture().write(wav)
  var urls = [wav]
  if let lame = ProcessInfo.processInfo.environment["SHED_TEST_LAME"] {
    let mp3 = dir.appendingPathComponent("vbr.mp3")
    let encoder = Process()
    encoder.executableURL = URL(fileURLWithPath: lame)
    encoder.arguments = ["--silent", "-V", "4", wav.path, mp3.path]
    try encoder.run()
    encoder.waitUntilExit()
    #expect(encoder.terminationStatus == 0)
    urls.append(mp3)
  }
  for url in urls {
    let pcm = try PCM.read(url)
    let g = try #require(shedCreate(pcm.rate, pcm.left, pcm.right, Int64(pcm.left.count)))
    defer { shedDestroy(g) }
    var s = ShedSettings()
    s.speed = 1
    s.bpm = 120
    for k: Int64 in [137, 10752, 137, 32767, 137] {
      var l = [Float](repeating: 0, count: 512)
      var r = l
      #expect(shedSend(g, s, k, 1))
      shedRender(g, &l, &r, 512)
      var state = ShedStatus()
      #expect(shedPoll(g, &state))
      #expect(state.frame == k + 512)
      #expect(l[256] == pcm.left[Int(k) + 256])
    }
  }
}

@Test @MainActor func diagnosticsOptOut() throws {
  final class Probe: TelemetryClient {
    var pendingPayloads = [Data]()
    func record(_ feature: Feature, installation: UUID) {
      pendingPayloads.append(Data(feature.rawValue.utf8))
    }
    func stopAndDiscard() { pendingPayloads.removeAll() }
  }
  let name = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let stub = Diagnostics(defaults: defaults)
  stub.use(.playback)
  #expect(stub.enabled && stub.pending.isEmpty)
  let subject = Diagnostics(client: Probe(), defaults: defaults)
  subject.use(.loop)
  #expect(subject.pending.count == 1)
  subject.enabled = false
  subject.use(.export)
  #expect(subject.pending.isEmpty)
  let id = subject.installation
  subject.rotate()
  #expect(subject.installation != id)
  #expect(!stub.enabled)
}
