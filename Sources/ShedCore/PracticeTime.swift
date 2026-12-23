/// How loud 20 ms of the input were: the song coming back through speakers, and
/// everything else.
public struct InputLevel: Equatable, Sendable {
  public var rest: Float
  public var song: Float
  public init(rest: Float, song: Float = 0) {
    self.rest = rest
    self.song = song
  }
}

/// How much of a practice session was spent playing, judged only from how loud
/// the input was in each 20 ms.
public struct PracticeTime: Equatable, Sendable {
  /// Rests up to this many seconds count as playing.
  public static let rest = 3.0
  /// Levels in a second.
  public static let rate = 50.0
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
  /// The power of the song and of everything else over about 0.2 seconds.
  private var song: Float = 0
  private var rest: Float = 0

  public init() {}

  public var elapsed: Double { Double(levels) / Self.rate }
  public var playing: Double { Double(played) / Self.rate }
  public var idle: Double { Double(quiet) / Self.rate }
  public var share: Double { levels == 0 ? 0 : Double(played) / Double(levels) }

  /// Returns how many levels are now known to be playing: none, this one, or this
  /// one and the rest before it.
  @discardableResult public mutating func hear(_ input: InputLevel) -> Int {
    let level = input.rest
    let second = levels / Int(Self.rate) % room.count
    if levels % Int(Self.rate) == 0 { room[second] = .infinity }
    room[second] = min(room[second], level)
    levels += 1
    song = 0.9 * song + input.song * input.song
    rest = 0.9 * rest + level * level
    if deaf > 0 {
      deaf -= 1
      quiet += 1
      return 0
    }
    // A little of the song always stays in the rest, so the player has to be
    // louder than a quarter of its level.
    guard level >= max(Self.silence, 2 * room.min()!), rest >= song / 16 else {
      quiet += 1
      return 0
    }
    // A rest is known to be one only when the playing resumes.
    let now = 1 + (started && Double(quiet) <= Self.rest * Self.rate ? quiet : 0)
    played += now
    quiet = 0
    started = true
    alerted = false
    return now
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
