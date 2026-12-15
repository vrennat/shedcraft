import Foundation

public struct SectionProgression: Equatable, Sendable {
  public let labels: [String]
  public let repeats: Int
  public let firstSection: String?

  /// Only fold complete cycles. A different last chord is often the turnaround.
  fileprivate static func cycle(_ labels: [String]) -> [String] {
    guard labels.count >= 4 else { return labels }
    for length in 2...(labels.count / 2) where labels.count.isMultiple(of: length) {
      if labels.dropFirst(length).elementsEqual(labels.dropLast(length)) {
        return Array(labels.prefix(length))
      }
    }
    return labels
  }
}

extension Project {
  public func romanProgression(in section: SongSection) -> [String] {
    progression(in: section, mode: .roman, events: chords[...])
  }

  /// Match what the musician sees. A transposed repeat can match in Roman
  /// or Nashville even when its Concert symbols differ.
  public func sectionProgressions() -> [UUID: SectionProgression] {
    var result = [UUID: SectionProgression]()
    var first = [[String]: String]()
    var remaining = chords[...]
    for section in sections {
      while let chord = remaining.first, chord.endFrame <= section.startFrame {
        remaining.removeFirst()
      }
      let labels = progression(in: section, mode: chordDisplayMode, events: remaining)
      guard labels.count >= 2, !labels.contains("—"),
        labels.filter({ $0 != "N.C." }).count >= 2 else { continue }
      let cycle = SectionProgression.cycle(labels)
      result[section.id] = SectionProgression(
        labels: cycle, repeats: labels.count / cycle.count, firstSection: first[cycle])
      if first[cycle] == nil { first[cycle] = section.label }
    }
    return result
  }

  private func progression(
    in section: SongSection, mode: ChordDisplayMode, events: ArraySlice<ChordEvent>
  ) -> [String] {
    var labels = [String]()
    var changes = keys[...]
    for chord in events {
      if chord.startFrame >= section.endFrame { break }
      guard chord.endFrame > section.startFrame else { continue }
      let start = max(chord.startFrame, section.startFrame)
      let end = min(chord.endFrame, section.endFrame)
      func append(at frame: SourceFrame) {
        let label = chordLabel(chord, mode: mode, at: frame)
        if labels.last != label { labels.append(label) }
      }
      append(at: start)
      guard mode != .concert else { continue }
      while let key = changes.first, key.startFrame < end {
        if key.startFrame > start { append(at: key.startFrame) }
        if key.endFrame >= end { break }
        if key.endFrame > start { append(at: key.endFrame) }
        changes.removeFirst()
      }
    }
    return labels
  }
}
