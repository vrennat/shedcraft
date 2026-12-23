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

  /// Plays the song through the real graph, a block at a time, until `body` says stop.
  func render(
    _ song: PCM, stems: [PCM], tapped: Bool = true,
    _ body: (OpaquePointer, Int, UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>) -> Bool
  ) throws {
    let count = song.left.count
    var settings = ShedSettings()
    settings.speed = 1
    settings.bpm = 120
    settings.b = Int64(count)
    settings.loop = true
    settings.holdBeats = 1.5
    settings.restartBeats = 2
    let graph = try #require(shedCreate(Self.rate, song.left, song.right, Int64(count)))
    defer { shedDestroy(graph) }
    // The song without the player's part, and that part, muted.
    for (slot, stem) in stems.enumerated() {
      try #require(shedStage(graph, Int32(slot), stem.left, stem.right, Int64(count)))
      settings.mask |= 1 << slot
      settings.targetStem = Int32(slot + 1)
    }
    settings.voices.0.gain = 1
    shedTap(graph, tapped)
    try #require(shedSend(graph, settings, 0, 1))
    var l = [Float](repeating: 0, count: Self.block)
    var r = l
    for at in stride(from: 0, to: count - Self.block, by: Self.block) {
      shedRenderAt(graph, &l, &r, Int32(Self.block), 100 + Double(at) / Self.rate)
      guard body(graph, at, &l, &r) else { return }
    }
  }

  /// What the microphone hears while the song plays.
  func microphone(song: PCM, stems: [PCM] = [], player: [Float]) throws -> [Float] {
    microphone(with: player, over: try speakers(playing: song, stems: stems))
  }
  /// The song as it reaches the microphone.
  func speakers(playing song: PCM, stems: [PCM] = []) throws -> [Float] {
    let count = song.left.count
    var left = [Float](repeating: 0, count: count)
    var right = left
    try render(song, stems: stems, tapped: false) { _, at, l, r in
      for i in 0..<Self.block {
        left[at + i] = l[i]
        right[at + i] = r[i]
      }
      return true
    }
    let a = Self.convolve(left, response(1))
    let b = Self.convolve(right, response(2))
    let late = Int(latency * Self.rate)
    return (0..<count).map { i -> Float in
      var x: Float = 0
      if i >= late {
        x = speakers * (a[i - late] + 0.7 * b[i - late])
        if let turn, Double(i) / Self.rate > turn.at { x *= turn.by }
        x = x - 0.15 * x * x * x
      }
      return x
    }
  }
  func microphone(with player: [Float], over song: [Float]) -> [Float] {
    let count = song.count
    var hiss = Noise(state: 3)
    let microphone = (0..<count).map { song[$0] + player[$0] + 0.001 * hiss.next() }
    // The input's clock counts more samples in the same time.
    let step = Self.rate / inputRate
    return (0..<Int(Double(count - 1) / step)).map { i -> Float in
      let at = Double(i) * step
      let whole = Int(at)
      let x = Float(at - Double(whole))
      return microphone[whole] * (1 - x) + microphone[min(whole + 1, count - 1)] * x
    }
  }
  func hear(_ heard: [Float], _ at: Int, _ graph: OpaquePointer) -> Bool {
    guard at + Self.block <= heard.count else { return false }
    heard.withUnsafeBufferPointer {
      let start = $0.baseAddress! + at
      shedInput(graph, start, start, Int32(Self.block), inputRate, 100 + Double(at) / inputRate)
    }
    return true
  }

  /// The levels a session hears, without and with the split.
  func levels(song: PCM, player: [Float]) throws -> (
    raw: [InputLevel], split: [InputLevel], slowest: Duration
  ) {
    let heard = try microphone(song: song, player: player)
    let echo = SpeakerEcho()
    var raw = [InputLevel]()
    var split = [InputLevel]()
    var slowest = Duration.zero
    var slice = ShedSlice()
    var new = [ShedLevel](repeating: ShedLevel(), count: 1024)
    try render(song, stems: []) { graph, at, _, _ in
      guard hear(heard, at, graph) else { return false }
      while shedOutputSlice(graph, &slice) { echo.play(slice) }
      while shedInputSlice(graph, &slice) { echo.hear(slice) }
      let n = Int(shedInputLevels(graph, &new, 1024))
      let began = ContinuousClock.now
      defer { slowest = max(slowest, ContinuousClock.now - began) }
      raw += new.prefix(n).map { InputLevel(rest: $0.level) }
      split += echo.levels(Array(new.prefix(n))).map(\.input)
      return true
    }
    return (raw, split, slowest)
  }

  /// When Auto-Restart first restarts the loop, in seconds, with or without the
  /// song taken out.
  func restart(
    song: PCM, stems: [PCM] = [], heard: [Float], split: Bool = true,
    trace: ((Double, SpeakerEcho.Level, ShedStatus) -> Void)? = nil
  ) throws -> Double? {
    let echo = SpeakerEcho()
    var found: Double?
    var listening = false
    var status = ShedStatus()
    try render(song, stems: stems) { graph, at, _, _ in
      while shedPoll(graph, &status) {}
      if status.restarts > 0 {
        found = Double(at) / Self.rate
        return false
      }
      if !listening { shedListen(graph, true) }
      listening = true
      guard hear(heard, at, graph) else { return false }
      if split {
        for level in ShedAudio.hear(graph, echo) { trace?(Double(at) / Self.rate, level, status) }
      } else {
        var level = ShedLevel()
        while shedInputLevels(graph, &level, 1) > 0 {
          shedHear(
            graph, ShedHeard(level: level, rest: level.level, song: 0, loud: true, learned: true))
        }
      }
      return true
    }
    return found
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

/// Plucked notes, stopped short at the given second.
private func plucks(_ seconds: Double, until stop: Double, level: Float) -> [Float] {
  (0..<Int(seconds * Room.rate)).map { i in
    let t = Double(i) / Room.rate
    guard t < stop else { return 0 }
    let note = 247 * pow(2, Double([0, 3, 5, 10, 7][Int(t * 3) % 5]) / 12)
    let ring = level * Float(exp(-(t * 3).truncatingRemainder(dividingBy: 1) * 2))
    return ring * (1...5).reduce(0) { $0 + Float(sin(2 * .pi * note * t * Double($1))) / Float($1) }
  }
}

@Test(arguments: [0, 0.3] as [Float]) func stoppingRestartsTheLoop(speakers: Float) throws {
  let song = band(24)
  var room = Room()
  room.speakers = speakers
  let heard = try room.speakers(playing: song)
  func restart(until stop: Double, level: Float = 0.3) throws -> Double? {
    let player = plucks(24, until: stop, level: level)
    return try room.restart(song: song, heard: room.microphone(with: player, over: heard))
  }
  // One and a half beats after the last note.
  let stopped = try #require(try restart(until: 15.1))
  #expect(abs(stopped - 15.85) < 0.3)
  #expect(try restart(until: 24) == nil)
  #expect(try restart(until: 0) == nil)
  // Too soft to tell from the song is not the same as stopped.
  #expect(try restart(until: 24, level: 0.03) == nil)
}

/// Part of a real song, with one of its stems played by somebody in the room.
private struct Excerpt {
  /// The rest of the band.
  let song: PCM
  /// The same, and the player's part as recorded.
  let stems: [PCM]
  let player: [Float]

  init(_ folder: URL, part: String, start: Double, seconds: Double) throws {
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
    var (right, player, target) = (left, left, PCM(rate: Room.rate, left: left, right: left))
    for file in try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil)
    where file.pathExtension == "wav" {
      let pcm = try PCM.read(file)
      if file.lastPathComponent.hasPrefix(part) {
        // A person is never exactly with the record or in tune with it.
        player = excerpt(pcm.left, pcm.rate, 1.003)
        target = PCM(
          rate: Room.rate, left: excerpt(pcm.left, pcm.rate), right: excerpt(pcm.right, pcm.rate))
      } else {
        left = vDSP.add(left, excerpt(pcm.left, pcm.rate))
        right = vDSP.add(right, excerpt(pcm.right, pcm.rate))
      }
    }
    song = PCM(rate: Room.rate, left: left, right: right)
    stems = [song, target]
    self.player = player
  }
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
  let take = try Excerpt(folder, part: part, start: start, seconds: 40)
  let (song, player) = (take.song, take.player)
  let count = player.count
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

/// Loop restarts with a real song. The player stops at several times, or never.
/// Set SHED_RESTART_STEMS to the folder, SHED_ECHO_PART to the player's part and
/// SHED_ECHO_START to where in the song to begin.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_RESTART_STEMS"] != nil))
func restartsWithARealSong() throws {
  let environment = ProcessInfo.processInfo.environment
  let folder = URL(filePath: try #require(environment["SHED_RESTART_STEMS"]))
  let part = environment["SHED_ECHO_PART"] ?? "guitar"
  let start = Double(environment["SHED_ECHO_START"] ?? "40")!
  let take = try Excerpt(folder, part: part, start: start, seconds: 32)
  var quiet = Room()
  quiet.speakers = 0
  var hall = Room()
  hall.echo = 0.5
  var loud = Room()
  loud.speakers = 0.8
  var faint = Room()
  faint.speakers = 0.02
  let rooms = [
    ("headphones", quiet), ("speakers", Room()), ("hall", hall), ("loud", loud), ("faint", faint),
  ]
  let songs = try rooms.map { try $0.1.speakers(playing: take.song, stems: take.stems) }
  func report(_ name: String, _ player: [Float]) throws {
    func run(_ room: Int, split: Bool = true) throws -> String {
      let heard = rooms[room].1.microphone(with: player, over: songs[room])
      return try rooms[room].1.restart(
        song: take.song, stems: take.stems, heard: heard, split: split
      ).map { String(format: "%.2f", $0) } ?? "-"
    }
    var line = "RESTART \(folder.lastPathComponent)-\(part) \(start) \(name)"
    line += " alone \(try run(0, split: false)) before \(try run(1, split: false))"
    for (room, (label, _)) in rooms.enumerated() { line += " \(label) \(try run(room))" }
    print(line)
  }
  try report("nobody 0", [Float](repeating: 0, count: take.player.count))
  for gain: Float in [1, 0.3] {
    for stop in [12.0, 17, 22, 27, 99] {
      try report(
        "\(gain) \(stop)",
        take.player.enumerated().map { Double($0) / Room.rate < stop ? gain * $1 : 0 })
    }
  }
}

/// What the mic delivered before `forget` never comes out, wherever it waits. Nothing after
/// it is lost.
@Test(arguments: [false, true]) func forgettingWhatTheMicHeard(processed: Bool) async throws {
  let silence = [Float](repeating: 0, count: 48000)
  let graph = try #require(shedCreate(48000, silence, silence, 48000))
  defer { shedDestroy(graph) }
  shedTap(graph, true)
  let listener = Listener(graph: graph)
  defer { listener.stop() }
  var heard = 0
  func hear(_ level: Float, _ blocks: Int) {
    let sound = [Float](repeating: level, count: 960)
    for _ in 0..<blocks {
      shedInput(graph, sound, sound, 960, 48000, 100 + Double(heard) / 50)
      heard += 1
    }
  }
  // These wait to have the song taken out, because nothing was played yet.
  hear(0.5, 10)
  if processed { try await Task.sleep(for: .milliseconds(100)) }
  listener.forget()
  hear(0.25, 1)
  hear(0, 9)
  var (l, r) = (silence, silence)
  for i in 0..<heard + 5 { shedRenderAt(graph, &l, &r, 960, 100 + Double(i) / 50) }
  // Pushes the last of them out.
  hear(0, 5)
  var levels = [InputLevel]()
  let end = ContinuousClock.now + .seconds(5)
  while levels.count < 10, ContinuousClock.now < end {
    levels += listener.take()
    try await Task.sleep(for: .milliseconds(5))
  }
  #expect(levels.count >= 10 && levels.count <= 15)
  #expect(levels.first?.rest == 0.25 && levels.dropFirst().allSatisfy { $0.rest == 0 })
}
