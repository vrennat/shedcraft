import Foundation
import ShedCore

/// How long someone practiced on each day. It holds nothing but the totals, stays
/// in the library folder on this Mac and is never sent anywhere.
public struct PracticeLog: Sendable {
  public struct Day: Codable, Equatable, Sendable {
    /// Seconds in practice sessions, and how many of them were spent playing.
    public var elapsed: Int
    public var playing: Int
    public init(elapsed: Int = 0, playing: Int = 0) {
      self.elapsed = elapsed
      self.playing = playing
    }
    public static func += (a: inout Self, b: Self) {
      a.elapsed += b.elapsed
      a.playing += b.playing
    }
    /// A week of seconds is more than any day holds, and safe to add up.
    fileprivate var isValid: Bool { (0...604_800).contains(elapsed) && (0...elapsed).contains(playing) }
  }
  private struct Contents: Codable {
    var format = 1
    var days = [String: Day]()
  }

  public let folder: URL
  public init(folder: URL) { self.folder = folder }
  public static func standard() -> PracticeLog { PracticeLog(folder: Library.standard().folder) }
  var file: URL { folder.appending(path: "Practice.json") }

  public struct Week: Sendable {
    /// Seven days, oldest first.
    public let days: [(date: Date, time: Day)]
    public let hasEarlier: Bool
    /// False when no day at all is saved. One can be ahead of today after a flight west.
    public let hasAny: Bool
    public var total: Day { days.reduce(into: Day()) { $0 += $1.time } }
  }
  /// The seven days ending with `date`, or that many weeks before it.
  public func week(_ back: Int = 0, to date: Date = .now, in zone: TimeZone = .autoupdatingCurrent)
    throws -> Week
  {
    let saved = try read().days
    let calendar = Self.calendar(zone)
    let days = (0..<7).reversed().compactMap { day in
      calendar.date(byAdding: .day, value: -day - 7 * back, to: date)
    }
    let first = days.first.map { Self.key($0, in: zone) } ?? ""
    return Week(
      days: days.map { ($0, saved[Self.key($0, in: zone)] ?? Day()) },
      hasEarlier: saved.keys.contains { $0 < first }, hasAny: !saved.isEmpty)
  }

  /// Adds to the totals of these days, by `key`. It throws, and changes nothing,
  /// when what is there can’t be read or another copy of Shedcraft is writing.
  public func add(_ days: [String: Day]) throws {
    if !FileManager.default.fileExists(atPath: folder.path) {
      try FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    try locked {
      var contents = try read()
      for (key, time) in days {
        var total = contents.days[key] ?? Day()
        total += time
        // Another copy can have cleared the file since a rest that counts as playing.
        total.playing = min(total.playing, total.elapsed)
        guard total.isValid else { throw CocoaError(.fileWriteUnknown) }
        contents.days[key] = total
      }
      let encoder = JSONEncoder()
      encoder.outputFormatting = .sortedKeys
      try encoder.encode(contents).write(to: file, options: .atomic)
    }
  }

  public func clear() throws {
    guard FileManager.default.fileExists(atPath: folder.path) else { return }
    // Unlike FileManager, this never deletes a folder and what is in it.
    try locked {
      guard unlink(file.path) == 0 || errno == ENOENT else { throw CocoaError(.fileWriteUnknown) }
    }
  }

  private func read() throws -> Contents {
    guard FileManager.default.fileExists(atPath: file.path) else { return Contents() }
    try PackageStore.check(file, directory: false)
    let contents = try JSONDecoder().decode(Contents.self, from: Data(contentsOf: file))
    guard contents.format == 1, contents.days.values.allSatisfy(\.isValid) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return contents
  }

  private func locked(_ body: () throws -> Void) throws {
    let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
    defer { close(fd) }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw CocoaError(.fileWriteUnknown) }
    try body()
  }

  private static func calendar(_ zone: TimeZone) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar
  }
  /// The local date, such as 2026-12-23.
  public static func key(_ date: Date, in zone: TimeZone) -> String {
    let day = calendar(zone).dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", day.year!, day.month!, day.day!)
  }
}
