import Foundation
import Observation
import ShedAudio
import ShedCore

/// Adds up practice time as it passes and saves it about once a minute. The app
/// shares one, so time that could not be saved outlives its session, and opening
/// another song can’t count it twice.
@MainActor @Observable final class PracticeLedger {
  static let shared = PracticeLedger(.standard())

  let log: PracticeLog
  /// Changes when the saved days may have.
  private(set) var changes = 0
  /// The last attempt to save or clear failed. The next save includes its time.
  private(set) var failed = false
  /// Levels of 20 ms on one date.
  private struct Heard {
    var elapsed = 0, playing = 0
    /// Part of the rest under way, which counts as playing if the playing resumes soon.
    var resting = 0
  }
  @ObservationIgnored private var unsaved = [String: Heard]()
  /// Levels since the last attempt to save.
  @ObservationIgnored private var waiting = 0
  @ObservationIgnored private let clock: () -> (Date, TimeZone)

  init(
    _ log: PracticeLog, clock: @escaping () -> (Date, TimeZone) = { (.now, .autoupdatingCurrent) }
  ) {
    self.log = log
    self.clock = clock
  }

  /// Takes what `PracticeTime` made of each level. The last one has just passed, and
  /// each counts toward the date it was then, here.
  func hear(_ levels: [Int]) {
    guard !levels.isEmpty else { return }
    let (now, zone) = clock()
    func key(_ i: Int) -> String {
      PracticeLog.key(now - Double(levels.count - 1 - i) / PracticeTime.rate, in: zone)
    }
    let first = key(0), last = key(levels.count - 1)
    for (i, played) in levels.enumerated() {
      let today = first == last ? last : key(i)
      unsaved[today, default: Heard()].elapsed += 1
      guard played > 0 else {
        unsaved[today]!.resting += 1
        continue
      }
      unsaved[today]!.playing += 1
      for day in unsaved.keys {
        if played > 1 { unsaved[day]!.playing += unsaved[day]!.resting }
        unsaved[day]!.resting = 0
      }
    }
    waiting += levels.count
    // A crash loses a minute at most.
    if waiting >= 60 * Int(PracticeTime.rate) { save() }
  }

  /// Saves the whole seconds. What is left of them counts next time.
  func save() {
    waiting = 0
    let rate = Int(PracticeTime.rate)
    let days = unsaved.mapValues {
      PracticeLog.Day(elapsed: $0.elapsed / rate, playing: $0.playing / rate)
    }.filter { $0.value != .init() }
    guard !days.isEmpty else { return }
    do {
      try log.add(days)
      for (key, time) in days {
        unsaved[key]!.elapsed -= time.elapsed * rate
        unsaved[key]!.playing -= time.playing * rate
      }
      failed = false
      changes += 1
    } catch { failed = true }
  }

  func clear() {
    do {
      try log.clear()
      unsaved = [:]
      failed = false
    } catch { failed = true }
    changes += 1
  }
}
