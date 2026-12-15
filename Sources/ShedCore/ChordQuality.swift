/// Intervals retain the octave for MIDI. The recognizer folds them into pitch classes.
public struct ChordQuality: Sendable {
  public let name: String
  public let notes: [Int]
  let kind: String
  let addedDegree: Int?

  private init(_ name: String, _ notes: [Int], _ kind: String, add: Int? = nil) {
    self.name = name
    self.notes = notes
    self.kind = kind
    addedDegree = add
  }

  public static let all = [
    Self("maj", [0, 4, 7], "major"),
    Self("m", [0, 3, 7], "minor"),
    Self("7", [0, 4, 7, 10], "dominant"),
    Self("m7", [0, 3, 7, 10], "minor-seventh"),
    Self("maj7", [0, 4, 7, 11], "major-seventh"),
    Self("dim", [0, 3, 6], "diminished"),
    Self("m7b5", [0, 3, 6, 10], "half-diminished"),
    Self("sus4", [0, 5, 7], "suspended-fourth"),
    Self("sus2", [0, 2, 7], "suspended-second"),
    Self("aug", [0, 4, 8], "augmented"),
    Self("dim7", [0, 3, 6, 9], "diminished-seventh"),
    Self("6", [0, 4, 7, 9], "major-sixth"),
    Self("m6", [0, 3, 7, 9], "minor-sixth"),
    Self("add9", [0, 4, 7, 14], "major", add: 9),
    Self("9", [0, 4, 7, 10, 14], "dominant-ninth"),
    Self("maj9", [0, 4, 7, 11, 14], "major-ninth"),
    Self("m9", [0, 3, 7, 10, 14], "minor-ninth"),
    Self("7sus4", [0, 5, 7, 10], "suspended-fourth", add: 7),
  ]
  public static let named = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })

  /// Major/minor reduction for the key profiles and accuracy scorers.
  public static func minorThird(_ name: String) -> Bool? {
    switch name {
    case "maj", "7", "maj7", "6", "add9", "9", "maj9": false
    case "m", "m7", "m6", "m9": true
    default: nil
    }
  }
}
