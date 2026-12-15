import AppKit
import ShedCore

extension Project {
  /// What a practice session sets as it goes: where it is, what loops, how fast.
  /// Moving these is not an edit of the song, so undo neither records nor reverts it.
  func keepingPractice(of other: Project) -> Project {
    var kept = self
    kept.anchor = other.anchor
    kept.a = other.a
    kept.b = other.b
    kept.loop = other.loop
    kept.speedRatio = other.speedRatio
    kept.cents = other.cents
    kept.semitones = other.semitones
    kept.snap = other.snap
    kept.metronome = other.metronome
    kept.countIn = other.countIn
    kept.trainer = other.trainer
    kept.step = other.step
    kept.passes = other.passes
    kept.target = other.target
    kept.practice = other.practice
    kept.engine = other.engine
    kept.chordDisplayMode = other.chordDisplayMode
    return kept
  }

  /// Whether `next` differs from this song in anything undo should bring back.
  func changesSong(to next: Project) -> Bool {
    self != next.keepingPractice(of: self)
  }

  /// A short name for what changed, for the Edit menu.
  func changeName(to next: Project) -> String {
    if stems != next.stems { return mixName(to: next) }
    if bands != next.bands || equalizerBypassed != next.equalizerBypassed { return "Equalizer" }
    if noteParts != next.noteParts { return "Notes" }
    if chords != next.chords { return "Chord" }
    if sections != next.sections { return "Section" }
    if keys != next.keys { return "Key" }
    if markers != next.markers { return "Marker" }
    if savedLoops != next.savedLoops { return "Saved Loop" }
    if bpm != next.bpm || grid != next.grid || beatGrid != next.beatGrid { return "Tempo" }
    if originalMix != next.originalMix || mode != next.mode { return "Mix" }
    return "Edit"
  }

  private func mixName(to next: Project) -> String {
    guard stems.count == next.stems.count else { return "Stems" }
    for (before, after) in zip(stems, next.stems) where before != after {
      if before.isMuted != after.isMuted { return after.isMuted ? "Mute" : "Unmute" }
      if before.isSoloed != after.isSoloed { return after.isSoloed ? "Solo" : "Unsolo" }
      if before.gainDB != after.gainDB { return "Level" }
      if before.equalizer != after.equalizer { return "Equalizer" }
    }
    return "Mix"
  }
}

/// The names behind the undo and redo stacks, which `UndoManager` keeps to itself.
/// A group that holds several changes counts once, under its first name.
@MainActor final class UndoLog {
  private(set) var past = [String]()
  private(set) var future = [String]()
  private(set) var pending = [String]()

  init(_ manager: UndoManager) {
    let center = NotificationCenter.default
    func watch(_ name: Notification.Name, _ body: @escaping @MainActor (UndoLog) -> Void) {
      // Both live and die with one session, so the observers need no removal.
      _ = center.addObserver(forName: name, object: manager, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { if let self { body(self) } }
      }
    }
    watch(.NSUndoManagerDidCloseUndoGroup) { log in
      guard !manager.isUndoing, !manager.isRedoing, let first = log.pending.first else { return }
      log.past.append(first)
      log.pending = []
      log.future = []
    }
    watch(.NSUndoManagerDidUndoChange) { log in
      if let name = log.past.popLast() { log.future.append(name) }
    }
    watch(.NSUndoManagerDidRedoChange) { log in
      if let name = log.future.popLast() { log.past.append(name) }
    }
  }

  func note(_ name: String) { pending.append(name) }
  func reset() {
    past = []
    future = []
    pending = []
  }
}
