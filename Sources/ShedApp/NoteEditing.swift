import ShedCore

/// Identify the exact note under the pointer, including the part in layered rolls.
/// Reject stale selections after undo, a source replacement or a new transcription.
struct NoteSelection: Equatable {
  let input: RollInput
  let index: Int
  let note: PitchNote
}

struct NoteDrag {
  let selection: NoteSelection
  let grid: NoteGrid
  let resize: Bool

  func preview(delta: Int64, semitones: Int) -> PitchNote {
    let note = selection.note
    let slots = grid.slots(note)
    let start: Int
    let end: Int
    if resize {
      start = slots.lowerBound
      end = max(start + 1, grid.nearest(note.end + delta))
    } else {
      start = min(grid.last - slots.count, grid.nearest(note.start + delta))
      end = start + slots.count
    }
    let key = resize ? note.key : min(108, max(21, note.key + semitones))
    return PitchNote(
      key: key, start: resize ? note.start : grid.frames[start],
      end: grid.frames[end], bends: note.bends, strength: note.strength)
  }
}

extension Session {
  func notes(for input: RollInput) -> [PitchNote]? {
    p.noteParts[input.kind] ?? rollCache.entries[input]?.notes
  }

  func addNote(key: Int, at frame: Int64, to input: RollInput) {
    guard rollLayers.contains(input), (21...108).contains(key),
      let notes = notes(for: input) ?? (rollCache.missingModel ? [] : nil)
    else { return }
    let grid = NoteGrid(p)
    let start = min(grid.last - 1, grid.nearest(frame))
    let note = PitchNote(
      key: key, start: grid.frames[start], end: grid.frames[min(start + 2, grid.last)])
    commit(notes + [note], to: input, selecting: note)
  }

  func replaceNote(_ selected: NoteSelection, with replacement: PitchNote?) {
    guard rollLayers.contains(selected.input), var notes = notes(for: selected.input),
      notes.indices.contains(selected.index), notes[selected.index] == selected.note,
      replacement != selected.note
    else { return }
    notes.remove(at: selected.index)
    if let replacement { notes.append(replacement) }
    commit(notes, to: selected.input, selecting: replacement)
  }

  private func commit(_ notes: [PitchNote], to input: RollInput, selecting note: PitchNote?) {
    let next = notes.sorted { $0.start < $1.start }
    edit { $0.noteParts[input.kind] = next }
    guard p.noteParts[input.kind] == next else { return }
    noteSelection = note.flatMap { value in
      next.lastIndex(of: value).map { NoteSelection(input: input, index: $0, note: value) }
    }
  }

  func requestNotes() {
    rollCache.want(rollLayers.filter { p.noteParts[$0.kind] == nil })
  }

  /// Keep the current part until inference succeeds. An intervening edit wins.
  func retranscribe(failedOnly: Bool = false) {
    for input in rollLayers {
      if failedOnly && rollCache.entries[input]?.noteError == nil { continue }
      if failedOnly && notes(for: input) == nil {
        rollCache.retry(input)
        continue
      }
      let before = p.noteParts[input.kind]
      rollCache.redetect(input) { [weak self] notes in
        guard let self, self.p.noteParts[input.kind] == before else { return }
        self.edit(arriving: true) { $0.noteParts[input.kind] = notes }
      }
    }
  }
}
