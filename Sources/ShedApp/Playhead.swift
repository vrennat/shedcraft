import AppKit
import Observation
import ShedCore
import SwiftUI

// The playhead moves on every display refresh. Nothing in SwiftUI observes its
// position: markers and the clock follow it directly, and everything else reads
// `Readout`, which changes only when what it shows changes.

@MainActor protocol PlayheadFollower: AnyObject {
  func show(_ frame: SourceFrame)
}

@MainActor final class Playheads {
  private let followers = NSHashTable<AnyObject>.weakObjects()
  func add(_ follower: any PlayheadFollower) { followers.add(follower) }
  func move(to frame: SourceFrame) {
    for case let follower as any PlayheadFollower in followers.allObjects { follower.show(frame) }
  }
}

/// The names under the playhead, published separately from its position.
@MainActor @Observable final class Readout {
  private(set) var section: SongSection?
  private(set) var beat: BeatAnchor?
  private(set) var cue: ChordCue

  init(_ project: Project, timing: BeatGrid, frame: SourceFrame) {
    cue = ChordCue(project, at: frame)
    update(project, timing: timing, frame: frame)
  }

  func update(_ project: Project, timing: BeatGrid, frame: SourceFrame) {
    let part = project.sections.first { $0.startFrame <= frame && frame < $0.endFrame }
    if part != section { section = part }
    let pulse = timing.index(at: frame).map { timing.beats[$0] }
    if pulse != beat { beat = pulse }
    let next = ChordCue(project, at: frame)
    if next != cue { cue = next }
  }
}

/// A view that shows the playhead by moving its subviews, without laying anything out.
class PlayheadView: NSView, PlayheadFollower {
  private(set) var frameShown: SourceFrame = 0
  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func isAccessibilityElement() -> Bool { false }
  func show(_ frame: SourceFrame) {
    frameShown = frame
    place()
  }
  /// Positions the subviews for `frameShown` and the current size.
  func place() {}
  override func setFrameSize(_ size: NSSize) {
    super.setFrameSize(size)
    place()
  }
  /// Device pixels, so a thin line stays sharp as it moves.
  func snap(_ x: CGFloat) -> CGFloat {
    let scale = window?.backingScaleFactor ?? 2
    return (x * scale).rounded() / scale
  }
}

/// A fixed picture that is only ever moved.
final class MarkerView: NSView {
  private let paint: (NSRect) -> Void
  init(_ size: NSSize = .zero, paint: @escaping (NSRect) -> Void) {
    self.paint = paint
    super.init(frame: NSRect(origin: .zero, size: size))
    wantsLayer = true
    layerContentsRedrawPolicy = .onSetNeedsDisplay
  }
  required init?(coder: NSCoder) { nil }
  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func draw(_ dirtyRect: NSRect) { paint(bounds) }
  override func viewDidChangeBackingProperties() { needsDisplay = true }
}

/// The triangle under the section strip and bar ruler.
final class NeedleView: PlayheadView {
  var page: TimeWindow { didSet { place() } }
  private let marker = MarkerView(NSSize(width: 10, height: 6)) { _ in
    let path = NSBezierPath()
    path.move(to: NSPoint(x: 0, y: 0))
    path.line(to: NSPoint(x: 10, y: 0))
    path.line(to: NSPoint(x: 5, y: 6))
    path.close()
    NSColor(Color.signal).setFill()
    path.fill()
  }
  init(page: TimeWindow) {
    self.page = page
    super.init(frame: .zero)
    clipsToBounds = true
    addSubview(marker)
  }
  required init?(coder: NSCoder) { nil }
  override func place() {
    marker.setFrameOrigin(NSPoint(x: snap(page.x(frameShown, bounds.width) - 5), y: 18))
  }
}

/// The line down the piano roll.
final class LineView: PlayheadView {
  var page: TimeWindow { didSet { place() } }
  private let marker = MarkerView { bounds in
    NSColor.black.withAlphaComponent(0.7).setFill()
    bounds.fill()
    NSColor(Color.signal).setFill()
    NSRect(x: 1, y: 0, width: 2, height: bounds.height).fill()
  }
  init(page: TimeWindow) {
    self.page = page
    super.init(frame: .zero)
    clipsToBounds = true
    addSubview(marker)
  }
  required init?(coder: NSCoder) { nil }
  override func place() {
    if marker.frame.height != bounds.height {
      marker.setFrameSize(NSSize(width: 4, height: bounds.height))
      marker.needsDisplay = true
    }
    marker.setFrameOrigin(NSPoint(x: snap(page.x(frameShown, bounds.width) - 2), y: 0))
  }
}

/// The progress bar and dot along the bottom of the playing bar of the chart.
final class BarProgressView: PlayheadView {
  var bar: ChartBar { didSet { place() } }
  private let track = NSView()
  private let fill = MarkerView { bounds in
    NSColor(Color.signal).setFill()
    bounds.fill()
  }
  private let dot = MarkerView(NSSize(width: 7, height: 7)) { bounds in
    NSColor(Color.signal).setFill()
    NSBezierPath(ovalIn: bounds).fill()
  }
  init(bar: ChartBar) {
    self.bar = bar
    super.init(frame: .zero)
    track.clipsToBounds = true
    track.addSubview(fill)
    addSubview(track)
    addSubview(dot)
  }
  required init?(coder: NSCoder) { nil }
  override func place() {
    let width = bounds.width
    let size = NSSize(width: width, height: 3)
    if fill.frame.size != size {
      track.frame = NSRect(origin: NSPoint(x: 0, y: 2), size: size)
      fill.setFrameSize(size)
      fill.needsDisplay = true
    }
    let x = snap(width * bar.progress(at: frameShown))
    fill.setFrameOrigin(NSPoint(x: x - width, y: 0))
    dot.setFrameOrigin(NSPoint(x: x - 3, y: 0))
  }
}

/// Elapsed time, redrawn only when its digits change and never resizing anything.
final class ClockView: PlayheadView {
  static let font = NSFont.monospacedDigitSystemFont(ofSize: 17, weight: .medium)
  static let height = ceil(font.ascender - font.descender + font.leading)
  var rate: Double = 1
  private(set) var text = ""
  override func isAccessibilityElement() -> Bool { true }
  override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
  override func accessibilityValue() -> Any? { text }
  override func show(_ frame: SourceFrame) {
    let next = clockTime(frame, rate: rate)
    guard next != text else { return }
    text = next
    needsDisplay = true
  }
  override func draw(_ dirtyRect: NSRect) {
    text.draw(at: .zero, withAttributes: [
      .font: Self.font, .foregroundColor: NSColor(Color.ink),
    ])
  }
}

/// Places a follower in SwiftUI and registers it with the session.
private struct Follower<Marker: PlayheadView>: NSViewRepresentable {
  let s: Session
  let make: () -> Marker
  let update: (Marker) -> Void

  func makeNSView(context: Context) -> Marker {
    let view = make()
    s.playheads.add(view)
    return view
  }
  func updateNSView(_ view: Marker, context: Context) {
    update(view)
    view.show(s.frame)
  }
}

struct TimeNeedle: View {
  let s: Session
  let page: TimeWindow
  var body: some View {
    Follower(s: s, make: { NeedleView(page: page) }, update: { $0.page = page })
      .allowsHitTesting(false).accessibilityHidden(true)
  }
}

struct RollCursor: View {
  let s: Session
  let page: TimeWindow
  var body: some View {
    Follower(s: s, make: { LineView(page: page) }, update: { $0.page = page })
      .allowsHitTesting(false).accessibilityHidden(true)
  }
}

struct BarProgress: View {
  let s: Session
  let bar: ChartBar
  var body: some View {
    Follower(s: s, make: { BarProgressView(bar: bar) }, update: { $0.bar = bar })
      .frame(height: 7).allowsHitTesting(false)
  }
}

struct ElapsedTime: View {
  let s: Session
  var body: some View {
    Follower(s: s, make: ClockView.init, update: { $0.rate = s.rate })
      .frame(width: 106, height: ClockView.height)
  }
}
