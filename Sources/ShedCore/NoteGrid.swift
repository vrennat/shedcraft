/// Sixteenths in source time. Interpolate between actual anchors, including
/// tempo changes. Extend the adjacent pulse into pickups and clipped tails.
public struct NoteGrid: Sendable {
  public let frames: [Int64]
  public var last: Int { frames.count - 1 }

  public init(_ grid: BeatGrid, length: Int64, fallbackPulse: Int64) {
    let beats = grid.beats.map(\.sourceFrame)
    let divisions = Int64(16 / grid.meter.denominator)
    var points = [Int64]()
    func append(_ frame: Int64) {
      if frame >= 0 && frame < length && points.last != frame { points.append(frame) }
    }
    append(0)
    let first = beats.first ?? 0
    // A dragged lock may leave two anchors a frame apart. Don't extrapolate
    // a collapsed beat over an entire unmeasured intro or outro.
    func extrapolate(_ width: Int64) -> Int64 {
      width < max(divisions, fallbackPulse / 16) ? max(divisions, fallbackPulse) : width
    }
    let initial = extrapolate(beats.count > 1 ? beats[1] - first : fallbackPulse)
    var start = first - (first / initial + 1) * initial
    func pulse(_ a: Int64, _ width: Int64) {
      for i in 0..<divisions { append(a + (i * width + divisions / 2) / divisions) }
    }
    while start < first {
      pulse(start, initial)
      start += initial
    }
    var width = initial
    for (a, b) in zip(beats, beats.dropFirst()) {
      width = b - a
      pulse(a, width)
    }
    width = extrapolate(width)
    start = beats.last ?? 0
    while start < length {
      pulse(start, width)
      start += width
    }
    points.append(length)
    frames = points
  }

  public init(_ project: Project) {
    let source = project.primarySource
    self.init(
      project.resolvedGrid, length: source.frameCount,
      fallbackPulse: Int64((source.sampleRate * 60 / project.bpm).rounded()))
  }

  public func nearest(_ frame: Int64) -> Int {
    var a = 0
    var b = last
    while b - a > 1 {
      let i = (a + b) / 2
      if frames[i] <= frame { a = i } else { b = i }
    }
    return frame - frames[a] <= frames[b] - frame ? a : b
  }

  public func slots(_ note: PitchNote) -> Range<Int> {
    let start = min(last - 1, nearest(note.start))
    return start..<max(start + 1, nearest(note.end))
  }
}
