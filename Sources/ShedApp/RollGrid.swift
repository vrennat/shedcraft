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

struct RollGrid: View {
  let s: Session
  @State private var fit = KeyFit()

  var body: some View {
    let page = s.timeline.visible
    let near = s.currentNotes.filter {
      $0.start < page.end + page.span && $0.end > page.start - page.span
    }
    let notes = near.filter { $0.start < page.end && $0.end > page.start }
    let keys = s.rollKeys ?? fit.range(for: near, bass: s.rollInput.kind == .bass)
    HStack(spacing: 0) {
      Keyboard(keys: keys, manual: Bindable(s).rollKeys).frame(width: PianoRoll.gutter)
      ZStack {
        if s.rollSpectrum { RollSpectrum(s: s, keys: keys, page: page) }
        NoteBlocks(
          page: page, keys: keys, notes: notes, grid: s.timing, loop: s.loopBounds,
          markers: s.timelineMarkers)
        RollCursor(s: s, page: page)
        TimelineInput(s: s, lane: .roll)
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

private struct NoteBlocks: View {
  @Environment(\.colorScheme) private var scheme
  let page: TimeWindow
  let keys: KeyRange
  let notes: [PitchNote]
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
      for beat in beats where beat.isDownbeat || beats.count < Int(size.width / 8) {
        line(beat.sourceFrame, .ink.opacity(beat.isDownbeat ? 0.5 : 0.19), 1)
      }
      for marker in markers { line(marker.sourceFrame, .pink.opacity(0.8), 1.5) }
      for note in notes where note.key >= keys.low && note.key <= keys.high {
        let a = x(note.start)
        let b = x(note.end)
        let y = CGFloat(keys.high - note.key) * h
        let gap = min(1.5, h * 0.1)
        let rect = CGRect(x: a, y: y + gap, width: max(1, b - a - 1), height: h - 2 * gap)
        let path = Path(roundedRect: rect, cornerRadius: min(4, h * 0.25, rect.width / 3))
        let fill = scheme == .dark ? Color.cycle : Color.loopInk
        context.fill(path, with: .color(fill))
        if h >= 14 && rect.width > (accidental(note.key) ? 28 : 21) {
          let label = Text(pitchName(note.key)).font(.system(size: 10, weight: .bold))
            .foregroundColor(scheme == .dark ? .black : .white)
          context.draw(label, at: CGPoint(x: a + 4, y: rect.midY), anchor: .leading)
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

/// Build the optional energy layer once per source. Panning and pitch changes only crop it.
private struct RollSpectrum: View {
  let s: Session
  let keys: KeyRange
  let page: TimeWindow

  var body: some View {
    let spectrum = s.rollCache.entries[s.rollInput]?.spectrum
    Canvas { context, size in
      guard let spectrum else { return }
      let h = size.height / CGFloat(keys.count)
      let w = page.x(page.start + spectrum.hop, size.width)
      let rect = CGRect(
        x: page.x(0, size.width) - w / 2, y: CGFloat(keys.high - 108) * h,
        width: w * CGFloat(spectrum.image.width), height: 88 * h)
      context.draw(Image(decorative: spectrum.image, scale: 1), in: rect)
    }.opacity(0.25)
  }
}
