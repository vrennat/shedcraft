import ShedCore
import SwiftUI

/// A shared AppKit event surface keeps each drag in its original coordinate system.
/// Only navigation is held during selection. Transport polling and drawing stay live.
struct TimelineInput: NSViewRepresentable {
  enum Lane { case overview, ruler, waveform, roll }
  let s: Session
  let lane: Lane
  var keys: KeyRange? = nil

  func makeNSView(context: Context) -> TimelineInputView {
    TimelineInputView(s, lane)
  }
  func updateNSView(_ view: TimelineInputView, context: Context) { view.keys = keys }
  static func dismantleNSView(_ view: TimelineInputView, coordinator: ()) { view.finish() }
}

final class TimelineInputView: NSView {
  private enum Drag {
    case note(NoteDrag)
    case added
    case ruler
    case bar(BeatAnchor)
    case scrub
    case select(Int64)
    case move
    case resize(Timeline.Edge)
  }
  private weak var s: Session?
  let lane: TimelineInput.Lane
  var keys: KeyRange?
  private var drag: Drag?
  private var insertionPart: RollInput?
  private var origin = CGPoint.zero
  private var initial = TimeWindow(start: 0, span: 1)
  private var moved = false
  private var width: CGFloat { max(1, bounds.width) }

  init(_ s: Session, _ lane: TimelineInput.Lane) {
    self.s = s
    self.lane = lane
    super.init(frame: .zero)
    setAccessibilityElement(lane == .roll)
    if lane == .roll {
      setAccessibilityRole(.image)
      setAccessibilityLabel("Piano roll")
      setAccessibilityCustomActions([
        NSAccessibilityCustomAction(name: "Previous bar") { [weak s] in
          s?.perform(.back)
          return s != nil
        },
        NSAccessibilityCustomAction(name: "Next bar") { [weak s] in
          s?.perform(.forward)
          return s != nil
        },
      ])
    }
  }

  override func accessibilityValue() -> Any? {
    guard lane == .roll, let s else { return nil }
    let frame = s.frame
    let notes = s.currentNotes
    let keys = notes.filter { $0.start <= frame && frame < $0.end }.map { pitchName($0.key) }
    return "\(notes.count) notes. " + keys.joined(separator: ", ")
  }
  required init?(coder: NSCoder) { nil }

  private func point(_ event: NSEvent) -> CGPoint {
    convert(event.locationInWindow, from: nil)
  }

  override func mouseDown(with event: NSEvent) {
    guard let s else { return }
    window?.makeFirstResponder(nil)
    initial = s.timeline.visible
    s.trackingTime = true
    origin = point(event)
    moved = false
    let shift = event.modifierFlags.contains(.shift)
    if lane == .ruler {
      drag = .ruler
      if shift {
        let bars = initial.beats(in: s.timing).filter { $0.isDownbeat && $0.barNumber > 0 }
        func distance(_ bar: BeatAnchor) -> CGFloat {
          abs(initial.x(bar.sourceFrame, width) - origin.x)
        }
        if let bar = bars.min(by: { distance($0) < distance($1) }), distance(bar) <= 12 {
          drag = .bar(bar)
        }
      }
      return
    }
    if shift {
      drag = .scrub
      return
    }
    if lane == .roll, let keys {
      // The first click deselects the note. Keep its layer for the second.
      if event.clickCount == 1 { insertionPart = s.noteSelection?.input }
      let row = bounds.height / CGFloat(keys.count)
      let key = keys.low + Int(origin.y / max(0.01, row))
      let frame = initial.position(origin.x, width)
      for input in s.rollLayers.reversed() {
        guard let notes = s.notes(for: input),
          let index = notes.lastIndex(where: {
            $0.key == key && $0.start <= frame && frame < $0.end
          })
        else { continue }
        let note = notes[index]
        let selected = NoteSelection(input: input, index: index, note: note)
        s.noteSelection = selected
        let right = initial.x(note.end, width)
        let handle = min(7, (right - initial.x(note.start, width)) / 3)
        drag = .note(
          NoteDrag(selection: selected, grid: NoteGrid(s.p), resize: right - origin.x <= handle))
        return
      }
      let target = s.noteSelection?.input ?? insertionPart ?? s.rollLayers.last!
      s.noteSelection = nil
      if event.clickCount == 2 || event.modifierFlags.contains(.option) {
        drag = .added
        s.addNote(key: key, at: frame, to: target)
        return
      }
    }
    let page = lane == .overview ? s.timeline.song : initial
    if lane == .overview {
      let left = page.x(initial.start, width)
      let right = page.x(initial.end, width)
      let inset = min(6, (right - left) / 4)
      if origin.x >= left - 6 && origin.x <= left + inset {
        drag = .resize(.left)
        return
      }
      if origin.x >= right - inset && origin.x <= right + 6 {
        drag = .resize(.right)
        return
      }
      if origin.x > left && origin.x < right {
        drag = .move
        return
      }
    }
    let a = abs(page.x(s.p.a, width) - origin.x)
    let b = abs(page.x(s.p.b, width) - origin.x)
    if s.p.loop && min(a, b) < 6 {
      drag = .select(a <= b ? s.p.b : s.p.a)
    } else {
      drag = .select(page.position(origin.x, width))
    }
  }

  override func mouseDragged(with event: NSEvent) {
    guard let s, let drag else { return }
    let p = point(event)
    let dx = p.x - origin.x
    let dy = p.y - origin.y
    guard moved || max(abs(dx), abs(dy)) >= 2 else { return }
    moved = true
    let page = lane == .overview ? s.timeline.song : initial
    let frame = page.position(p.x, width)
    let delta = Int64((dx / width * CGFloat(page.span)).rounded())
    switch drag {
    case .added: break
    case .note(let change):
      let steps = dy * CGFloat(keys?.count ?? 1) / max(1, bounds.height)
      s.notePreview = change.preview(delta: delta, semitones: Int(steps.rounded()))
    case .ruler:
      s.timeline.zoom(
        by: exp2(-dy / 100), at: origin.x / width, from: initial,
        translation: dx / width)
      s.timeline.pauseIfHidden(s.frame)
    case .bar(let bar): s.barPreview = (bar, min(s.length - 1, frame))
    case .move: s.timeline.pan(by: delta, from: initial)
    case .resize(let edge):
      let start = edge == .left ? initial.start : initial.end
      s.timeline.resize(edge, to: start + delta)
    case .select(let start): s.loopPreview = min(start, frame)...max(start, frame)
    case .scrub: s.seek(frame)
    }
  }

  override func mouseUp(with event: NSEvent) {
    defer { finish() }
    guard let s, let drag else { return }
    let page = lane == .overview ? s.timeline.song : initial
    let frame = page.position(point(event).x, width)
    if case .added = drag { return }
    if case .note(let change) = drag {
      if let preview = s.notePreview { s.replaceNote(change.selection, with: preview) }
      return
    }
    if !moved {
      s.seek(frame)
      return
    }
    switch drag {
    case .select(let a):
      if abs(a - frame) >= s.p.minimumLoopFrames {
        s.select(min(a, frame), max(a, frame))
      } else {
        s.seek(frame)
      }
    case .bar(let bar):
      if s.timing.beats.contains(bar) { s.lockBar(bar.barNumber, at: min(s.length - 1, frame)) }
    case .scrub: s.seek(frame)
    default: break
    }
  }

  func finish() {
    guard drag != nil else { return }
    drag = nil
    s?.notePreview = nil
    s?.trackingTime = false
    s?.loopPreview = nil
    s?.barPreview = nil
  }

  private func zoom(_ factor: CGFloat, event: NSEvent) {
    guard let s else { return }
    let fraction = point(event).x / width
    if lane == .overview {
      let song = s.timeline.song
      let frame = song.position(point(event).x, width)
      s.timeline.zoom(by: factor, at: s.timeline.visible.x(frame, 1))
    } else {
      s.timeline.zoom(by: factor, at: fraction)
    }
    s.timeline.pauseIfHidden(s.frame)
  }

  override func magnify(with event: NSEvent) {
    zoom(1 + event.magnification, event: event)
  }

  override func scrollWheel(with event: NSEvent) {
    guard let s else { return }
    let x = event.scrollingDeltaX
    let y = event.scrollingDeltaY
    let delta = (abs(x) > abs(y) ? x : y) * (event.hasPreciseScrollingDeltas ? 1 : 16)
    if !event.modifierFlags.intersection([.command, .option]).isEmpty {
      zoom(exp2(delta / 180), event: event)
    } else if delta != 0 {
      s.timeline.pan(by: Int64((-delta / width * CGFloat(s.timeline.visible.span)).rounded()))
    }
  }
}
