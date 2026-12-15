import Foundation

extension Project {
  /// A section owns its start. Moving it also moves the previous section's end.
  /// For a split, both resulting pieces must fit inside the original section.
  public func sectionCut(id: UUID, near frame: SourceFrame, splitting: Bool, snap: Bool)
    -> SourceFrame?
  {
    guard let i = sections.firstIndex(where: { $0.id == id }), splitting || i > 0 else { return nil }
    let start = sections[splitting ? i : i - 1].startFrame
    let end = sections[i].endFrame
    let minimum = minimumLoopFrames
    guard end - start >= minimum * 2 else { return nil }
    let low = start + minimum, high = end - minimum
    let target = min(high, max(low, frame))
    guard snap else { return target }

    let grid = resolvedGrid
    let index = grid.index(at: target)
    let left = index.flatMap { grid.beats[...$0].last(where: \.isDownbeat) }?.sourceFrame
    let right = grid.beats[((index ?? -1) + 1)...].first(where: \.isDownbeat)?.sourceFrame
    return [left, right].compactMap { $0 }.filter { (low...high).contains($0) }
      .min { abs($0 - target) < abs($1 - target) }
  }

  public mutating func moveSectionStart(id: UUID, to frame: SourceFrame) {
    guard let i = sections.firstIndex(where: { $0.id == id }), i > 0,
      sections[i].startFrame != frame,
      validLoop(sections[i - 1].startFrame, frame), validLoop(frame, sections[i].endFrame)
    else { return }
    let old = self
    sections[i - 1].endFrame = frame
    sections[i].startFrame = frame
    sections[i - 1].isUserEdited = true
    sections[i].isUserEdited = true
    finishSectionEdit(from: old)
  }

  public mutating func splitAtPlayhead(_ frame: SourceFrame) {
    if sections.isEmpty {
      let end = primarySource.frameCount
      guard validLoop(0, frame), validLoop(frame, end) else { return }
      let old = self
      sections = [
        SongSection(startFrame: 0, endFrame: frame, label: "Section 1"),
        SongSection(startFrame: frame, endFrame: end, label: "Section 2"),
      ]
      sections[0].isUserEdited = true
      sections[1].isUserEdited = true
      finishSectionEdit(from: old)
    } else if let current = sections.first(where: { $0.startFrame < frame && frame < $0.endFrame }) {
      splitSection(id: current.id, at: frame)
    }
  }

  public mutating func splitSection(id: UUID, at frame: SourceFrame) {
    guard let i = sections.firstIndex(where: { $0.id == id }),
      validLoop(sections[i].startFrame, frame), validLoop(frame, sections[i].endFrame)
    else { return }
    let old = self
    var added = SongSection(startFrame: frame, endFrame: sections[i].endFrame, label: "Section")
    added.isUserEdited = true
    sections[i].endFrame = frame
    sections[i].isUserEdited = true
    sections.insert(added, at: i + 1)
    finishSectionEdit(from: old)
  }

  public mutating func mergeSection(id: UUID, withNext: Bool) {
    guard let i = sections.firstIndex(where: { $0.id == id }) else { return }
    let neighbor = i + (withNext ? 1 : -1)
    guard sections.indices.contains(neighbor) else { return }
    let old = self
    if withNext {
      sections[i].endFrame = sections[neighbor].endFrame
    } else {
      sections[i].startFrame = sections[neighbor].startFrame
    }
    sections[i].isUserEdited = true
    sections.remove(at: neighbor)
    finishSectionEdit(from: old)
  }

  /// The song stays covered. The previous section takes the time, or the next at the start.
  public mutating func deleteSection(id: UUID) {
    guard sections.count > 1, let i = sections.firstIndex(where: { $0.id == id }) else { return }
    mergeSection(id: sections[i == 0 ? 1 : i - 1].id, withNext: i != 0)
  }

  private mutating func finishSectionEdit(from old: Project) {
    manualSectionLayout = true
    followSectionLoops(from: old)
  }

  /// Keep saved names and IDs. A custom range inside a section is an independent loop.
  public mutating func followSectionLoops(from old: Project) {
    guard old.sections != sections else { return }
    followSectionLoop(from: old)
    for i in savedLoops.indices {
      let saved = savedLoops[i]
      guard saved.fixedRange != true else { continue }
      if let section = replacement(for: saved.a, saved.b, from: old) {
        savedLoops[i].a = section.startFrame
        savedLoops[i].b = section.endFrame
      } else if sections.contains(where: { $0.startFrame == saved.a && $0.endFrame == saved.b }) {
        savedLoops[i].fixedRange = true
      }
    }
  }

  private func replacement(for a: SourceFrame, _ b: SourceFrame, from old: Project)
    -> SongSection?
  {
    guard let prior = old.sections.first(where: { $0.startFrame == a && $0.endFrame == b })
    else { return nil }
    if let retained = sections.first(where: { $0.id == prior.id }) { return retained }
    // Analysis can regenerate IDs without moving the two ends of this section.
    if let same = sections.first(where: { $0.startFrame == a && $0.endFrame == b }) { return same }
    // A merge keeps one neighbor's ID. A new analysis can cover the same
    // time with entirely new parts, which must not capture an existing loop.
    return sections.first { candidate in
      candidate.startFrame <= a && b <= candidate.endFrame
        && old.sections.contains { $0.id == candidate.id && ($0.startFrame == b || $0.endFrame == a) }
    }
  }

  /// Undo normally preserves live practice settings. When undoing a merge, either
  /// original section could have been selected, so prefer the exact pre-merge loop.
  public mutating func followSectionLoop(from old: Project, restoring snapshot: Project? = nil) {
    fixedLoopRange = old.fixedLoopRange
    guard old.loop, old.fixedLoopRange != true, old.sections != sections else { return }
    guard var section = replacement(for: old.a, old.b, from: old) else {
      // A first cut has no predecessor. Redo can still restore a loop that
      // was selected by clicking the original result of that cut.
      if let snapshot, snapshot.loop, old.a == snapshot.a, old.b == snapshot.b {
        fixedLoopRange = snapshot.fixedLoopRange
        return
      }
      if sections.contains(where: { $0.startFrame == old.a && $0.endFrame == old.b }) {
        fixedLoopRange = true
      }
      return
    }
    if let snapshot, snapshot.loop, sections.count > old.sections.count,
      old.a <= snapshot.a, snapshot.b <= old.b,
      let original = sections.first(where: {
        $0.startFrame == snapshot.a && $0.endFrame == snapshot.b
      })
    {
      section = original
    }
    guard validLoop(section.startFrame, section.endFrame) else { return }
    a = section.startFrame
    b = section.endFrame
    if old.anchor == old.a { anchor = a }
  }
}
