import Foundation
import ShedCore
import ShedDSP
import Testing

@testable import ShedAudio

struct AlternatingTests {
  @Test func monitorOnly() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    var p = try await makeProject(dir, fixture(1))
    p.stems = [StemKind.drums, .piano].map {
      StemTrack(kind: $0, generator: "fixture", source: p.primarySource.sha256,
                hash: p.primarySource.sha256)
    }
    p.stems[0].isSoloed = true
    p.stems[1].isMuted = true
    p.stems[1].gainDB = -6
    p.originalMix = false
    #expect(p.settings(alternating: .piano).alternatingStem == 0)
    p.loop = true
    let live = p.settings(alternating: .piano)
    #expect(live.alternatingStem == 6)
    #expect(live.voices.0.gain == 1)
    #expect(abs(live.voices.5.gain - 0.5012) < 0.001)
    #expect(p.settings().voices.5.gain == 0)
    #expect(p.settings(alternating: .bass).alternatingStem == 0)
    p.originalMix = true
    #expect(p.settings(alternating: .piano).alternatingStem == 0)
    p.originalMix = false
    p.stems.removeFirst()
    #expect(p.settings(alternating: .piano).alternatingStem == 0)
  }

  @Test func alternatingLoop() throws {
    let n = 48_000
    let tone = (0..<n).map { Float(sin(Double($0) * .pi / 60) * 0.5) }
    let zero = [Float](repeating: 0, count: n)
    let graph = try #require(shedCreate(48000, tone, tone, Int64(n)))
    defer { shedDestroy(graph) }
    // The target lives on the left, the backing instrument on the right.
    try #require(shedStage(graph, 5, tone, zero, Int64(n)))
    try #require(shedStage(graph, 0, zero, tone, Int64(n)))
    var s = ShedSettings()
    s.mask = 33
    s.speed = 1
    s.bpm = 120
    s.loop = true
    s.a = 2400
    s.b = 7200
    s.voices.0.gain = 1
    s.voices.5.gain = 0.5
    s.alternatingStem = 7
    #expect(!shedSend(graph, s, s.a, 1))
    s.alternatingStem = 2
    #expect(!shedSend(graph, s, s.a, 1))
    s.alternatingStem = 6
    var left = zero
    var right = zero
    var status = ShedStatus()
    func pull(_ frames: Int32) throws {
      shedRender(graph, &left, &right, frames)
      try #require(shedPoll(graph, &status))
      #expect(!shedFailed(graph))
    }
    try #require(shedSend(graph, s, s.a, 1))
    try pull(15_000)
    #expect(status.wraps == 3 && status.backingPass)
    for i in 0..<3 {
      let range = (i * 4800 + 500)..<((i + 1) * 4800)
      let solo = i.isMultiple(of: 2)
      #expect(abs(left[range].max()! - (solo ? 0.25 : 0)) < 0.02)
      #expect(abs(right[range].max()! - (solo ? 0 : 0.5)) < 0.02)
    }
    try #require(shedSend(graph, s, -1, 0))
    try pull(512)
    #expect(status.backingPass && !status.playing)
    try #require(shedSend(graph, s, -1, 1))
    try pull(512)
    #expect(status.backingPass && status.playing)
    s.voices.0.gain = 0.5
    try #require(shedSend(graph, s, -1, -1))
    try pull(1024)
    #expect(status.backingPass)
    #expect(abs(right[512..<1024].max()! - 0.25) < 0.02)
    try #require(shedSend(graph, s, s.a, -1))
    try pull(512)
    #expect(!status.backingPass)
    try pull(4288)
    #expect(status.backingPass)
    s.b += 480
    try #require(shedSend(graph, s, -1, -1))
    try pull(512)
    #expect(!status.backingPass)
    try pull(4768)
    #expect(status.backingPass)
    s.alternatingStem = 1
    try #require(shedSend(graph, s, -1, -1))
    try pull(512)
    #expect(!status.backingPass)
    s.alternatingStem = 0
    s.voices.0.gain = 0
    try #require(shedSend(graph, s, -1, -1))
    try pull(1200)
    #expect(abs(left[512..<1200].max()! - 0.25) < 0.02)
    #expect(right[512..<1200].max()! == 0)
    // Three passes through the loop at a time, speed changes only after two full pairs.
    s.alternatingStem = 6
    s.voices.0.gain = 1
    s.passes = 2
    s.step = 0.1
    s.target = 1.3
    try #require(shedSend(graph, s, s.a, 1))
    try pull(3 * 5280)
    #expect(status.speed == 1 && status.backingPass)
    try pull(5280)
    #expect(status.speed == 1.1 && !status.backingPass)
  }
}
