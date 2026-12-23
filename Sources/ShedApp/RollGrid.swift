import ShedAnalysis
import ShedCore
import SwiftUI

struct KeyRange: Equatable {
  let low, count: Int
  var high: Int { low + count - 1 }

  init(low: Int, count: Int) {
    self.count = min(88, max(8, count))
    self.low = max(21, min(109 - self.count, low))
  }

  static func fitting(_ notes: [PitchNote], bass: Bool) -> KeyRange {
    guard let first = notes.first else {
      return KeyRange(low: bass ? 23 : 42, count: bass ? 24 : 36)
    }
    var bottom = first.key
    var top = first.key
    for note in notes {
      bottom = min(bottom, note.key)
      top = max(top, note.key)
    }
    let count = max(16, top - bottom + 5)
    return KeyRange(low: (top + bottom - count + 1) / 2, count: count)
  }

  func zoom(_ factor: Double, at fraction: Double) -> KeyRange {
    let size = Int(min(88, max(8, (Double(count) / max(0.01, factor)).rounded())))
    return KeyRange(low: low + Int((Double(count - size) * fraction).rounded()), count: size)
  }
}

/// The range chosen by Fit keys. It looks a page ahead and behind and only
/// changes when the notes no longer fit, or fit loosely, so scrolling along a
/// song does not keep resizing every note.
final class KeyFit {
  private var last: KeyRange?

  func range(for notes: [PitchNote], bass: Bool) -> KeyRange {
    let want = KeyRange.fitting(notes, bass: bass)
    if let last, last.low <= want.low, last.high >= want.high, last.count <= want.count * 3 / 2 + 4 {
      return last
    }
    last = want
    return want
  }
}

/// The notes of one part, drawn in that part's color. A nil kind is the original recording.
struct RollLayer {
  let kind: StemKind?
  let notes: [PitchNote]
}

struct RollGrid: View {
  let s: Session
  @State private var fit = KeyFit()

  var body: some View {
    let page = s.timeline.visible
    let sources = s.rollLayers
    let layers = sources.map { input in
      let all = s.notes(for: input) ?? []
      return RollLayer(
        kind: input.kind,
        notes: all.filter { $0.start < page.end + page.span && $0.end > page.start - page.span })
    }
    let near = layers.flatMap(\.notes)
    let keys = s.rollKeys ?? fit.range(for: near, bass: sources.allSatisfy { $0.kind == .bass })
    HStack(spacing: 0) {
      Keyboard(keys: keys, manual: Bindable(s).rollKeys).frame(width: PianoRoll.gutter)
      ZStack {
        NoteBlocks(
          page: page, keys: keys, layers: layers, grid: s.timing, loop: s.loopBounds,
          markers: s.timelineMarkers)
        RollCursor(s: s, page: page)
        if let selection = s.noteSelection {
          NoteHighlight(note: s.notePreview ?? selection.note, keys: keys, page: page)
        }
        TimelineInput(s: s, lane: .roll, keys: keys)
      }.clipped()
    }.background(Color.desk)
  }
}

func pitchName(_ key: Int) -> String {
  let names = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
  return names[key % 12] + String(key / 12 - 1)
}

private func accidental(_ key: Int) -> Bool { [1, 3, 6, 8, 10].contains(key % 12) }

private struct Keyboard: View {
  let keys: KeyRange
  @Binding var manual: KeyRange?

  var body: some View {
    Canvas { context, size in
      let h = size.height / CGFloat(keys.count)
      for key in keys.low...keys.high {
        let y = CGFloat(keys.high - key) * h
        let black = accidental(key)
        let color = black ? Color(white: 0.14) : Color(white: 0.87)
        let w = black ? size.width * 0.6 : size.width
        let rect = CGRect(x: 0, y: y, width: w, height: max(1, h - 0.5))
        context.fill(Path(rect), with: .color(color))
        if key % 12 == 0 || h >= 15 {
          let font = Font.system(size: h < 11 ? 9 : 10, weight: .bold)
          let label = Text(pitchName(key)).font(font).foregroundColor(black ? .white : .black)
          let x = black ? w / 2 : size.width - 15
          context.draw(label, at: CGPoint(x: x, y: y + h / 2))
        }
      }
    }
    .background(Color(white: 0.77))
    .overlay { KeyInput(keys: keys, manual: $manual) }
    .tip(
      "Pitch range",
      "Scroll or drag vertically to move. Pinch or ⌘/⌥-scroll to zoom. Double-click to fit.")
  }
}

private struct KeyInput: NSViewRepresentable {
  let keys: KeyRange
  @Binding var manual: KeyRange?

  func makeNSView(context: Context) -> KeyView { KeyView(frame: .zero) }
  func updateNSView(_ view: KeyView, context: Context) {
    view.keys = keys
    view.apply = { manual = $0 }
  }

  final class KeyView: NSView {
    var keys = KeyRange(low: 21, count: 88)
    var apply: ((KeyRange?) -> Void)?
    private var start: (CGFloat, KeyRange)?
    private var remainder: CGFloat = 0
    private var zoomRemainder: CGFloat = 1

    override func mouseDown(with event: NSEvent) {
      if event.clickCount == 2 {
        apply?(nil)
        start = nil
      } else {
        start = (event.locationInWindow.y, keys)
      }
    }

    override func mouseDragged(with event: NSEvent) {
      guard let (y, range) = start else { return }
      let dy = (y - event.locationInWindow.y) / max(1, bounds.height)
      apply?(
        KeyRange(low: range.low + Int((dy * CGFloat(range.count)).rounded()), count: range.count))
    }

    private func change(_ factor: CGFloat, _ event: NSEvent) {
      let y = convert(event.locationInWindow, from: nil).y
      zoomRemainder *= factor
      let next = keys.zoom(zoomRemainder, at: y / max(1, bounds.height))
      if next.count == keys.count {
        if keys.count == 8 && zoomRemainder > 1 || keys.count == 88 && zoomRemainder < 1 {
          zoomRemainder = 1
        }
        return
      }
      zoomRemainder = 1
      keys = next
      apply?(next)
    }
    override func magnify(with event: NSEvent) { change(1 + event.magnification, event) }
    override func scrollWheel(with event: NSEvent) {
      let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 16)
      if !event.modifierFlags.intersection([.command, .option]).isEmpty {
        change(exp2(delta / 150), event)
      } else {
        remainder += delta / 14
        let step = Int(remainder)
        remainder -= CGFloat(step)
        keys = KeyRange(low: keys.low + step, count: keys.count)
        apply?(keys)
      }
    }
  }
}

private struct NoteHighlight: View {
  let note: PitchNote
  let keys: KeyRange
  let page: TimeWindow

  var body: some View {
    Canvas { context, size in
      let h = size.height / CGFloat(keys.count)
      let x = page.x(note.start, size.width)
      let w = max(2, page.x(note.end, size.width) - x)
      let y = CGFloat(keys.high - note.key) * h
      let rect = CGRect(x: x, y: y, width: w, height: h)
      let path = Path(roundedRect: rect, cornerRadius: min(3, h / 4))
      context.fill(path, with: .color(.signal.opacity(0.8)))
      context.stroke(path, with: .color(.primary), lineWidth: 1.5)
      if w > 9 {
        let grip = CGRect(x: rect.maxX - 4, y: y + 1, width: 2, height: max(1, h - 2))
        context.fill(Path(grip), with: .color(.primary))
      }
    }
  }
}

private struct NoteBlocks: View {
  @Environment(\.colorScheme) private var scheme
  let page: TimeWindow
  let keys: KeyRange
  let layers: [RollLayer]
  let grid: BeatGrid
  let loop: ClosedRange<Int64>?
  let markers: [Marker]

  var body: some View {
    Canvas { context, size in
      let h = size.height / CGFloat(keys.count)
      func x(_ time: Int64) -> CGFloat { page.x(time, size.width) }
      func line(_ time: Int64, _ color: Color, _ width: CGFloat) {
        let rect = CGRect(x: x(time), y: 0, width: width, height: size.height)
        context.fill(Path(rect), with: .color(color))
      }
      for key in keys.low...keys.high {
        let y = CGFloat(keys.high - key) * h
        let row = CGRect(x: 0, y: y, width: size.width, height: h)
        if accidental(key) { context.fill(Path(row), with: .color(.primary.opacity(0.05))) }
        if key % 12 == 0 {
          let rule = CGRect(x: 0, y: y + h - 1, width: size.width, height: 1)
          context.fill(Path(rule), with: .color(.ink.opacity(0.32)))
        }
      }
      if let loop {
        let a = x(loop.lowerBound)
        let b = x(loop.upperBound)
        let rect = CGRect(x: a, y: 0, width: b - a, height: size.height)
        context.fill(Path(rect), with: .color(.cycle.opacity(0.06)))
      }
      let beats = page.beats(in: grid)
      for beat in beats
      where beat.isSteady && (beat.isDownbeat || beats.count < Int(size.width / 8)) {
        line(beat.sourceFrame, .ink.opacity(beat.isDownbeat ? 0.5 : 0.19), 1)
      }
      for marker in markers { line(marker.sourceFrame, .pink.opacity(0.8), 1.5) }
      for layer in layers {
        let fill = layer.kind?.color ?? Color.ink.opacity(0.85)
        for note in layer.notes
        where note.key >= keys.low && note.key <= keys.high && note.start < page.end
          && note.end > page.start
        {
          let a = x(note.start)
          let b = x(note.end)
          let y = CGFloat(keys.high - note.key) * h
          let gap = min(1.5, h * 0.1)
          let rect = CGRect(x: a, y: y + gap, width: max(1, b - a - 1), height: h - 2 * gap)
          let path = Path(roundedRect: rect, cornerRadius: min(4, h * 0.25, rect.width / 3))
          context.fill(path, with: .color(fill))
          if h >= 14 && rect.width > (accidental(note.key) ? 28 : 21) {
            let label = Text(pitchName(note.key)).font(.system(size: 10, weight: .bold))
              .foregroundColor(scheme == .dark ? .black : .white)
            context.draw(label, at: CGPoint(x: a + 4, y: rect.midY), anchor: .leading)
          }
        }
      }
      if let loop {
        let gold = Color(red: 0.98, green: 0.71, blue: 0.16)
        line(loop.lowerBound, gold, 2)
        line(loop.upperBound, gold, 2)
      }
    }
  }
}
