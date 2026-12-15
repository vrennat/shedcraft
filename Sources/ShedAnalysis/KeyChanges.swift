import ShedCore

extension KeyEstimator {
  private struct Window {
    let scores: [Double]
    let best: Int

    init?(_ beats: ArraySlice<BeatFeatures>, _ chords: ArraySlice<ChordEvent>) {
      let values = KeyEstimator.scores(beats, chords: chords)
      guard let winner = values.indices.max(by: { values[$0] < values[$1] }) else { return nil }
      scores = values
      best = winner
    }

    func lead(over other: Window) -> Double { scores[best] - scores[other.best] }

    func fits(_ chord: ChordEvent) -> Bool {
      guard let root = chord.rootPitchClass else { return false }
      return KeyEstimator.fits(
        root: root, quality: chord.quality, tonic: best % 12, isMinor: best >= 12,
        allowBorrowing: false)
    }

    // A held borrowed chord counts once, however many beats it lasts.
    func supported(by chords: ArraySlice<ChordEvent>, against other: Window) -> Bool {
      var roots = Set<Int>()
      var matches = 0
      var distinctive = 0
      var last: Int?
      for chord in chords {
        guard let root = chord.rootPitchClass, fits(chord) else { continue }
        matches += 1
        roots.insert(root)
        if root != last && !other.fits(chord) { distinctive += 1 }
        last = root
      }
      return roots.count >= 3 && roots.contains(best % 12)
        && matches * 5 >= chords.count * 4 && distinctive >= 2
    }
  }

  /// Hold the current key until the preference reverses by a margin across
  /// several bars. Re-estimate each resulting span so a local cadence cannot
  /// dictate the key for the rest of the song.
  static func estimate(_ beats: [BeatFeatures], chords: [ChordEvent]) -> [KeySegment] {
    guard beats.count == chords.count, !beats.isEmpty else { return [] }
    var bars = beats.indices.filter { beats[$0].downbeat }
    if bars.first != 0 { bars.insert(0, at: 0) }
    if bars.count == 1 {
      bars = Array(stride(from: 0, to: beats.count, by: 4))
    }
    bars.append(beats.count)
    var cuts = [(bar: Int, strength: Double)]()
    for i in bars.indices where i >= 4 && i + 4 < bars.count {
      // Closely related keys may need a second phrase to establish the change.
      var strength = 0.0
      for width in [4, 8] where i >= width && i + width < bars.count {
        let left = bars[i - width]..<bars[i]
        let right = bars[i]..<bars[i + width]
        guard let previous = Window(beats[left], chords[left]),
          let next = Window(beats[right], chords[right]),
          previous.lead(over: next) > 1.4, next.lead(over: previous) > 1.4,
          previous.supported(by: chords[left], against: next),
          next.supported(by: chords[right], against: previous)
        else { continue }
        strength = max(strength, previous.lead(over: next) + next.lead(over: previous))
      }
      guard strength > 0 else { continue }
      // Overlapping windows can vote for the same move one bar apart.
      if let last = cuts.last, i - last.bar < 4 {
        if strength > last.strength { cuts[cuts.count - 1] = (i, strength) }
      } else {
        cuts.append((i, strength))
      }
    }
    var result = [KeySegment]()
    var start = 0
    for end in cuts.map({ bars[$0.bar] }) + [beats.count] {
      let range = start..<end
      guard let key = Window(beats[range], chords[range])?.best else { continue }
      let finish = beats[end - 1].end
      if let last = result.last, last.tonicPitchClass == key % 12 && last.isMinor == (key >= 12) {
        result[result.count - 1].endFrame = finish
      } else {
        result.append(
          KeySegment(
            startFrame: beats[start].start, endFrame: finish,
            tonicPitchClass: key % 12, isMinor: key >= 12))
      }
      start = end
    }
    return result
  }
}
