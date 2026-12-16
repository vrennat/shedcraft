import AppKit
import ShedCore

extension Project {
  /// What a practice session sets as it goes: where it is, what loops, how fast.
  /// Moving these is not an edit of the song, so undo neither records nor reverts it.
  func keepingPractice(of other: Project) -> Project {
    var kept = self
    kept.id = other.id  // Save a Copy starts a new project, including for older undo steps.
    kept.anchor = other.anchor
    kept.a = other.a
    kept.b = other.b
    kept.loop = other.loop
    kept.followSectionLoop(from: other, restoring: self)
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
    kept.clearMissingTarget()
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
@MainActor final class UndoLog: NSObject {
  private(set) var past = [String]()
  private(set) var future = [String]()
  private(set) var pending = [String]()

  init(_ manager: UndoManager) {
    super.init()
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(closed(_:)),
      name: .NSUndoManagerDidCloseUndoGroup, object: manager)
    center.addObserver(self, selector: #selector(undone),
      name: .NSUndoManagerDidUndoChange, object: manager)
    center.addObserver(self, selector: #selector(redone),
      name: .NSUndoManagerDidRedoChange, object: manager)
  }

  deinit { NotificationCenter.default.removeObserver(self) }

  @objc private func closed(_ notification: Notification) {
    guard let manager = notification.object as? UndoManager,
      !manager.isUndoing, !manager.isRedoing, let first = pending.first else { return }
    past.append(first)
    pending = []
    future = []
  }
  @objc private func undone(_ notification: Notification) {
    if let name = past.popLast() { future.append(name) }
  }
  @objc private func redone(_ notification: Notification) {
    if let name = future.popLast() { past.append(name) }
  }

  func note(_ name: String) { pending.append(name) }
  func reset() {
    past = []
    future = []
    pending = []
  }
}
