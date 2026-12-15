import AVFoundation
import Foundation
import Testing

@testable import ShedAudio

/// Plays composed songs on sampled instruments, for scoring the whole pipeline
/// (beats, separation and analysis) on realistic audio:
/// `SHED_RENDER=<folder> swift test --filter render`, then point `tracks` at it.
/// `SHED_RENDER_SEEDS=0-23` chooses the songs. Uses macOS's General MIDI bank
/// and, when present, Logic's sampled instruments; the audio is not distributed.
/// What a rendered song was composed from, saved beside its audio.
struct Truth: Codable {
  struct Key: Codable {
    let start, end: Double
    let tonic: Int
    let minor: Bool
  }
  /// The one key of a composed song. Annotated recordings give `keys`, or none.
  let tonic: Int?
  let minor: Bool?
  let bpm: Double
  let beats: [Double]
  let chords: [Song.Chord]
  let sections: [Song.Section]
  /// Absent for composed songs, where every fourth beat starts a bar.
  var downbeats: [Double]? = nil
  var keys: [Key]? = nil
}

private let folder = ProcessInfo.processInfo.environment["SHED_RENDER"]

private let generalMIDI = URL(
  fileURLWithPath:
    "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls")

private enum Voice {
  case midi(Int)
  /// Logic maps its basses as written, an octave above where they sound.
  case logic(String, fallback: Int)
  case drums

  /// Loads the instrument and returns the semitones to add to each note.
  func load(_ sampler: AVAudioUnitSampler) throws -> Int {
    func program(_ number: Int, bank: UInt8 = 0x79) throws {
      try sampler.loadSoundBankInstrument(
        at: generalMIDI, program: UInt8(number), bankMSB: bank, bankLSB: 0)
    }
    switch self {
    case .midi(let number): try program(number)
    case .drums: try program(0, bank: 0x78)
    case .logic(let path, let fallback):
      let url = URL(
        fileURLWithPath: "/Library/Application Support/Logic/Sampler Instruments/" + path)
      if (try? sampler.loadInstrument(at: url)) != nil {
        return path.hasPrefix("02 Bass") ? 12 : 0
      }
      print("Render fallback for", path)
      try program(fallback)
    }
    return 0
  }
}

private let keyboards: [Voice] = [
  .midi(0),
  .midi(25),
  .logic("08 Guitars/Vintage Strat.exs", fallback: 27),
  .midi(4), .midi(16), .midi(89), .midi(48),
]
private let basses: [Voice] = [
  .logic("02 Bass/01 Acoustic Bass/Upright Jazz Bass.exs", fallback: 32),
  .logic("02 Bass/02 Electric Bass/Fingerstyle Electric Bass.exs", fallback: 33),
  .midi(38),
]
/// Sax, synth lead, choir, trumpet, flute, clean guitar.
private let leads: [Voice] = [.midi(65), .midi(81), .midi(52), .midi(56), .midi(73), .midi(27)]

private func render(_ score: Song, seed: Int, to url: URL) throws {
  var rng = Random(state: UInt64(seed) &+ 99)
  let rate = 44100.0
  let engine = AVAudioEngine()
  let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
  try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
  let voices: [Song.Part: Voice] = [
    .keys: keyboards.randomElement(using: &rng)!, .bass: basses.randomElement(using: &rng)!,
    .lead: leads.randomElement(using: &rng)!, .drums: .drums,
  ]
  let levels: [Song.Part: Float] = [.keys: 0.8, .bass: 0.9, .lead: 0.6, .drums: 0.7]
  var samplers = [Song.Part: AVAudioUnitSampler]()
  for part in Song.Part.allCases {
    let sampler = AVAudioUnitSampler()
    engine.attach(sampler)
    engine.connect(sampler, to: engine.mainMixerNode, format: format)
    samplers[part] = sampler
  }
  engine.mainMixerNode.outputVolume = 0.5
  try engine.start()
  // Recordings are rarely exactly at concert pitch.
  let cents = Float.random(in: -30...30, using: &rng)
  var transpose = [Song.Part: Int]()
  for (part, sampler) in samplers {
    transpose[part] = try voices[part]!.load(sampler)
    sampler.volume = levels[part]!
    if part != .drums { sampler.globalTuning = cents }
  }

  // Note offs sort before note ons, so repeated pitches retrigger.
  var events = [(time: Double, on: Bool, note: Song.Note)]()
  for note in score.notes {
    events.append((note.start, true, note))
    events.append((note.start + note.length, false, note))
  }
  events.sort { $0.time == $1.time ? !$0.on && $1.on : $0.time < $1.time }
  let total = Int((score.sections.last!.end + 2) * rate)
  let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 512)!
  var left = [Float]()
  var right = [Float]()
  var next = 0
  while left.count < total {
    while next < events.count && Int(events[next].time * rate) < left.count + 256 {
      let event = events[next]
      let sampler = samplers[event.note.part]!
      let pitch = UInt8(event.note.midi + transpose[event.note.part]!)
      if event.on {
        sampler.startNote(
          pitch, withVelocity: UInt8(event.note.velocity), onChannel: 0)
      } else {
        sampler.stopNote(pitch, onChannel: 0)
      }
      next += 1
    }
    let status = try engine.renderOffline(512, to: buffer)
    try #require(status == .success)
    left += UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
    right += UnsafeBufferPointer(start: buffer.floatChannelData![1], count: Int(buffer.frameLength))
  }
  engine.stop()
  let peak = max(left.map(abs).max() ?? 0, right.map(abs).max() ?? 0)
  try #require(peak > 0.001, "silent render")
  let gain = 0.8 / peak
  try PCM(rate: rate, left: left.map { $0 * gain }, right: right.map { $0 * gain }).write(url)
}

@Test(.enabled(if: folder != nil))
func renderSongs() throws {
  let output = URL(fileURLWithPath: try #require(folder))
  try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
  let range = (ProcessInfo.processInfo.environment["SHED_RENDER_SEEDS"] ?? "0-23")
    .split(separator: "-").compactMap { Int($0) }
  for seed in range[0]...range[range.count - 1] {
    let name = "song-\(String(format: "%04d", seed))"
    let score = compose(seed: seed)
    try render(score, seed: seed, to: output.appending(path: name + ".wav"))
    let truth = Truth(
      tonic: score.tonic, minor: score.minor, bpm: score.bpm, beats: score.beats,
      chords: score.chords, sections: score.sections)
    try JSONEncoder().encode(truth).write(to: output.appending(path: name + ".truth.json"))
    print("Rendered", name)
  }
}
