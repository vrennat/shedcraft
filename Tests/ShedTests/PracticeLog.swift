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

private func silence(_ levels: Int) -> [InputLevel] { .init(repeating: .init(rest: 0), count: levels) }
private func sound(_ levels: Int) -> [InputLevel] { .init(repeating: .init(rest: 0.1), count: levels) }

extension PracticeLog {
  func add(_ time: Day, on date: Date = .now, in zone: TimeZone = .current) throws {
    try add([Self.key(date, in: zone): time])
  }
}

/// One song’s mic, fed 100 ms at a time as the app does.
@MainActor private struct Practice {
  let control: MicControl
  let device = Mic()
  init(_ ledger: PracticeLedger) {
    control = MicControl(ledger: ledger)
    control.idleMinutes = { 0 }
  }
  func start() async {
    control.toggle(device, for: .timing) { true }
    await control.pending?.value
  }
  func hear(_ levels: [InputLevel], then each: () -> Void = {}) {
    for i in stride(from: 0, to: levels.count, by: 5) {
      device.levels += levels[i..<min(levels.count, i + 5)]
      control.update()
      each()
    }
  }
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

  // Already tomorrow where the time was saved. It still counts as history here.
  try log.add(.init(elapsed: 5, playing: 5), on: now, in: zone)
  let west = try log.week(to: now, in: try #require(TimeZone(identifier: "Pacific/Honolulu")))
  #expect(west.total == .init() && !west.hasEarlier && west.hasAny)
  #expect(PracticeHistory.time(45).contains("45") && !PracticeHistory.time(0).contains("s"))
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
  try log.clear()

  // Something else with that name is not ours to delete.
  try FileManager.default.createDirectory(at: log.file, withIntermediateDirectories: false)
  let notes = log.file.appending(path: "notes.txt")
  try Data("Keep".utf8).write(to: notes)
  #expect(throws: (any Error).self) { try log.clear() }
  #expect(FileManager.default.fileExists(atPath: notes.path))
}

@Test @MainActor func sessionsAddToTheDay() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let log = PracticeLog(folder: dir)
  func total() throws -> PracticeLog.Day { try log.week().total }
  let ledger = PracticeLedger(log)
  let first = Mic(), second = Mic()
  let control = MicControl(ledger: ledger)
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
  let next = MicControl(ledger: ledger)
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

/// A short rest adds its time to the playing once it ends, which can be right after a save.
@Test @MainActor func restsDoNotStopTheSaving() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let log = PracticeLog(folder: dir)
  let practice = Practice(PracticeLedger(log))
  await practice.start()
  practice.hear(silence(50) + sound(57 * 50) + silence(100))
  for _ in 0..<180 { practice.hear(silence(1) + sound(49)) }
  // Levels that arrived since the last update count too.
  practice.device.levels = sound(50)
  practice.control.stop()
  let summary = try #require(practice.control.summary)
  #expect(summary.elapsed == 241 && summary.playing == 240)
  #expect(try log.week().total == .init(elapsed: 241, playing: 240))
}

/// Every second counts toward the date it passed on, not the date it was saved on.
@Test @MainActor func timeCountsWhereAndWhenItPassed() async throws {
  let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
  let hawaii = try #require(TimeZone(identifier: "Pacific/Honolulu"))
  // Midnight on 9 March 2026 in Los Angeles.
  let midnight = Date(timeIntervalSince1970: 1_773_039_600)
  let cases: [(name: String, start: Double, change: (inout Date, inout TimeZone) -> Void, days: [Int])] = [
    ("midnight", -40, { _, _ in }, [40, 20]),
    ("asleep over midnight", -3600, { now, _ in now += 8 * 3600 }, [30, 30]),
    ("a flight west", 60, { _, here in here = hawaii }, [30, 30]),
    ("the clock set back", 60, { now, _ in now -= 12 * 3600 }, [30, 30]),
  ]
  for (name, start, change, days) in cases {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let log = PracticeLog(folder: dir)
    // Each batch arrives just after its last level passed.
    var now = midnight + start + 0.09, here = zone
    let practice = Practice(PracticeLedger(log) { (now, here) })
    await practice.start()
    practice.hear(silence(1) + sound(1499)) { now += 0.1 }
    change(&now, &here)
    practice.hear(sound(1500)) { now += 0.1 }
    practice.control.stop()
    let week = try log.week(to: midnight, in: zone)
    #expect(week.days.suffix(2).map(\.time.elapsed) == days, "\(name)")
    #expect(week.total.elapsed == 60, "\(name)")
  }
}

/// A rest counts on the day it happened, once the playing after it shows it was one.
@Test @MainActor func restOverMidnight() async throws {
  let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
  let midnight = Date(timeIntervalSince1970: 1_773_039_600)
  // Seconds of rest before midnight, and of playing before it that count.
  for (rest, playing) in [(2, 9), (3, 6)] {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let log = PracticeLog(folder: dir)
    var now = midnight - 10 + 0.09
    let practice = Practice(PracticeLedger(log) { (now, zone) })
    await practice.start()
    practice.hear(
      silence(50) + sound((9 - rest) * 50) + silence(rest * 50) + silence(rest == 3 ? 5 : 0)
        + sound(100)
    ) { now += 0.1 }
    practice.control.stop()
    let days = try log.week(to: midnight, in: zone).days.suffix(2).map(\.time)
    #expect(days == [.init(elapsed: 10, playing: playing), .init(elapsed: 2, playing: 2)])
  }
}

/// Another copy of Shedcraft is saving at that moment.
@Test(arguments: ["next session", "next song"])
@MainActor func timeSurvivesABusyFolder(_ next: String) async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let log = PracticeLog(folder: dir)
  let ledger = PracticeLedger(log)
  let first = Practice(ledger), second = Practice(ledger)
  await first.start()
  first.hear(silence(1) + sound(45 * 50 - 1))
  let folder = open(dir.path, O_RDONLY | O_DIRECTORY)
  try #require(flock(folder, LOCK_EX | LOCK_NB) == 0)
  if next == "next song" {
    second.control.continueTiming(from: first.control, on: second.device)
    await second.control.pending?.value
  } else {
    first.control.stop()
    await second.start()
  }
  #expect(ledger.failed)
  #expect(try log.week().total == .init())
  close(folder)
  second.hear(silence(1) + sound(15 * 50 - 1))
  second.control.stop()
  #expect(!ledger.failed)
  #expect(try log.week().total.elapsed == 60)
}

/// The lock was held when the window closed, and is free again when the app quits.
@Test @MainActor func quittingSavesWhatClosingCouldNot() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let log = PracticeLog(folder: dir.appending(path: "Practice"))
  let ledger = PracticeLedger(log)
  let practice = Practice(ledger)
  await practice.start()
  try FileManager.default.createDirectory(at: log.folder, withIntermediateDirectories: true)
  practice.hear(silence(50) + sound(29 * 50))
  let folder = open(log.folder.path, O_RDONLY | O_DIRECTORY)
  try #require(flock(folder, LOCK_EX | LOCK_NB) == 0)
  practice.control.stop()
  #expect(ledger.failed)
  close(folder)
  let document = PracticeDocument(
    shelf: Shelf(Library(folder: dir)), youtube: YouTubeImport(), practice: ledger)
  document.window.isReleasedWhenClosed = false
  #expect(await document.quit().value)
  #expect(!ledger.failed)
  #expect(try log.week().total == .init(elapsed: 30, playing: 29))
}

@Test @MainActor func closingTheSongTriesAgain() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let log = PracticeLog(folder: dir)
  let ledger = PracticeLedger(log)
  let practice = Practice(ledger)
  await practice.start()
  practice.hear(playing(30))
  let folder = open(dir.path, O_RDONLY | O_DIRECTORY)
  try #require(flock(folder, LOCK_EX | LOCK_NB) == 0)
  practice.control.toggle(practice.device, for: .timing) { true }
  #expect(ledger.failed)
  close(folder)
  practice.control.stop()
  #expect(!ledger.failed)
  #expect(try log.week().total.elapsed == 30)
}

/// Sound from before **Clear** can be on its way as long as a session listens for it.
@Test(arguments: [false, true]) @MainActor func clearingWaitsForTheSessionToEnd(
  restarting: Bool
) async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let log = PracticeLog(folder: dir)
  try log.add(.init(elapsed: 60, playing: 30))
  let practice = Practice(PracticeLedger(log))
  await practice.start()
  if restarting { practice.control.toggle(practice.device) { true } }
  practice.hear(playing(10))
  practice.control.clearHistory()
  #expect(try log.week().total.elapsed == 60)
  practice.control.toggle(practice.device, for: .timing) { true }
  #expect(try log.week().total.elapsed == 70)
  practice.device.levels = sound(5)
  practice.control.clearHistory()
  #expect(try !log.week().hasAny)
  await practice.start()
  // One level short of three seconds.
  if !restarting { practice.device.levels = [] }
  practice.hear(silence(1) + sound(148))
  practice.control.stop()
  #expect(try log.week().total.elapsed == 2)
}

@Test func clearingReportsAFolderItCannotUse() throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let log = PracticeLog(folder: dir.appending(path: "Practice"))
  try log.clear()  // Nothing there yet.
  try log.add(.init(elapsed: 60, playing: 30))
  try #require(chmod(log.folder.path, 0o600) == 0)
  #expect(throws: (any Error).self) { try log.clear() }
  try #require(chmod(log.folder.path, 0o700) == 0)
  #expect(try log.week().total.elapsed == 60)
  try log.clear()
  try log.clear()
  #expect(try !log.week().hasAny)
}

/// The session's last totals include a short rest that ended just before it did.
@Test(arguments: [false, true]) @MainActor func summaryMatchesTheDay(restarting: Bool) async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let log = PracticeLog(folder: dir)
  let practice = Practice(PracticeLedger(log))
  await practice.start()
  // The mic stays on for Auto-Restart after the session.
  if restarting { practice.control.toggle(practice.device) { true } }
  practice.hear(silence(50) + sound(100) + silence(100) + sound(5))
  practice.control.toggle(practice.device, for: .timing) { true }
  #expect(practice.control.enabled == restarting && !practice.control.timing)
  #expect(try log.week().total == .init(elapsed: 5, playing: 4))
  #expect(practice.control.summary?.elapsed == 5 && practice.control.summary?.playing == 4)
}

@Test @MainActor func clearingLeavesNothingBehind() async throws {
  for damaged in [false, true] {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let log = PracticeLog(folder: dir)
    if damaged { try Data("{".utf8).write(to: log.file) }
    let ledger = PracticeLedger(log)
    let practice = Practice(ledger)
    await practice.start()
    practice.hear(silence(1) + sound(80 * 50 - 1))
    practice.control.stop()
    #expect(ledger.failed == damaged)
    practice.control.clearHistory()
    #expect(!ledger.failed)
    #expect(!FileManager.default.fileExists(atPath: log.file.path))
    await practice.start()
    // Only what is practiced from here on.
    practice.hear(silence(1) + sound(3 * 50 - 1))
    practice.control.stop()
    #expect(try log.week().total.elapsed == 3)
  }
}
