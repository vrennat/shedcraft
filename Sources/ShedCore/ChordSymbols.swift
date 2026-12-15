import Foundation

public struct ChordSymbol: Equatable, Sendable {
  public let root: Int?, quality: String, bass: Int?
  private static let names = ["C", "Db", "D", "Eb", "E", "F", "Gb", "G", "Ab", "A", "Bb", "B"]

  public init?(_ input: String) {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: "♭", with: "b").replacingOccurrences(of: "♯", with: "#")
    if ["N", "N.C.", "NC"].contains(text.uppercased()) {
      root = nil
      bass = nil
      quality = ""
      return
    }
    func note(_ value: inout Substring) -> Int? {
      guard let first = value.first, let pc = Self.names.firstIndex(of: first.uppercased())
      else { return nil }
      value.removeFirst()
      if value.first == "b" {
        value.removeFirst()
        return (pc + 11) % 12
      }
      if value.first == "#" {
        value.removeFirst()
        return (pc + 1) % 12
      }
      return pc
    }
    var parts = text.split(separator: "/", omittingEmptySubsequences: false)
    guard (1...2).contains(parts.count), let pitch = note(&parts[0]) else { return nil }
    root = pitch
    quality = parts[0].isEmpty ? "maj" : String(parts[0])
    guard ChordQuality.named[quality] != nil else { return nil }
    if parts.count == 2 {
      guard let low = note(&parts[1]), parts[1].isEmpty else { return nil }
      bass = low
    } else {
      bass = nil
    }
  }

  public static func name(_ pitch: Int) -> String {
    names[(pitch % 12 + 12) % 12]
  }
}

extension ChordEvent {
  // The editor accepts a Concert symbol at the current playback shift.
  public mutating func edit(_ symbol: ChordSymbol, semitones: Int = 0) {
    func original(_ pc: Int) -> Int { (pc - semitones % 12 + 12) % 12 }
    rootPitchClass = symbol.root.map(original)
    quality = symbol.quality
    bassPitchClass = symbol.bass.map(original)
    isUserEdited = true
  }

  public func label(_ mode: ChordDisplayMode, key: KeySegment?, semitones: Int) -> String {
    guard let rootPitchClass else { return "N.C." }
    let suffix = quality == "maj" ? "" : quality
    if mode == .concert {
      let bass = bassPitchClass.map { "/" + ChordSymbol.name($0 + semitones) } ?? ""
      return ChordSymbol.name(rootPitchClass + semitones) + suffix + bass
    }
    guard let key else { return "—" }
    let scale = key.isMinor ? [0, 2, 3, 5, 7, 8, 10] : [0, 2, 4, 5, 7, 9, 11]
    func degree(_ pc: Int, roman: Bool) -> String {
      let semitone = (pc - key.tonicPitchClass + 12) % 12
      let i = scale.firstIndex { $0 >= semitone } ?? 6
      let accidental = scale[i] == semitone ? "" : (semitone > scale[i] ? "#" : "b")
      return accidental + (roman ? ["I", "II", "III", "IV", "V", "VI", "VII"][i] : String(i + 1))
    }
    let bass = bassPitchClass.map { "/" + degree($0, roman: false) } ?? ""
    if mode == .nashville { return degree(rootPitchClass, roman: false) + suffix + bass }
    let numeral = degree(rootPitchClass, roman: true)
    switch quality {
    case "m", "m7", "m6", "m9": return numeral.lowercased() + String(suffix.dropFirst()) + bass
    case "dim", "dim7": return numeral.lowercased() + "°" + String(suffix.dropFirst(3)) + bass
    case "m7b5": return numeral.lowercased() + "ø7" + bass
    default: return numeral + suffix + bass
    }
  }
}

extension KeySegment {
  public func name(semitones: Int) -> String {
    ChordSymbol.name(tonicPitchClass + semitones) + (isMinor ? " minor" : " major")
  }
}

extension Project {
  public func key(at frame: SourceFrame) -> KeySegment? {
    var lo = 0
    var hi = keys.count
    while lo < hi {
      let mid = (lo + hi) / 2
      if keys[mid].endFrame <= frame { lo = mid + 1 } else { hi = mid }
    }
    return lo < keys.count && keys[lo].startFrame <= frame ? keys[lo] : nil
  }

  /// Replace only the selected interval. Keep the ID of an exact edit and
  /// give a split's right half a fresh identity when both halves survive.
  public mutating func setKey(tonic: Int, minor: Bool, in range: Range<SourceFrame>? = nil) {
    let span = range ?? 0..<primarySource.frameCount
    guard (0...11).contains(tonic), !span.isEmpty, span.lowerBound >= 0,
      span.upperBound <= primarySource.frameCount else { return }
    var edit = KeySegment(
      startFrame: span.lowerBound, endFrame: span.upperBound, tonicPitchClass: tonic, isMinor: minor)
    edit.isUserEdited = true
    var result = [KeySegment]()
    for key in keys {
      if key.startFrame == edit.startFrame && key.endFrame == edit.endFrame { edit.id = key.id }
      if key.startFrame < edit.startFrame {
        var left = key
        left.endFrame = min(left.endFrame, edit.startFrame)
        result.append(left)
      }
      if key.endFrame > edit.endFrame {
        var right = key
        right.startFrame = max(right.startFrame, edit.endFrame)
        if key.startFrame < edit.startFrame { right.id = UUID() }
        result.append(right)
      }
    }
    result.append(edit)
    keys = result.sorted { $0.startFrame < $1.startFrame }
  }

  public mutating func renameSection(id: UUID, to name: String) {
    let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !label.isEmpty, let i = sections.firstIndex(where: { $0.id == id }) else { return }
    sections[i].label = label
    sections[i].isUserEdited = true
  }

  public func chordLabel(
    _ chord: ChordEvent, mode: ChordDisplayMode? = nil, at frame: SourceFrame? = nil
  ) -> String {
    let display = mode ?? chordDisplayMode
    let local = display == .concert ? nil : key(at: frame ?? chord.startFrame)
    return chord.label(display, key: local, semitones: semitones)
  }

  public func romanProgression(in section: SongSection) -> [String] {
    var labels = [String]()
    for chord in chords
    where chord.endFrame > section.startFrame && chord.startFrame < section.endFrame {
      let start = max(chord.startFrame, section.startFrame)
      let end = min(chord.endFrame, section.endFrame)
      func append(at frame: SourceFrame) {
        let label = chordLabel(chord, mode: .roman, at: frame)
        if labels.last != label { labels.append(label) }
      }
      append(at: start)
      for key in keys where start < key.startFrame && key.startFrame < end {
        append(at: key.startFrame)
      }
    }
    return labels
  }
}
