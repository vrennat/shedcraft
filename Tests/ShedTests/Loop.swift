import Foundation
import ShedAudio
import ShedCore
import ShedDSP
import Testing

@Test func minimumLoop() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await makeProject(dir, fixture())
  p.loop = true
  p.b = 2399
  #expect(throws: Error.self) { try p.validate() }
  p.b = 2400
  try p.validate()
  p.savedLoops = [SavedLoop("Tiny", 12, 14)]
  #expect(throws: Error.self) { try p.validate() }
}

@Test func loopGainAndClipGuard() throws {
  let x = [Float](repeating: 0.25, count: 4800)
  let hot = [Float](repeating: -1.5, count: x.count)
  let g = try #require(shedCreate(48000, x, hot, 4800))
  defer { shedDestroy(g) }
  var s = ShedSettings()
  s.speed = 1
  s.bpm = 120
  s.loop = true
  var l = x
  var r = x
  for size: Int64 in [2, 12, 48, 120, 2399, 2400] {
    s.b = size
    let accepted = shedSend(g, s, 0, 1)
    #expect(accepted == (size == 2400))
    if accepted {
      shedRender(g, &l, &r, 4800)
      let peak = l.map(abs).max()!
      #expect(peak <= 0.25001)
      #expect(r.min()! >= -1)
    }
  }
}

@Test func trainerResume() throws {
  var l = [Float](repeating: 0.1, count: 4800)
  var r = l
  let g = try #require(shedCreate(48000, l, r, 4800))
  defer { shedDestroy(g) }
  var s = ShedSettings()
  s.speed = 1
  s.bpm = 120
  s.loop = true
  s.b = 2400
  s.passes = 2
  s.step = 0.25
  s.target = 1.5
  var status = ShedStatus()
  func pull(_ n: Int32) {
    shedRender(g, &l, &r, n)
    #expect(shedPoll(g, &status))
  }
  #expect(shedSend(g, s, 0, 1))
  pull(4800)
  pull(1920)
  #expect(status.speed == 1.25)
  #expect(shedSend(g, s, -1, 0))
  pull(32)
  #expect(shedSend(g, s, -1, 1))
  pull(1920)
  #expect(status.speed == 1.5)
}

@Test func openLegacyTinyLoop() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await makeProject(dir, fixture())
  let url = dir.appendingPathComponent("Old.shed")
  try PackageStore.save(p, to: url)
  p.b = 12
  p.loop = true
  p.savedLoops = [SavedLoop("Last note", 47980, 48000)]
  try JSONEncoder().encode(p).write(
    to: url.appendingPathComponent("project.json"), options: .atomic)
  let track = try await Track.open(url)
  #expect(track.diskState == p)
  #expect(track.project.b == 2400)
  #expect(track.project.savedLoops.first?.a == 45600)
  try track.save(track.project, to: url, replacing: track.diskState)
}
