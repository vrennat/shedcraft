import Foundation
import ShedCore
import ShedDSP
import Testing

@testable import ShedAudio

@Suite(.serialized) struct StemTests {
  @Test func drumLock() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let song = fixture(3)
    var p = try await makeProject(dir, song)
    let silence = [Float](repeating: 0, count: song.left.count)
    var clicks = silence
    for i in stride(from: 24000, through: 120000, by: 24000) {
      for k in 0..<960 {
        clicks[i + k] = Float(sin(2 * .pi * 1200 * Double(k) / 48000) * exp(-Double(k) / 200))
      }
    }
    p.originalMix = false
    var audio = StemAudio()
    p.automaticParts = StemKind.allCases
    for kind in StemKind.allCases {
      let stem = StemTrack(
        kind: kind, generator: kind == .other ? StemTrack.residualID : StemTrack.megaID,
        source: p.primarySource.sha256, hash: p.primarySource.sha256
      )
      p.stems.append(stem)
      audio[stem.id] = PCM(
        rate: 48000, left: kind == .drums ? clicks : silence,
        right: kind == .synth ? song.right : silence)
    }
    for speed in [0.5, 1] {
      p.speedRatio = speed
      p.semitones = 0
      let reference = try Bounce.render(song, p, loop: false, audio: audio)
      p.semitones = -3
      let shifted = try Bounce.render(song, p, loop: false, audio: audio)
      let cents = 1200 * log2(frequency(shifted.right) / 440)
      #expect(abs(cents + 300) <= 2)
      #expect(shifted.left.elementsEqual(reference.left) { $0.bitPattern == $1.bitPattern })
      for i in stride(from: 24000, through: 120000, by: 24000) {
        let at = Int(Double(i) / speed)
        let window = at - 4800..<at + 4800
        let a = try #require(reference.left[window].firstIndex { abs($0) > 0.08 })
        let b = try #require(shifted.left[window].firstIndex { abs($0) > 0.08 })
        #expect(abs(a - b) <= 48)
      }

      // Change key during the second click, at a 512-frame block boundary.
      let n = Int64(song.left.count)
      let graph = try #require(shedCreate(song.rate, song.left, song.right, n))
      defer { shedDestroy(graph) }
      for stem in p.stems {
        let pcm = try #require(audio[stem.id])
        #expect(shedStage(graph, Int32(stem.kind.slot), pcm.left, pcm.right, n))
      }
      let split = Int(48_128 / speed)
      let count = reference.left.count - split
      try #require(count >= split)
      var left = [Float](repeating: 0, count: count)
      var right = left
      p.semitones = 0
      #expect(shedSend(graph, p.settings(), 0, 1))
      shedRender(graph, &left, &right, Int32(split))
      p.semitones = -3
      #expect(shedSend(graph, p.settings(), -1, -1))
      shedRender(graph, &left, &right, Int32(count))
      #expect(!shedFailed(graph))
      #expect(left.elementsEqual(reference.left[split...]) { $0.bitPattern == $1.bitPattern })
      #expect(abs(1200 * log2(frequency(right) / 440) + 300) <= 2)
    }
  }

  @Test func mixerState() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let song = fixture(2)
    var p = try await makeProject(dir, song)
    var audio = StemAudio()
    for kind in [StemKind.drums, .bass] {
      let stem = StemTrack(
        kind: kind, generator: "fixture", source: p.primarySource.sha256,
        hash: p.primarySource.sha256
      )
      p.stems.append(stem)
      audio[stem.id] = song
    }
    p.originalMix = false
    p.stems[1].isSoloed = true
    p.stems[1].gainDB = -6
    p.stems[1].octaveUpMonitor = true
    p.a = 24000
    p.b = 72000
    let result = try Bounce.render(song, p, loop: true, audio: audio)
    #expect(result.left.count == 48000)
    #expect(abs(frequency(result.left) - 880) < 1)
    #expect((0.21...0.29).contains(result.left[12000..<36000].max()!))
    p.stems[1].isMuted = true
    let muted = try Bounce.render(song, p, loop: true, audio: audio)
    #expect(muted.left.allSatisfy { $0 == 0 })
    p.originalMix = true
    let original = try Bounce.render(song, p, loop: false)
    #expect(original.left == song.left)
  }

  @Test func liveSwitchKeepsClockAndRamps() throws {
    let song = fixture(2)
    let n = Int64(song.left.count)
    let graph = try #require(shedCreate(48000, song.left, song.right, n))
    defer { shedDestroy(graph) }
    var s = ShedSettings()
    s.speed = 0.5
    s.pitch = -3
    s.bpm = 120
    s.a = 1000
    s.b = 26000
    s.loop = true
    var l = [Float](repeating: 0, count: 512)
    var r = l
    var position = ShedStatus()
    #expect(shedSend(graph, s, 1000, 1))
    var last: Float = 0
    for i in 0..<120 {
      if i == 35 || i == 70 {
        s.pitch = i == 35 ? 2 : -3
        #expect(shedSend(graph, s, -1, -1))
      }
      if i == 80 {
        #expect(shedStage(graph, 0, song.left, song.right, n))
        s.mask = 1
        s.voices.0.gain = 1
        #expect(shedSend(graph, s, -1, -1))
      }
      if i == 110 {
        s.voices.0.gain = 0
        #expect(shedSend(graph, s, -1, -1))
      }
      shedRender(graph, &l, &r, 512)
      #expect(shedPoll(graph, &position))
      #expect(position.frame == Int64(1000 + (i + 1) * 256 % 25000))
      #expect(position.playing && !shedFailed(graph))
      if [35, 70, 80, 110].contains(i) {
        #expect(abs(last - l[0]) < 0.08)
        #expect(l.prefix(240).contains { abs($0) > 0.03 })
      }
      if i == 110 { #expect(l.suffix(32).allSatisfy { $0 == 0 }) }
      last = l.last!
    }
    #expect(position.wraps == 1)
  }
}
