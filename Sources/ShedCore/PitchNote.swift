public struct PitchNote: Codable, Equatable, Sendable {
  public let key: Int
  public let start, end: Int64
  // One signed third of a semitone per contour bin.
  public let bends: [Int8]
  public let strength: Float

  public init(key: Int, start: Int64, end: Int64, bends: [Int8] = [], strength: Float = 1) {
    self.key = key
    self.start = start
    self.end = end
    self.bends = bends
    self.strength = strength
  }

  public func clipped(to range: Range<Int64>) -> PitchNote? {
    let a = max(start, range.lowerBound)
    let b = min(end, range.upperBound)
    guard a < b else { return nil }
    if a == start && b == end { return self }
    let first = Int((a - start) * Int64(bends.count) / (end - start))
    let last = Int(((b - start) * Int64(bends.count) + end - start - 1) / (end - start))
    return PitchNote(
      key: key, start: a, end: b, bends: Array(bends[first..<last]), strength: strength)
  }
}
