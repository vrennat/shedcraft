import ShedCore
import SwiftUI

enum NotationMode: String, CaseIterable {
  case staff = "Staff"
  case guitar = "Guitar tab"
  case bass = "Bass tab"

  var strings: [Int] {
    switch self {
    case .staff: []
    case .guitar: [64, 59, 55, 50, 45, 40]
    case .bass: [43, 38, 33, 28]
    }
  }

  func supports(_ notes: [PitchNote]) -> Bool {
    if self == .staff { return true }
    let range = strings.last!...(strings.first! + 24)
    return !notes.isEmpty && notes.allSatisfy { range.contains($0.key) }
  }

  /// High notes take the highest available string first, leaving low
  /// strings free for the rest of the chord. Never reuse a sounding string.
  func frets(_ pitches: [StaffPitch]) -> [(string: Int, fret: Int)]? {
    var used = Set<Int>()
    var result = [(Int, Int)]()
    let tuning = strings
    for pitch in pitches.reversed() {
      guard
        let string = tuning.indices.first(where: {
          !used.contains($0) && (0...24).contains(pitch.key - tuning[$0])
        })
      else { return nil }
      used.insert(string)
      result.append((string, pitch.key - tuning[string]))
    }
    return result
  }
}

struct NotationPicker: View {
  @Bindable var s: Session
  var body: some View {
    let notes = s.currentNotes
    Picker("Notation", selection: $s.notationMode) {
      ForEach(NotationMode.allCases, id: \.self) { mode in
        Text(mode.rawValue).tag(mode).disabled(!mode.supports(notes))
      }
    }
    .labelsHidden().fixedSize()
    .onChange(of: s.notationMode.supports(notes), initial: true) {
      if !s.notationMode.supports(notes) { s.notationMode = .staff }
    }
  }
}

struct Notation: NSViewRepresentable {
  let s: Session

  func makeNSView(context: Context) -> ScoreView {
    let view = ScoreView(frame: .zero)
    view.seek = { [weak s] in s?.seek($0) }
    s.playheads.add(view)
    return view
  }

  func updateNSView(_ view: ScoreView, context: Context) {
    view.update(
      project: s.chart.project, notes: s.currentNotes, mode: s.notationMode,
      loop: s.loopBounds, frame: s.frame)
  }
}

/// The page is fixed between turns. On display refresh move only the two
/// cached markers, including on a backward seek or loop wrap.
final class ScoreView: PlayheadView {
  private var project: Project?
  private var notes = [PitchNote]()
  private var score: NoteScore?
  private var mode = NotationMode.staff
  private var loop: ClosedRange<Int64>?
  private var lines = [StaffLine]()
  private var paperSize = CGSize.zero
  private(set) var page: Range<Int64> = 0..<0
  var seek: ((Int64) -> Void)?
  private let cursor = MarkerView { bounds in
    NSColor(Color.signal).setFill()
    bounds.fill()
  }
  private let highlight = MarkerView { bounds in
    NSColor(Color.signal).withAlphaComponent(0.2).setFill()
    NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
  }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layerContentsRedrawPolicy = .onSetNeedsDisplay
    clipsToBounds = true
    addSubview(highlight)
    addSubview(cursor)
  }
  required init?(coder: NSCoder) { nil }
  override func isAccessibilityElement() -> Bool { true }
  override func accessibilityRole() -> NSAccessibility.Role? { .image }
  override func accessibilityLabel() -> String? { mode.rawValue }
  override func accessibilityValue() -> Any? {
    guard let score else { return nil }
    let i = score.grid.nearest(frameShown)
    let group = lines.flatMap(\.bars).flatMap(\.groups).first { $0.slots.contains(i) }
    return group?.pitches.map { pitchName($0.key) }.joined(separator: ", ")
  }

  func update(
    project: Project, notes: [PitchNote], mode: NotationMode,
    loop: ClosedRange<Int64>?, frame: Int64
  ) {
    if self.project != project || self.notes != notes {
      self.project = project
      self.notes = notes
      score = notes.isEmpty ? nil : NoteScore(project, notes: notes)
      page = 0..<0
    }
    if self.mode != mode {
      self.mode = mode
      page = 0..<0
    }
    if self.loop != loop {
      self.loop = loop
      needsDisplay = true
    }
    show(frame)
  }

  override func place() {
    guard let score, !bounds.isEmpty else {
      if !lines.isEmpty {
        lines = []
        needsDisplay = true
      }
      cursor.isHidden = true
      highlight.isHidden = true
      return
    }
    let frames = score.grid.frames
    if paperSize != bounds.size || !page.contains(frameShown) {
      paperSize = bounds.size
      let perLine = max(
        1, min(4, Int((bounds.width - 124) / CGFloat(max(230, score.meter.numerator * 62)))))
      let count = max(1, Int(bounds.height / (mode == .staff ? 160 : 124)))
      let capacity = count * perLine
      let bar =
        score.bars.firstIndex { frames[$0.slots.upperBound] > frameShown } ?? score.bars.count - 1
      let start = bar / capacity * capacity
      let end = min(score.bars.count, start + capacity)
      let height = bounds.height / CGFloat(count)
      lines = stride(from: start, to: end, by: perLine).enumerated().map { row, i in
        let rect = CGRect(x: 16, y: CGFloat(row) * height, width: bounds.width - 32, height: height)
        return StaffLine(bars: score.bars[i..<min(i + perLine, end)], rect: rect, mode: mode)
      }
      page =
        frames[score.bars[start].slots.lowerBound]..<frames[score.bars[end - 1].slots.upperBound]
      needsDisplay = true
    }
    guard let line = lines.first(where: { frames[$0.slots.upperBound] > frameShown }) else {
      return
    }
    let slot = line.slot(at: frameShown, grid: score.grid)
    let group = line.bars.lazy.flatMap(\.groups).first { $0.slots.contains(Int(slot)) }
    func move(_ view: MarkerView, x: CGFloat, width: CGFloat) {
      let size = CGSize(width: width, height: max(1, line.rect.height - 28))
      if view.frame.size != size {
        view.setFrameSize(size)
        view.needsDisplay = true
      }
      if view.isHidden { view.isHidden = false }
      let origin = CGPoint(x: snap(x - width / 2), y: line.rect.minY + 24)
      if view.frame.origin != origin { view.setFrameOrigin(origin) }
    }
    move(cursor, x: line.x(slot), width: 1.5)
    if let group, !group.pitches.isEmpty {
      move(highlight, x: line.x(CGFloat(group.slots.lowerBound)), width: line.space * 2)
    } else if !highlight.isHidden {
      highlight.isHidden = true
    }
  }

  override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
  override func mouseDown(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    guard let score, let line = lines.first(where: { $0.rect.contains(point) }) else { return }
    let i =
      line.slots.min(by: {
        abs(line.x(CGFloat($0)) - point.x) < abs(line.x(CGFloat($1)) - point.x)
      }) ?? line.slots.lowerBound
    seek?(score.grid.frames[i])
  }

  override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

  override func draw(_ dirtyRect: NSRect) {
    NSColor(Color.desk).setFill()
    dirtyRect.fill()
    guard let score, let context = NSGraphicsContext.current?.cgContext else { return }
    for line in lines where line.rect.intersects(dirtyRect) {
      line.draw(context, score: score, loop: loop)
    }
  }
}
