import AudioToolbox
import Foundation
import ShedAudio
import ShedCore
import Testing

@testable import ShedAnalysis
@testable import ShedApp

private let registry = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
  .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
    "Models/registry.json")

private func tone() -> PCM {
  let samples = (0..<132300).map { Float(0.5 * sin(Double($0) * 440 * 2 * .pi / 44100)) }
  return PCM(rate: 44100, left: samples, right: samples)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_PITCH"] != nil))
func pitchTiming() async throws {
  let path = try #require(ProcessInfo.processInfo.environment["SHED_PITCH"])
  let archive = try Data(contentsOf: URL(fileURLWithPath: path))
  let model = try Model.read(registry, id: .pitch)
  let audio = tone()
  var predictions = [Double]()
  var times = [Double]()
  for _ in 0..<5 {
    let begin = ProcessInfo.processInfo.systemUptime
    let (notes, inference) = try await BasicPitch.measured(
      audio, range: 22050..<132300, model: model, archive: archive
    ) { _ in }
    times.append(ProcessInfo.processInfo.systemUptime - begin)
    predictions.append(inference)
    #expect(notes.contains { $0.key == 69 && $0.start < 30000 && $0.end > 110000 })
    #expect(notes.allSatisfy { $0.start >= 22050 && $0.end <= 132300 })
  }
  print("Pitch times", times)
  print("Prediction times", predictions)
}

@Test func rollGeometry() {
  for zoom in [1.0, 1.5, 4, 8, 16, 31.7, 64] {
    for at: Int64 in [0, 1_234_567, 7_700_000, 14_399_999] {
      let page = WavePage(at, 14_400_000, zoom)
      for frame in stride(from: page.start, to: page.start + page.span, by: 96000) {
        let clip = WavePage.metalX(frame, start: page.start, span: page.span)
        for width: CGFloat in [711, 1250, 3840] {
          let screen = CGFloat(clip + 1) * width / 2
          #expect(abs(page.x(frame, width) - screen) < 0.001)
          #expect(page.position(page.x(frame, width), width) == frame)
        }
      }
    }
  }
}

@Test func tunedRoll() async throws {
  let pcm = fixture(1, 35)
  let stereo = PCM(rate: pcm.rate, left: pcm.left, right: pcm.right.map { -$0 })
  let spectrum = try await Spectrum.compute(stereo, tuning: 35)
  let column = spectrum.columns[12]
  #expect(column[48] > 0.49 && column[48] < 0.51)
  #expect(column[47] < 0.02 && column[49] < 0.02)
  let sample = PCM(rate: 48000, left: [1, 2, 3], right: [4, 5, 6])
  #expect(sample.delayed(by: 1).left == [0, 1, 2])
  #expect(sample.delayed(by: -2).right == [6, 0, 0])
  #expect(sample.delayed(by: 5).left == [0, 0, 0])
}

@Test func pitchVerification() async throws {
  let model = try Model.read(registry, id: .pitch)
  #expect(HTTPS.allowed(model.url))
  #expect(!HTTPS.allowed(URL(string: "https://files.pythonhosted.org.example.com/a")))
  let bad = Data(repeating: 0, count: model.sizeBytes)
  await #expect(throws: Error.self) {
    try await BasicPitch.notes(fixture(), range: 0..<100, model: model, archive: bad) { _ in }
  }
}

@Test func pitchContour() {
  var decoder = NoteDecoder()
  var activity = [Float](repeating: 0, count: 88)
  activity[0] = 0.8
  activity[87] = 0.9
  var contour = [Float](repeating: 0, count: 264)
  contour[1] = 1
  contour[259] = 1
  for i in 0..<14 {
    var attacks = [Float](repeating: 0, count: 88)
    if i == 7 { attacks[0] = 1 }
    decoder.consume(Int64(i) * 512, row: 0, notes: activity, attacks: attacks, contour: contour)
  }
  let notes = decoder.finish(14 * 512)
  #expect(notes.filter { $0.key == 21 }.count == 2)
  #expect(notes.first { $0.key == 108 }?.bends == [Int8](repeating: -2, count: 14))
  #expect(notes.last?.bends == [Int8](repeating: 1, count: 7))
}

@Test func noteInterchange() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let p = try await makeProject(dir, fixture(3))
  let grid = try BeatGrid.detected(
    [0, 24000, 48000, 84000, 120000], downbeats: [0, 120000],
    generator: "test", source: p.primarySource)
  let notes = [
    PitchNote(key: 64, start: 28800, end: 70000, bends: []),
    PitchNote(key: 64, start: 71000, end: 73000, bends: []),
    PitchNote(key: 67, start: 30000, end: 48000, bends: []),
  ]
  for snapped in [true, false] {
    let data = try NoteMIDI.encode(
      notes, range: 0..<120000, rate: 48000, grid: snapped ? grid : nil)
    var handle: MusicSequence?
    try #require(NewMusicSequence(&handle) == noErr)
    let sequence = try #require(handle)
    defer { DisposeMusicSequence(sequence) }
    try #require(MusicSequenceFileLoadData(sequence, data as CFData, .midiType, []) == noErr)
    var seconds = 0.0
    #expect(MusicSequenceGetSecondsForBeats(sequence, 3, &seconds) == noErr)
    #expect(abs(seconds - (snapped ? 1.75 : 1.5)) < 0.00001)
    let delta: [UInt8] = snapped ? [0x87, 0x40] : [0x89, 0]
    #expect(
      data.range(of: Data(delta + [0x90, 64, 88])) != nil
        || (snapped && data.range(of: Data([0, 0x90, 64, 88])) != nil))
    #expect(data.range(of: Data([0x80, 67, 0])) != nil)
  }
}

@Test func trailingRest() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await makeProject(dir, fixture(4))
  p.bpm = 120
  let note = PitchNote(key: 60, start: 0, end: 24000, bends: [])
  for snapped in [false, true] {
    let data = try NoteMIDI.encode(
      [note], range: 0..<192000, rate: 48000, grid: snapped ? p.resolvedGrid : nil)
    let delta: [UInt8] = snapped ? [0x87, 0x40] : [0xb4, 0x40]
    #expect(data.suffix(5) == Data(delta + [0xff, 0x2f, 0]))
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_PITCH_DOWNLOAD"] == "1"))
func pitchNetworkInstall() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let model = try Model.read(registry, id: .pitch)
  let manager = ModelDownloadManager(model, support: dir, block: 4 << 20, fetch: HTTPS.fetch)
  #expect(try manager.installed() == nil)
  let archive = try await manager.download { _ in }
  #expect(try manager.installed() == archive)
  let file = dir.appendingPathComponent("Shedcraft/Models/\(model.id)/\(model.sha256).zip")
  var damaged = archive
  damaged[0] ^= 1
  try damaged.write(to: file)
  #expect(throws: Error.self) { try manager.installed() }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_MUSESCORE4"] != nil))
func museScoreNoteImport() async throws {
  let path = try #require(ProcessInfo.processInfo.environment["SHED_MUSESCORE4"])
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let project = try await makeProject(dir, fixture(3))
  let notes = [PitchNote(key: 64, start: 14400, end: 88000, bends: [])]
  for snapped in [false, true] {
    let input = dir.appendingPathComponent("notes-\(snapped).mid")
    let output = input.deletingPathExtension().appendingPathExtension("musicxml")
    let data = try NoteMIDI.encode(
      notes, range: 0..<144000, rate: 48000,
      grid: snapped ? project.resolvedGrid : nil)
    try data.write(to: input, options: .withoutOverwriting)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = ["-o", output.path, input.path]
    try process.run()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0)
    let xml = try String(contentsOf: output, encoding: .utf8)
    #expect(xml.contains("<step>E</step>"))
  }
}
