import Accelerate
import Foundation
import ShedCore
import ShedDSP
import Testing

@testable import ShedAudio

/// Repeatable noise from −1 to 1.
private struct Noise {
  var state: UInt64
  mutating func next() -> Float {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return Float(state >> 40) / Float(1 << 23) - 1
  }
}

/// A made-up room with a player in it. The real graph plays the song, and its
/// output comes back into the graph's input through two speakers, late, with
/// echoes and a little distortion.
private struct Room {
  static let rate = 48000.0
  static let block = 512
  /// The input device's clock runs slightly fast.
  var inputRate = 48000.0 * 1.00005
  var speakers: Float = 0.3
  var latency = 0.045
  /// How long an echo takes to fall by 60 dB.
  var echo = 0.26
  /// From this second on, the speakers are this much louder.
  var turn: (at: Double, by: Float)?

  /// A direct sound and echoes four times as strong in all.
  private func response(_ seed: UInt64) -> [Float] {
    var noise = Noise(state: seed)
    let decay = Float(echo * Self.rate / 6.9)
    let level = 5 / decay.squareRoot()
    return (0..<Int(echo * 0.6 * Self.rate)).map {
      ($0 == 40 ? 1 : 0) + ($0 > 200 ? level * noise.next() * exp(-Float($0) / decay) : 0)
    }
  }
  private static func convolve(_ x: [Float], _ h: [Float]) -> [Float] {
    let padded = [Float](repeating: 0, count: h.count - 1) + x
    return vDSP.convolve(padded, withKernel: h.reversed())
  }

  /// The levels a session hears, without and with the split.
  func levels(song: PCM, player: [Float]) throws -> (
    raw: [InputLevel], split: [InputLevel], slowest: Duration
  ) {
    let count = song.left.count
    var settings = ShedSettings()
    settings.speed = 1
    settings.bpm = 120
    settings.b = Int64(count)
    func render(_ body: (OpaquePointer, Int, UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>) -> Void)
      throws
    {
      let graph = try #require(shedCreate(Self.rate, song.left, song.right, Int64(count)))
      defer { shedDestroy(graph) }
      shedTap(graph, true)
      try #require(shedSend(graph, settings, 0, 1))
      var l = [Float](repeating: 0, count: Self.block)
      var r = l
      for at in stride(from: 0, to: count - Self.block, by: Self.block) {
        shedRenderAt(graph, &l, &r, Int32(Self.block), 100 + Double(at) / Self.rate)
        body(graph, at, &l, &r)
      }
    }
    var left = [Float](repeating: 0, count: count)
    var right = left
    try render { _, at, l, r in
      for i in 0..<Self.block {
        left[at + i] = l[i]
        right[at + i] = r[i]
      }
    }
    let a = Self.convolve(left, response(1))
    let b = Self.convolve(right, response(2))
    var hiss = Noise(state: 3)
    let late = Int(latency * Self.rate)
    let microphone = (0..<count).map { i -> Float in
      var x: Float = 0
      if i >= late {
        x = speakers * (a[i - late] + 0.7 * b[i - late])
        if let turn, Double(i) / Self.rate > turn.at { x *= turn.by }
        x = x - 0.15 * x * x * x
      }
      return x + player[i] + 0.001 * hiss.next()
    }
    // The input's clock counts more samples in the same time.
    let step = Self.rate / inputRate
    let heard = (0..<Int(Double(count - 1) / step)).map { i -> Float in
      let at = Double(i) * step
      let whole = Int(at)
      let x = Float(at - Double(whole))
      return microphone[whole] * (1 - x) + microphone[min(whole + 1, count - 1)] * x
    }
    let echo = SpeakerEcho()
    var raw = [InputLevel]()
    var split = [InputLevel]()
    var slowest = Duration.zero
    var slice = ShedSlice()
    var new = [ShedLevel](repeating: ShedLevel(), count: 1024)
    try render { graph, at, _, _ in
      guard at + Self.block <= heard.count else { return }
      heard.withUnsafeBufferPointer {
        let start = $0.baseAddress! + at
        shedInput(
          graph, start, start, Int32(Self.block), inputRate, 100 + Double(at) / inputRate)
      }
      // The app looks about ten times a second.
      guard at / Self.block % 10 == 0 else { return }
      while shedOutputSlice(graph, &slice) { echo.play(slice) }
      while shedInputSlice(graph, &slice) { echo.hear(slice) }
      let n = Int(shedInputLevels(graph, &new, 1024))
      let began = ContinuousClock.now
      defer { slowest = max(slowest, ContinuousClock.now - began) }
      raw += new.prefix(n).map { InputLevel(rest: $0.level) }
      split += echo.levels(Array(new.prefix(n)))
    }
    return (raw, split, slowest)
  }
}

/// Seconds counted as playing.
private func playing(_ levels: [InputLevel]) -> Double {
  var time = PracticeTime()
  for level in levels { time.hear(level) }
  return time.playing
}

/// Changing chords over noise bursts, different on each side.
private func band(_ seconds: Double) -> PCM {
  let count = Int(seconds * Room.rate)
  var noise = Noise(state: 9)
  var left = [Float](repeating: 0, count: count)
  var right = left
  for i in 0..<count {
    let t = Double(i) / Room.rate
    let root = 110 * pow(2, Double([0, 5, 7, 3][Int(t * 2) % 4]) / 12)
    let hit = Float(exp(-(t * 4).truncatingRemainder(dividingBy: 1) * 6)) * noise.next()
    func voice(_ ratio: Double) -> Float {
      (1...6).reduce(0) { $0 + Float(sin(2 * .pi * root * ratio * Double($1) * t)) / Float($1) }
    }
    left[i] = 0.12 * voice(1) + 0.05 * voice(1.5) + 0.2 * hit
    right[i] = 0.05 * voice(1) + 0.12 * voice(1.26) + 0.15 * hit
  }
  return PCM(rate: Room.rate, left: left, right: right)
}
/// A melody with vibrato in the given seconds, silent elsewhere.
private func solo(_ seconds: Double, during: Range<Double>, level: Float) -> [Float] {
  (0..<Int(seconds * Room.rate)).map { i in
    let t = Double(i) / Room.rate
    guard during.contains(t) else { return 0 }
    let note = 247 * pow(2, Double([0, 3, 5, 10, 7][Int(t * 3) % 5]) / 12)
    let phase = 2 * .pi * note * t + 0.6 * sin(2 * .pi * 5.5 * t)
    return level * (1...5).reduce(0) { $0 + Float(sin(phase * Double($1))) / Float($1) }
  }
}

@Test func speakersAreNotThePlayer() throws {
  let song = band(30)
  let nobody = try Room().levels(song: song, player: solo(30, during: 0..<0, level: 0))
  // The problem: the song alone counts as playing.
  #expect(playing(nobody.raw) > 25)
  // It is counted only while the app is still learning the room.
  let learning = 500
  #expect(playing(nobody.split) < 8)
  #expect(playing(Array(nobody.split.dropFirst(learning))) == 0)
  let someone = try Room().levels(song: song, player: solo(30, during: 12..<22, level: 0.15))
  #expect(abs(playing(someone.split) - playing(nobody.split) - 10) < 1.5)
  var hall = Room()
  hall.echo = 0.5
  let echoing = try hall.levels(song: song, player: solo(30, during: 0..<0, level: 0))
  #expect(playing(Array(echoing.split.dropFirst(learning))) == 0)
}

@Test func headphonesLeaveTheLevelsAlone() throws {
  var room = Room()
  room.speakers = 0
  let (raw, split, _) = try room.levels(song: band(20), player: solo(20, during: 5..<15, level: 0.15))
  #expect(raw.count - split.count < 5)
  #expect(playing(split) == playing(raw))
  for (a, b) in zip(raw, split) { #expect(b.rest <= a.rest && b.rest > 0.8 * a.rest) }
}

/// A real song's stems: the rest of the band comes from the speakers and one
/// part is the player. Set SHED_ECHO_STEMS to the folder and SHED_ECHO_PART to
/// the part's name.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_ECHO_STEMS"] != nil))
func speakersWithARealSong() throws {
  let environment = ProcessInfo.processInfo.environment
  let folder = URL(filePath: try #require(environment["SHED_ECHO_STEMS"]))
  let part = environment["SHED_ECHO_PART"] ?? "guitar"
  let start = Double(environment["SHED_ECHO_START"] ?? "40")!
  let seconds = 40.0
  let count = Int(seconds * Room.rate)
  func excerpt(_ x: [Float], _ rate: Double, _ speed: Double = 1) -> [Float] {
    (0..<count).map { i in
      let at = (start + Double(i) / Room.rate * speed) * rate
      let whole = Int(at)
      guard whole + 1 < x.count else { return 0 }
      let y = Float(at - Double(whole))
      return x[whole] * (1 - y) + x[whole + 1] * y
    }
  }
  var left = [Float](repeating: 0, count: count)
  var right = left
  var player = left
  for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
  where file.pathExtension == "wav" {
    let pcm = try PCM.read(file)
    if file.lastPathComponent.hasPrefix(part) {
      // A person is never exactly with the record or in tune with it.
      player = vDSP.add(player, excerpt(pcm.left, pcm.rate, 1.003))
    } else {
      left = vDSP.add(left, excerpt(pcm.left, pcm.rate))
      right = vDSP.add(right, excerpt(pcm.right, pcm.rate))
    }
  }
  let song = PCM(rate: Room.rate, left: left, right: right)
  let silent = [Float](repeating: 0, count: count)
  var quiet = Room()
  quiet.speakers = 0
  let truth = playing(try quiet.levels(song: song, player: player).raw)
  func report(_ name: String, _ room: Room, _ player: [Float]) throws {
    let (raw, split, slowest) = try room.levels(song: song, player: player)
    let late = split.dropFirst(500)
    let rest = 20 * log10(vDSP.rootMeanSquare(late.map(\.rest)))
    let whole = 20 * log10(vDSP.rootMeanSquare(raw.dropFirst(500).map(\.rest)))
    print(
      String(
        format: "ECHO %@: counted %.1f s, before %.1f s, player alone %.1f s, level %.1f to %.1f dB, slowest %.2f ms",
        name, playing(split), playing(raw), truth, whole, rest,
        slowest / .milliseconds(1)))
  }
  try report("nobody", Room(), silent)
  try report("player", Room(), player)
  try report("quiet player", Room(), vDSP.multiply(0.3, player))
  var loud = Room()
  loud.speakers = 0.8
  try report("loud speakers, nobody", loud, silent)
  try report("loud speakers, player", loud, player)
  var turned = Room()
  turned.turn = (20, 2)
  try report("turned up, nobody", turned, silent)
  try report("headphones, player", quiet, player)
  var hall = Room()
  hall.echo = 0.5
  try report("echoing room, nobody", hall, silent)
  try report("echoing room, player", hall, player)
  try report("echoing room, quiet player", hall, vDSP.multiply(0.3, player))
}
