import CoreMIDI
import Foundation
import ShedCore
import ShedDSP
import Synchronization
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
@Test func roundTrip() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appendingPathComponent("music.wav")
  let root = dir.appendingPathComponent("Song.shed")
  try fixture().write(file)
  let before = try Track.digest(file)
  let mtime = try file.resourceValues(forKeys: [.contentModificationDateKey])
    .contentModificationDate
  var p = try await Track.open(file).project
  p.markers.append(Marker(.section, "Intro", 124))
  p.savedLoops.append(SavedLoop("Bar", 100, 3000))
  try PackageStore.save(p, to: root)
  let original = p
  p.speedRatio = 0.55
  p.snap = true
  p.changeBand(2) { $0.gain = 8 }
  try PackageStore.save(p, to: root, replacing: original)
  #expect(throws: Error.self) { try PackageStore.save(original, to: root, replacing: original) }
  let loaded = try await Track.open(root)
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

func makeProject(_ dir: URL, _ pcm: PCM) async throws -> Project {
  let file = dir.appendingPathComponent("test.wav")
  try pcm.write(file)
  return try await Track.open(file).project
}
func frequency(_ samples: [Float]) -> Double {
  let crossings = (12000..<(samples.count - 12000)).filter {
    samples[$0 - 1] <= 0 && samples[$0] > 0
  }
  guard crossings.count > 1 else { return 0 }
  return 48000 * Double(crossings.count - 1) / Double(crossings.last! - crossings.first!)
}
@Test func pitchAndDuration() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let pcm = fixture(2)
  var p = try await makeProject(dir, pcm)
  for speed in [0.25, 0.5, 1.5] {
    p.speedRatio = speed
    let result = try Bounce.render(pcm, p, loop: false)
    #expect(abs(Double(result.left.count) * speed / 96000 - 1) < 0.005)
    #expect(result.left.suffix(4800).contains { abs($0) > 0.1 })
  }
  for speed in [0.25, 0.5, 1] {
    p.speedRatio = speed
    for semitones in [-7, 7] {
      p.semitones = semitones
      let actual = frequency(try Bounce.render(pcm, p, loop: false).left)
      let error = 1200 * log2(actual / 440) - Double(semitones) * 100
      #expect(abs(error) <= 1, "speed \(speed), shift \(semitones)")
    }
  }
}
@Test func tuningAndSnap() async throws {
  for detune in [-35.0, -12, 15, 42] {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let pcm = fixture(2, detune)
    var p = try await makeProject(dir, pcm)
    #expect(abs(p.primarySource.detectedTuningCents - detune) < 5)
    p.snap = true
    let actual = frequency(try Bounce.render(pcm, p, loop: false).left)
    #expect(abs(1200 * log2(actual / 440)) < 5)
  }
}
@Test func loopExport() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let pcm = fixture(11)
  var p = try await makeProject(dir, pcm)
  p.a = 24000
  p.b = 504000
  p.speedRatio = 0.5
  let result = try Bounce.render(pcm, p, loop: true)
  for ext in ProcessInfo.processInfo.environment["SHED_TEST_AAC"] == "1" ? ["wav", "m4a"] : ["wav"]
  {
    let url = dir.appendingPathComponent("test-out." + ext)
    try result.write(url)
    let decoded = try await PCM.decode(url)
    #expect(abs(Double(decoded.left.count) / decoded.rate - 20) < 0.05)
    #expect(decoded.left.contains { abs($0) > 0.1 })
  }
}
@Test func matrixAndEQ() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let pcm = fixture()
  var p = try await makeProject(dir, pcm)
  p.mode = .side
  let side = try Bounce.render(pcm, p, loop: false)
  #expect(side.left.allSatisfy { abs($0) < 0.0001 })
  p.mode = .mono
  p.changeBand(1) { $0.gain = 12 }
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
@Test func repeatedSeek() async throws {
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
    let pcm = try await PCM.decode(url)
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

@Test func wrapDoesNotLeakFollowingAudio() throws {
  var x = [Float](repeating: -0.75, count: 4800)
  for i in 0..<2400 { x[i] = Float(i) / 48000 }
  let g = try #require(shedCreate(48000, x, x, 4800))
  defer { shedDestroy(g) }
  var s = ShedSettings()
  s.speed = 1
  s.bpm = 120
  s.loop = true
  s.b = 2400
  #expect(shedSend(g, s, 0, 1))
  var l = [Float](repeating: 0, count: 3000)
  var r = l
  shedRender(g, &l, &r, 3000)
  let step = (2400..<2641).map { abs(l[$0] - l[$0 - 1]) }.max()!
  #expect(step < 0.001)
}

@Test func rejectUnownedPackageAndSymlinks() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let p = try await makeProject(dir, fixture())
  let fm = FileManager.default
  let root = dir.appendingPathComponent("Existing.shed")
  try fm.createDirectory(at: root, withIntermediateDirectories: false)
  #expect(throws: Error.self) { try PackageStore.save(p, to: root) }
  let own = dir.appendingPathComponent("Own.shed")
  try PackageStore.save(p, to: own)
  let cache = own.appendingPathComponent("cache")
  try fm.removeItem(at: cache)
  try fm.createSymbolicLink(at: cache, withDestinationURL: dir)
  #expect(throws: Error.self) { try PackageStore.save(p, to: own, replacing: p) }
  var bad = p
  bad.bands[1] = bad.bands[0]
  #expect(throws: Error.self) { try bad.validate() }
  let file = dir.appendingPathComponent("test.wav")
  let before = try Track.digest(file)
  let alias = dir.appendingPathComponent("alias.wav")
  try fm.createSymbolicLink(at: alias, withDestinationURL: file)
  #expect(throws: Error.self) { try fixture(0.5).write(alias) }
  #expect(try Track.digest(file) == before)
}

@Test func countInAndReference() throws {
  let silence = [Float](repeating: 0, count: 48000)
  let g = try #require(shedCreate(48000, silence, silence, 48000))
  defer { shedDestroy(g) }
  var s = ShedSettings()
  s.speed = 1
  s.bpm = 120
  s.countIn = 2
  var l = silence
  var r = silence
  #expect(shedSend(g, s, 1200, 1))
  shedRender(g, &l, &r, 48000)
  var status = ShedStatus()
  #expect(shedPoll(g, &status))
  #expect(status.frame == 1200 && status.count == 0)
  #expect(abs(l[12]) > 0.1 && abs(l[24012]) > 0.1 && l[12000] == 0)
  s.tone = true
  #expect(shedSend(g, s, 1200, 0))
  shedRender(g, &l, &r, 48000)
  #expect(abs(frequency(l) - 440) < 0.1)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_TEST_FLAC"] != nil))
func openFiveMinutes() async throws {
  let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHED_TEST_FLAC"]!)
  var times = [Double]()
  for _ in 0..<5 {
    let begin = ProcessInfo.processInfo.systemUptime
    let track = try await Track.open(url)
    let pcm = track.pcm
    #expect(abs(Double(pcm.left.count) / pcm.rate - 300) < 0.05)
    let g = try #require(shedCreate(pcm.rate, pcm.left, pcm.right, Int64(pcm.left.count)))
    defer { shedDestroy(g) }
    #expect(shedSend(g, track.project.settings(), 0, 1))
    var l = [Float](repeating: 0, count: 512)
    var r = l
    shedRender(g, &l, &r, 512)
    times.append(1000 * (ProcessInfo.processInfo.systemUptime - begin))
  }
  let mean = times.reduce(0, +) / 5
  let sd = sqrt(times.map { pow($0 - mean, 2) }.reduce(0, +) / 4)
  print("FLAC to first offline block, n=5, \(mean) ± \(sd) ms")
}

@Test func pedalLearnAndRelease() throws {
  let name = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let seen = Mutex<[Pedal]>([])
  let receiver = PedalReceiver { pedal in seen.withLock { $0.append(pedal) } }
  var events = MIDIEventList()
  var words: [UInt32] = [
    0x20B2_4001, 0x20B2_4020, 0x20B2_4040, 0x20B2_407F, 0x20B2_4000, 0x20B2_407F, 0x2091_3C64,
    0x2091_3C00, 0x2081_3C00,
  ]
  let packet = MIDIEventListInit(&events, ._1_0)
  _ = MIDIEventListAdd(
    &events, MemoryLayout<MIDIEventList>.size, packet, 0, words.count, &words)
  try #require(events.numPackets == 1)
  receiver.read(&events)
  let notes = seen.withLock { $0 }
  let cc = Pedal(number: 64, channel: 2, cc: true)
  cc.learn("Play / stop", defaults: defaults)
  #expect(notes == [cc, cc, Pedal(number: 60, channel: 1, cc: false)])
  #expect(notes.compactMap { $0.binding(defaults: defaults) } == ["Play / stop", "Play / stop"])
}

@Test func rightChannelTuning() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let tone = fixture(2, 42)
  let stereo = PCM(
    rate: tone.rate, left: Array(repeating: 0, count: tone.left.count), right: tone.right)
  let p = try await makeProject(dir, stereo)
  #expect(abs(p.primarySource.detectedTuningCents - 42) < 5)
}
