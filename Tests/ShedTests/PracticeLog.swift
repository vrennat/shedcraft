import Foundation
import ShedCore
import Testing

@testable import ShedApp
@testable import ShedAudio

private final class Mic: PracticeInput {
  var inputRunning = false
  var levels = [InputLevel]()
  func startInput() throws -> Bool {
    inputRunning = true
    return false
  }
  func stopInput() { inputRunning = false }
  func restartOnDropout(_ enabled: Bool) {}
  func inputLevels() -> [InputLevel] {
    defer { levels = [] }
    return levels
  }
}
/// The first level is quiet, so the rest stand out from the room.
private func playing(_ seconds: Int) -> [InputLevel] {
  [InputLevel(rest: 0)] + [InputLevel](repeating: .init(rest: 0.1), count: 50 * seconds - 1)
}

@Test func practiceDays() throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let log = PracticeLog(folder: dir.appending(path: "Library"))
  let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
  // Half past midnight on 9 March 2026 in Los Angeles, the day after its clocks changed.
  let now = Date(timeIntervalSince1970: 1_773_041_400)
  #expect(try log.week(to: now, in: zone).total == .init())
  #expect(!FileManager.default.fileExists(atPath: log.file.path))
  try log.add(.init(elapsed: 60, playing: 40), on: now, in: zone)
  try log.add(.init(elapsed: 30, playing: 5), on: now, in: zone)
  try log.add(.init(elapsed: 100, playing: 50), on: now - 3600, in: zone)
  try log.add(.init(elapsed: 7, playing: 7), on: now - 7 * 86_400, in: zone)
  let week = try log.week(to: now, in: zone)
  #expect(week.days.map(\.time.elapsed) == [0, 0, 0, 0, 0, 100, 90])
  #expect(week.total == .init(elapsed: 190, playing: 95) && week.hasEarlier)
  let earlier = try log.week(1, to: now, in: zone)
  #expect(earlier.days.map(\.time.elapsed) == [0, 0, 0, 0, 0, 7, 0] && !earlier.hasEarlier)
  // Only the totals are kept.
  let text = try String(contentsOf: log.file, encoding: .utf8)
  #expect(
    text == #"{"days":{"2026-03-01":{"elapsed":7,"playing":7},"2026-03-08":{"elapsed":100,"playing":50},"2026-03-09":{"elapsed":90,"playing":45}},"format":1}"#)
  try log.clear()
  #expect(try log.week(to: now, in: zone).total == .init())
  try log.clear()
}

@Test func damagedPracticeDays() throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let log = PracticeLog(folder: dir)
  for text in [
    "{", #"{"format":2,"days":{}}"#, #"{"format":1,"days":{"2026-03-01":{"elapsed":1,"playing":2}}}"#,
    #"{"format":1,"days":{"2026-03-01":{"elapsed":9223372036854775807,"playing":1}}}"#,
    #"{"format":1,"days":{"2026-03-01":{"elapsed":-5,"playing":-9}}}"#,
  ] {
    try Data(text.utf8).write(to: log.file)
    #expect(throws: (any Error).self) { try log.week() }
    #expect(throws: (any Error).self) { try log.add(.init(elapsed: 1, playing: 1)) }
    #expect(try String(contentsOf: log.file, encoding: .utf8) == text)
  }
  try log.clear()
  try log.add(.init(elapsed: 1, playing: 1))
  #expect(try log.week().total.elapsed == 1)
}

@Test @MainActor func sessionsAddToTheDay() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let log = PracticeLog(folder: dir)
  func total() throws -> PracticeLog.Day { try log.week().total }
  let first = Mic(), second = Mic()
  let control = MicControl(log: log)
  control.idleMinutes = { 0 }
  control.toggle(first, for: .timing) { true }
  await control.pending?.value
  first.levels = playing(59)
  control.update()
  #expect(try total().elapsed == 0)
  first.levels = playing(2)
  control.update()
  #expect(try total().elapsed == 61)
  first.levels = playing(9)
  control.update()
  // Another song: what was timed so far counts once.
  let next = MicControl(log: log)
  next.idleMinutes = { 0 }
  next.continueTiming(from: control, on: second)
  await next.pending?.value
  #expect(try total().elapsed == 70)
  second.levels = playing(5)
  next.update()
  // Mic Auto-Restart keeps the input on after the session ends.
  next.toggle(second) { true }
  next.toggle(second, for: .timing) { true }
  #expect(next.enabled && !next.timing)
  #expect(try total() == .init(elapsed: 75, playing: try #require(next.summary).playing))
  next.stop()
  #expect(try total().elapsed == 75)
  // Quitting or losing the mic in the middle of a session.
  next.toggle(second, for: .timing) { true }
  await next.pending?.value
  second.levels = playing(4)
  second.inputRunning = false
  next.update()
  #expect(!next.timing)
  #expect(try total().elapsed == 79)
}

@Test @MainActor func unsavedTimeIsAddedLater() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let log = PracticeLog(folder: dir)
  try Data("{".utf8).write(to: log.file)
  let device = Mic()
  let control = MicControl(log: log)
  control.idleMinutes = { 0 }
  control.toggle(device, for: .timing) { true }
  await control.pending?.value
  device.levels = playing(70)
  control.update()
  #expect(control.logFailed)
  control.clearLog()
  #expect(!control.logFailed)
  device.levels = playing(1)
  control.update()
  #expect(try log.week().total.elapsed == 71)
  control.stop()
}
