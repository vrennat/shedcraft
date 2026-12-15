import ShedCore
import SwiftUI

/// One system. The pitch scale fits the ledger lines, and the same horizontal
/// positions drive engraving, scrubbing and the two playback markers.
struct StaffLine {
  let bars: ArraySlice<NoteScore.Bar>
  let rect: CGRect
  let mode: NotationMode
  let slots: Range<Int>
  let space, center: CGFloat
  let shift: Int
  private let positions: [CGFloat]

  init(bars: ArraySlice<NoteScore.Bar>, rect: CGRect, mode: NotationMode) {
    self.bars = bars
    self.rect = rect
    self.mode = mode
    slots = bars.first!.slots.lowerBound..<bars.last!.slots.upperBound
    let groups = bars.flatMap(\.groups)
    let steps = groups.flatMap { $0.pitches.map(\.step) }
    let low = steps.min() ?? 2
    let high = steps.max() ?? 10
    let offset = high < 0 ? 14 : high < 6 && low < -4 ? 7 : 0
    shift = offset
    let above = mode == .staff ? max(4, CGFloat(high + offset - 6) / 2 + 1) : 3.5
    let below = mode == .staff ? max(4, CGFloat(6 - low - offset) / 2 + 1) : 3.5
    let margin = min(26, rect.height * 0.23)
    let unit = min(mode == .staff ? 13 : 16, max(3, (rect.height - margin - 3) / (above + below)))
    space = unit
    center = rect.midY + margin / 2 + (above - below) * unit / 2
    var widths = [CGFloat](repeating: 1, count: slots.count + 1)
    var fifths = StaffPitch.fifths(groups.first?.key)
    let header = mode == .staff ? CGFloat(6 + abs(fifths)) * unit : 55
    for bar in bars {
      widths[bar.slots.lowerBound - slots.lowerBound] += 0.6
      for group in bar.groups {
        let index = group.slots.lowerBound - slots.lowerBound
        let next = StaffPitch.fifths(group.key)
        if next != fifths { widths[index] += CGFloat(max(1, abs(next))) * 0.65 + 0.7 }
        fifths = next
        if group.pitches.contains(where: { $0.accidental != nil }) { widths[index] += 0.55 }
      }
    }
    let scale = (rect.width - header) / widths.reduce(0, +)
    var x = rect.minX + header
    positions = widths.map {
      x += $0 * scale
      return x
    }
  }

  func x(_ slot: CGFloat) -> CGFloat {
    let index = max(0, slot - CGFloat(slots.lowerBound))
    let i = Int(index)
    guard i < positions.count - 1 else { return rect.maxX }
    return positions[i] + (positions[i + 1] - positions[i]) * (index - CGFloat(i))
  }

  func slot(at frame: Int64, grid: NoteGrid) -> CGFloat {
    let near = grid.nearest(frame)
    let i = min(grid.last - 1, max(0, grid.frames[near] > frame ? near - 1 : near))
    let fraction = CGFloat(frame - grid.frames[i]) / CGFloat(grid.frames[i + 1] - grid.frames[i])
    return CGFloat(i) + fraction
  }

  private func y(_ step: Int) -> CGFloat { center + CGFloat(6 - step) * space / 2 }
  private func barX(_ i: Int) -> CGFloat {
    x(CGFloat(i)) - min(space * 1.8, (x(CGFloat(i + 1)) - x(CGFloat(i))) * 0.8)
  }

  @MainActor func draw(_ c: CGContext, score: NoteScore, loop: ClosedRange<Int64>?) {
    c.saveGState()
    defer { c.restoreGState() }
    c.clip(to: rect)
    let count = mode == .staff ? 5 : mode.strings.count
    let half = CGFloat(count - 1) * space / 2
    let top = center - half
    let bottom = center + half
    if let loop {
      let a = slot(at: loop.lowerBound, grid: score.grid)
      let b = slot(at: loop.upperBound, grid: score.grid)
      func boundary(_ value: CGFloat) -> CGFloat {
        if value == CGFloat(slots.upperBound) { return rect.maxX - 1 }
        if bars.contains(where: { CGFloat($0.slots.lowerBound) == value }) {
          return barX(Int(value))
        }
        return x(value)
      }
      let left = a < CGFloat(slots.lowerBound) ? barX(slots.lowerBound) : boundary(a)
      let right = b >= CGFloat(slots.upperBound) ? rect.maxX : boundary(b)
      if b > CGFloat(slots.lowerBound), a < CGFloat(slots.upperBound) {
        let band = CGRect(x: left, y: rect.minY + 3, width: right - left, height: rect.height - 6)
        c.setFillColor(NSColor(Color.cycle).withAlphaComponent(0.08).cgColor)
        c.fill(band)
        c.setStrokeColor(NSColor(Color.loopInk).cgColor)
        for value in [a, b]
        where value >= CGFloat(slots.lowerBound) && value <= CGFloat(slots.upperBound) {
          let edge = boundary(value)
          rule(c, edge, band.minY + 20, edge, band.maxY, 2)
        }
      }
    }
    c.setStrokeColor(NSColor(Color.ink).withAlphaComponent(0.72).cgColor)
    for i in 0..<count {
      let yy = top + CGFloat(i) * space
      rule(c, rect.minX, yy, rect.maxX, yy, 0.85)
    }
    var fifths = StaffPitch.fifths(bars.first?.groups.first?.key)
    var meterX = rect.minX + 40
    if mode == .staff {
      text("𝄞", rect.minX + 1.55 * space, center, space * 5.5)
      if shift > 0 {
        text(shift == 14 ? "15" : "8", rect.minX + space * 1.55, center + 3.5 * space, space)
      }
      if fifths != 0 { signature(fifths, at: rect.minX + space * 3.5) }
      meterX = rect.minX + space * CGFloat(5 + abs(fifths))
    } else {
      for (i, key) in mode.strings.enumerated() {
        text(
          String(pitchName(key).prefix(1)), rect.minX + 9, top + CGFloat(i) * space,
          space * 0.85, ink: NSColor(Color.ink), knockout: true)
      }
    }
    text(String(score.meter.numerator), meterX, center - space, space * 1.85, bold: true)
    text(String(score.meter.denominator), meterX, center + space, space * 1.85, bold: true)
    for bar in bars {
      let edge = barX(bar.slots.lowerBound)
      c.setStrokeColor(NSColor(Color.ink).cgColor)
      rule(c, edge, top, edge, bottom, 1.2)
      text(String(bar.number), edge - 9, rect.minY + 12, 10, ink: NSColor(Color.ink))
      for (i, group) in bar.groups.enumerated() {
        let xx = x(CGFloat(group.slots.lowerBound))
        if let chord = group.chord {
          let symbol = chord.label(.concert, key: group.key, semitones: 0)
          text(
            symbol, xx - 4, rect.minY + 12, min(16, max(11, space * 1.35)), bold: true,
            leading: true)
        }
        let next = StaffPitch.fifths(group.key)
        if mode == .staff && next != fifths {
          signature(next, at: xx - CGFloat(max(1, abs(next)) + 1) * space)
          fifths = next
        }
        c.setFillColor(NSColor.labelColor.cgColor)
        c.setStrokeColor(NSColor.labelColor.cgColor)
        if mode == .staff {
          drawGroup(c, bar: bar, index: i, xx: xx)
        } else if let frets = mode.frets(group.pitches) {
          for (string, fret) in frets {
            text(
              String(fret), xx, top + CGFloat(string) * space, space * 0.95, bold: true,
              knockout: true)
          }
        } else {
          text("×", xx, center, space, knockout: true)
        }
      }
    }
    rule(c, rect.maxX - 1, top, rect.maxX - 1, bottom, 1.6)
  }

  @MainActor private func signature(_ fifths: Int, at start: CGFloat) {
    if fifths == 0 {
      text("♮", start, center, space * 2)
      return
    }
    let steps = fifths > 0 ? [10, 7, 11, 8, 5, 9, 6] : [6, 9, 5, 8, 4, 7, 3]
    for i in 0..<abs(fifths) {
      text(fifths > 0 ? "♯" : "♭", start + CGFloat(i) * space, y(steps[i]), space * 2)
    }
  }

  @MainActor private func drawGroup(_ c: CGContext, bar: NoteScore.Bar, index: Int, xx: CGFloat) {
    let g = bar.groups[index]
    let u = space
    let span = g.beam ?? index..<(index + 1)
    let notes = bar.groups[span].flatMap(\.pitches)
    let up = shift == 0 ? g.stemUp : (notes.map(\.step).max() ?? 0) + shift < 6
    let direction: CGFloat = up ? -1 : 1
    let size = g.slots.count
    guard let low = g.pitches.first, let high = g.pitches.last else {
      if size >= 8 {
        c.fill(
          CGRect(
            x: xx - u * 0.65, y: center - (size == 16 ? u : u * 0.5), width: u * 1.3,
            height: u * 0.5))
      } else {
        rest(c, size: size, x: xx)
      }
      if g.dotted { dot(c, xx + u, center - u / 2) }
      return
    }
    for step in stride(from: 0, through: low.step + shift, by: -2) {
      rule(c, xx - u, y(step), xx + u, y(step), 1)
    }
    for step in stride(from: 12, through: high.step + shift, by: 2) {
      rule(c, xx - u, y(step), xx + u, y(step), 1)
    }
    var last: Int?
    var displaced = false
    for pitch in g.pitches {
      let step = pitch.step + shift
      let yy = y(step)
      displaced = last == step - 1 && !displaced
      last = step
      let head = xx + (displaced ? u : 0)
      if let sign = pitch.accidental {
        text(["♭", "♮", "♯"][sign + 1], xx - u * 1.22, yy, u * 1.85)
      }
      c.saveGState()
      c.translateBy(x: head, y: yy)
      c.rotate(by: -0.32)
      c.fillEllipse(in: CGRect(x: -u * 0.65, y: -u * 0.46, width: u * 1.3, height: u * 0.92))
      if size >= 8 {
        c.setFillColor(NSColor(Color.desk).cgColor)
        c.fillEllipse(in: CGRect(x: -u * 0.43, y: -u * 0.24, width: u * 0.86, height: u * 0.48))
      }
      c.restoreGState()
      if g.dotted { dot(c, head + u, yy - (step.isMultiple(of: 2) ? u / 2 : 0)) }
      if pitch.tieOut || (pitch.tieIn && g.slots.lowerBound == slots.lowerBound) {
        let incoming = pitch.tieIn && g.slots.lowerBound == slots.lowerBound
        let a = incoming ? xx - 2 * u : head + u * 0.5
        let b = incoming ? xx - u * 0.5 : x(CGFloat(g.slots.upperBound)) - u * 0.5
        let side: CGFloat = pitch.key == low.key && g.pitches.count > 1 || up ? 1 : -1
        c.move(to: CGPoint(x: a, y: yy + side * u * 0.55))
        c.addQuadCurve(
          to: CGPoint(x: b, y: yy + side * u * 0.55),
          control: CGPoint(x: (a + b) / 2, y: yy + side * u * 1.65))
        c.setLineWidth(1.3)
        c.strokePath()
      }
    }
    guard size < 16 else { return }
    let stemX = xx - direction * u * 0.56
    let extreme = up ? notes.map(\.step).max()! : notes.map(\.step).min()!
    let tip = y(extreme + shift) + direction * u * 3.25
    rule(c, stemX, y((up ? low : high).step + shift), stemX, tip, 1.35)
    for flag in 0..<g.flags {
      let yy = tip - direction * u * CGFloat(flag) * 0.65
      if let beam = g.beam {
        let join = index + 1 < beam.upperBound && bar.groups[index + 1].flags > flag
        let joined = index > beam.lowerBound && bar.groups[index - 1].flags > flag
        if join {
          let nextX = x(CGFloat(g.slots.upperBound)) - direction * u * 0.56
          rule(c, stemX, yy, nextX, yy, u * 0.4)
        } else if !joined {
          rule(c, stemX, yy, stemX + (index == beam.lowerBound ? u : -u), yy, u * 0.4)
        }
      } else {
        c.move(to: CGPoint(x: stemX, y: yy))
        c.addQuadCurve(
          to: CGPoint(x: stemX + u * 0.8, y: yy - direction * u * 1.8),
          control: CGPoint(x: stemX + u * 1.2, y: yy - direction * u))
        c.setLineWidth(u * 0.22)
        c.strokePath()
      }
    }
  }

  // The system font has a treble clef but lacks the musical rest glyphs.
  private func rest(_ c: CGContext, size: Int, x: CGFloat) {
    c.saveGState()
    defer { c.restoreGState() }
    c.translateBy(x: x, y: center)
    c.scaleBy(x: space, y: space)
    c.setLineWidth(0.16)
    if size >= 4 {
      c.move(to: CGPoint(x: -0.25, y: -1.55))
      c.addLine(to: CGPoint(x: 0.33, y: -0.78))
      c.addLine(to: CGPoint(x: -0.28, y: -0.1))
      c.addLine(to: CGPoint(x: 0.35, y: 0.62))
      c.addQuadCurve(to: CGPoint(x: 0.02, y: 1.48), control: CGPoint(x: -0.85, y: 0.24))
      c.strokePath()
      rule(c, 0.28, -0.8, -0.28, -0.1, 0.38)
    } else {
      let flags = size == 1 ? 2 : 1
      let top: CGFloat = flags == 2 ? -1.35 : -0.75
      rule(c, 0.45, top, -0.2, 1.1, 0.14)
      for i in 0..<flags {
        let y = top + CGFloat(i) * 0.85
        let dx = 0.45 - CGFloat(i) * 0.23
        c.move(to: CGPoint(x: dx, y: y))
        c.addQuadCurve(
          to: CGPoint(x: dx - 0.65, y: y + 0.14),
          control: CGPoint(x: dx - 0.4, y: y + 0.55))
        c.strokePath()
        c.fillEllipse(in: CGRect(x: dx - 0.87, y: y - 0.16, width: 0.47, height: 0.47))
      }
    }
  }

  private func dot(_ c: CGContext, _ x: CGFloat, _ y: CGFloat) {
    c.fillEllipse(in: CGRect(x: x - 1.6, y: y - 1.6, width: 3.2, height: 3.2))
  }

  private func rule(
    _ c: CGContext, _ x: CGFloat, _ y: CGFloat, _ end: CGFloat, _ bottom: CGFloat, _ width: CGFloat
  ) {
    c.setLineWidth(width)
    c.move(to: CGPoint(x: x, y: y))
    c.addLine(to: CGPoint(x: end, y: bottom))
    c.strokePath()
  }

  @MainActor private func text(
    _ value: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat,
    bold: Bool = false, ink: NSColor = .labelColor, knockout: Bool = false, leading: Bool = false
  ) {
    let font = NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
    let run = NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: ink])
    let box = run.size()
    let origin = CGPoint(x: leading ? x : x - box.width / 2, y: y - box.height / 2)
    if knockout {
      NSColor(Color.desk).setFill()
      CGRect(origin: origin, size: box).insetBy(dx: -1, dy: 1).fill()
    }
    run.draw(at: origin)
  }
}
