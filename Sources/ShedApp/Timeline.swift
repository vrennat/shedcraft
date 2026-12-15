import Foundation
import ShedCore

/// All horizontal drawing and hit testing use source frames, including the right boundary.
struct TimeWindow: Equatable {
  let start, span: SourceFrame
  var end: SourceFrame { start + span }

  func x(_ frame: SourceFrame, _ width: CGFloat) -> CGFloat {
    CGFloat(frame - start) / CGFloat(span) * width
  }

  func metalX(_ frame: SourceFrame) -> Float {
    Float(x(frame, 2) - 1)
  }

  func position(_ x: CGFloat, _ width: CGFloat) -> SourceFrame {
    start + Int64((min(1, max(0, x / max(1, width))) * CGFloat(span)).rounded())
  }

  func beats(in grid: BeatGrid) -> ArraySlice<BeatAnchor> {
    let first = grid.index(at: start) ?? 0
    let last = (grid.index(at: end - 1) ?? -1) + 1
    return grid.beats[first..<last].drop { $0.sourceFrame < start }
  }
}

struct Timeline {
  let song: TimeWindow
  let minimum: Int64
  private(set) var visible: TimeWindow
  private(set) var previous: TimeWindow?
  private(set) var follows = true
  private(set) var paused = false

  init(length: Int64, rate: Double, anchor: Int64) {
    song = TimeWindow(start: 0, span: length)
    minimum = min(length, max(1, Int64(rate * 0.05)))
    let span = max(minimum, min(length / 4, Int64(rate * 16)))
    visible = TimeWindow(start: min(length - span, max(0, anchor - span / 4)), span: span)
  }

  private mutating func place(_ start: Int64, span: Int64) {
    visible = TimeWindow(start: max(0, min(song.end - span, start)), span: span)
  }

  /// A ruler drag maps the original pointer time to its new location, even on diagonals.
  mutating func zoom(
    by factor: Double, at fraction: Double, from origin: TimeWindow? = nil,
    translation: Double = 0
  ) {
    let base = origin ?? visible
    let anchor = min(1, max(0, fraction))
    let width = Double(base.span) / max(0.000001, factor)
    let span = Int64(min(Double(song.span), max(Double(minimum), width)).rounded())
    let shift = anchor * Double(base.span - span) - translation * Double(span)
    place(base.start + Int64(shift.rounded()), span: span)
    if translation != 0 { paused = follows }
  }

  mutating func pan(by frames: Int64, from origin: TimeWindow? = nil) {
    let base = origin ?? visible
    place(base.start + min(song.span, max(-song.span, frames)), span: base.span)
    paused = follows
  }

  enum Edge { case left, right }
  mutating func resize(_ edge: Edge, to frame: Int64) {
    switch edge {
    case .left:
      let start = max(0, min(visible.end - minimum, frame))
      place(start, span: visible.end - start)
    case .right:
      let end = min(song.end, max(visible.start + minimum, frame))
      place(visible.start, span: end - visible.start)
    }
    paused = follows
  }

  mutating func fit(_ range: Range<Int64>) {
    let start = max(0, range.lowerBound)
    let end = min(song.end, range.upperBound)
    guard end > start else { return }
    let old = visible
    let span = max(minimum, end - start)
    place(start - (span - (end - start)) / 2, span: span)
    if old != visible { previous = old }
    paused = follows
  }

  mutating func restore() {
    guard let previous else { return }
    visible = previous
    self.previous = nil
    paused = follows
  }

  mutating func pauseIfHidden(_ frame: Int64) {
    if frame < visible.start || frame >= visible.end { paused = follows }
  }

  mutating func toggleFollow(_ frame: Int64) {
    if !paused { follows.toggle() }
    resume(frame)
  }

  mutating func resume(_ frame: Int64) {
    paused = false
    follow(frame)
  }

  mutating func follow(_ frame: Int64) {
    guard follows, !paused else { return }
    reveal(frame)
  }

  mutating func reveal(_ frame: Int64) {
    if frame < visible.start || frame >= visible.end {
      place(frame - visible.span / 4, span: visible.span)
    }
  }
}
