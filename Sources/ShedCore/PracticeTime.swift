/// How much of a practice session was spent playing, judged only from how loud
/// the input was in each 20 ms.
public struct PracticeTime: Equatable, Sendable {
  /// Rests up to this many seconds count as playing.
  public static let rest = 3.0
  private static let rate = 50.0
  /// −42 dBFS, the level Mic Auto-Restart treats as silence.
  private static let silence: Float = 0.007943282

  private var levels = 0
  private var played = 0
  /// Levels since the last sound, or since the session began.
  private var quiet = 0
  private var started = false
  private var alerted = false
  private var deaf = 0
  /// The quietest level in each of the last sixty seconds. A fan or amp hum
  /// louder than the silence level is the room, not the player.
  private var room = [Float](repeating: .infinity, count: 60)

  public init() {}

  public var elapsed: Double { Double(levels) / Self.rate }
  public var playing: Double { Double(played) / Self.rate }
  public var idle: Double { Double(quiet) / Self.rate }
  public var share: Double { levels == 0 ? 0 : Double(played) / Double(levels) }

  public mutating func hear(_ level: Float) {
    let second = levels / Int(Self.rate) % room.count
    if levels % Int(Self.rate) == 0 { room[second] = .infinity }
    room[second] = min(room[second], level)
    levels += 1
    if deaf > 0 {
      deaf -= 1
      quiet += 1
      return
    }
    guard level >= max(Self.silence, 2 * room.min()!) else {
      quiet += 1
      return
    }
    // A rest is known to be one only when the playing resumes.
    played += 1 + (started && Double(quiet) <= Self.rest * Self.rate ? quiet : 0)
    quiet = 0
    started = true
    alerted = false
  }

  /// True once in each pause, when it reaches `limit` seconds. The caller then
  /// plays a sound, which the next two seconds of input leave out.
  public mutating func pauseReached(_ limit: Double) -> Bool {
    guard !alerted, idle >= limit else { return false }
    alerted = true
    deaf = Int(2 * Self.rate)
    return true
  }
}
