import Foundation
import Observation
import ShedAudio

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
  @ObservationIgnored private var unsaved = [String: PracticeLog.Day]()
  @ObservationIgnored private let clock: () -> (Date, TimeZone)

  init(
    _ log: PracticeLog, clock: @escaping () -> (Date, TimeZone) = { (.now, .autoupdatingCurrent) }
  ) {
    self.log = log
    self.clock = clock
  }

  /// Counts time that has just passed toward the date it is now, here.
  func add(_ time: PracticeLog.Day) {
    guard time != .init() else { return }
    let (date, zone) = clock()
    unsaved[PracticeLog.key(date, in: zone), default: .init()] += time
    // A crash loses a minute at most.
    if unsaved.values.reduce(0, { $0 + $1.elapsed }) >= 60 { save() }
  }

  func save() {
    guard !unsaved.isEmpty else { return }
    do {
      try log.add(unsaved)
      unsaved = [:]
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
