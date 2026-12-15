import AppKit
import ShedCore
import SwiftUI

// Keep the initial transposition and source span through pedal changes and
// background analysis. Generated chord IDs can change while typing.
struct ChordDraft {
  let position: SourceFrame
  let original: ChordEvent
  let shift: Int
  var text: String
}

extension Session {
  func beginChordEdit(at position: SourceFrame) {
    chartVisible = true
    guard
      let chord = p.chords.first(where: {
        $0.startFrame <= position && position < $0.endFrame
      })
    else { return }
    editingChord = ChordDraft(
      position: position, original: chord, shift: p.semitones,
      text: p.chordLabel(chord, mode: .concert))
  }

  func renameSection(_ original: SongSection, to name: String) {
    guard
      let current = p.sections.first(where: {
        $0.startFrame == original.startFrame && $0.endFrame == original.endFrame
          && $0.label == original.label && $0.isUserEdited == original.isUserEdited
      })
    else {
      message = "Section changed while editing. Select the new section to rename it."
      return
    }
    edit { $0.renameSection(id: current.id, to: name) }
  }

  func commitChord() -> Bool {
    guard let draft = editingChord, let symbol = ChordSymbol(draft.text), !suspended
    else { return false }
    let original = draft.original
    guard
      let i = p.chords.firstIndex(where: {
        $0 == original
          || (!$0.isUserEdited && !original.isUserEdited
            && $0.startFrame == original.startFrame && $0.endFrame == original.endFrame)
      })
    else {
      message = "Chord changed while editing. Press Esc and select the new interval."
      return false
    }
    edit { $0.chords[i].edit(symbol, semitones: draft.shift) }
    editingChord = nil
    return true
  }
}

struct ChartRow: Identifiable {
  let bar: Int
  var cells: [ChartScore.Cell]
  var id: SourceFrame { cells[0].start }
  var section: SongSection? { cells[0].section }
  func contains(_ frame: SourceFrame) -> Bool { id <= frame && frame < cells.last!.end }

  func layout(in width: CGFloat, spacing: CGFloat = 0) -> [(cell: ChartScore.Cell, width: CGFloat)]
  {
    let available = max(0, width - spacing * CGFloat(cells.count - 1))
    let ticks = cells.reduce(0) { $0 + $1.duration }
    return cells.map { ($0, available * CGFloat($0.duration) / CGFloat(ticks)) }
  }

  static func rows(_ project: Project) -> [ChartRow] {
    var rows = [ChartRow]()
    for bar in ChartScore(project).bars {
      for (i, cell) in bar.cells.enumerated() {
        if i == 0 || cell.section != nil || rows.last?.cells.count == 8 {
          rows.append(ChartRow(bar: bar.number, cells: []))
        }
        rows[rows.count - 1].cells.append(cell)
      }
    }
    return rows
  }
}

/// One bar of the on-screen chart. Beats that keep the same chord are one span.
struct ChartBar: Identifiable {
  struct Span: Identifiable {
    var start, end: SourceFrame
    var duration: Int
    let label: String?
    /// Carries over the chord that ended the bar before.
    var repeats = false
    var id: SourceFrame { start }
  }
  let number: Int
  var spans: [Span]
  var section: SongSection?
  var id: SourceFrame { spans[0].start }
  var end: SourceFrame { spans[spans.count - 1].end }
  func contains(_ frame: SourceFrame) -> Bool { id <= frame && frame < end }

  /// Where the playhead sits across the bar, following musical time rather than frames.
  func progress(at frame: SourceFrame) -> Double {
    let total = spans.reduce(0) { $0 + $1.duration }
    var before = 0
    for span in spans {
      if frame < span.end {
        let inside = Double(max(0, frame - span.start)) / Double(max(1, span.end - span.start))
        return (Double(before) + inside * Double(span.duration)) / Double(max(1, total))
      }
      before += span.duration
    }
    return 1
  }

  /// The chord drawn at a fraction of the bar's width.
  func span(at fraction: Double) -> Span {
    let total = Double(max(1, spans.reduce(0) { $0 + $1.duration }))
    var end = 0.0
    return spans.first {
      end += Double($0.duration) / total
      return fraction < end
    } ?? spans[spans.count - 1]
  }

  func matches(_ other: ChartBar) -> Bool {
    spans.count == other.spans.count && spans.allSatisfy { $0.label != nil && $0.label != "—" }
      && zip(spans, other.spans).allSatisfy { $0.label == $1.label && $0.duration == $1.duration }
  }

  static func bars(_ project: Project) -> [ChartBar] {
    var previous: String?
    return ChartScore(project).bars.map { bar in
      var result = ChartBar(number: bar.number, spans: [])
      for cell in bar.cells {
        result.section = result.section ?? cell.section
        let label = cell.chord.map { project.chordLabel($0) }
        if let last = result.spans.last, last.label == label, cell.section == nil {
          result.spans[result.spans.count - 1].end = cell.end
          result.spans[result.spans.count - 1].duration += cell.duration
        } else {
          result.spans.append(
            Span(
              start: cell.start, end: cell.end, duration: cell.duration, label: label,
              repeats: result.spans.isEmpty && cell.section == nil && label == previous))
        }
      }
      previous = result.spans.last?.label
      return result
    }
  }
}

/// A line of the lead sheet. Sections always start a new one.
struct ChartLine: Identifiable {
  var bars: [ChartBar]
  var id: SourceFrame { bars[0].id }
  var section: SongSection? { bars[0].section }
  func contains(_ frame: SourceFrame) -> Bool { bars.contains { $0.contains(frame) } }

  static func lines(_ bars: [ChartBar], perLine: Int) -> [ChartLine] {
    var lines = [ChartLine]()
    for bar in bars {
      // The pickup before bar 1 stays off the four-bar count.
      if lines.isEmpty || bar.section != nil || lines[lines.count - 1].bars.count == perLine
        || lines[lines.count - 1].bars[0].number == 0
      {
        lines.append(ChartLine(bars: []))
      }
      lines[lines.count - 1].bars.append(bar)
    }
    return lines
  }
}

/// Splits a symbol so the root can read large and the rest small.
func splitChord(_ symbol: String) -> (root: String, rest: String) {
  let accidentals: Set<Character> = ["b", "#", "♭", "♯"]
  var end = symbol.startIndex
  func take(_ set: Set<Character>) {
    while end < symbol.endIndex, set.contains(symbol[end]) { end = symbol.index(after: end) }
  }
  take(accidentals)
  if end < symbol.endIndex {
    if "IViv".contains(symbol[end]) {
      take(["I", "V", "i", "v"])
    } else {
      end = symbol.index(after: end)
      take(accidentals)
    }
  }
  return (String(symbol[..<end]), String(symbol[end...]))
}

struct ChartOptions: View {
  let s: Session
  private var notation: Binding<ChordDisplayMode> {
    Binding(
      get: { s.chart.project.chordDisplayMode },
      set: { value in s.edit { $0.chordDisplayMode = value } })
  }
  var body: some View {
    Menu {
      ForEach([false, true], id: \.self) { minor in
        Section(minor ? "Minor" : "Major") {
          ForEach(0..<12, id: \.self) { pitch in
            Button(ChordSymbol.name(pitch) + (minor ? " minor" : " major")) {
              s.edit { $0.setKey(tonic: (pitch - $0.semitones + 12) % 12, minor: minor) }
            }
          }
        }
      }
    } label: {
      Text(
        s.chart.project.keys.first.map {
          "Key  " + ChordSymbol.name($0.tonicPitchClass + s.chart.project.semitones)
            + ($0.isMinor ? " minor" : " major")
        } ?? "Set key")
    }.fixedSize()
    Picker("Notation", selection: notation) {
      ForEach(ChordDisplayMode.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
    }.labelsHidden().pickerStyle(.segmented).frame(width: 196)
      .tip("Notation", "Show chords as letters, Roman numerals or Nashville numbers.")
  }
}

func chordText(_ label: String, size: CGFloat) -> Text {
  let parts = splitChord(
    label.replacingOccurrences(of: "b", with: "♭")
      .replacingOccurrences(of: "#", with: "♯"))
  let root = Text(parts.root).font(.system(size: size, weight: .semibold))
  let quality = Text(parts.rest).font(.system(size: size * 0.68, weight: .medium))
  return Text("\(root)\(quality)")
}

struct ChordChart: View {
  let s: Session
  var body: some View {
    if s.chart.lines.isEmpty && s.importProgress != nil {
      Text("Chords appear here once the recording is analyzed.")
        .foregroundStyle(Color.ink).frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if s.chart.lines.isEmpty {
      Button("Analyze Chords & Sections") { s.analyze() }
        .disabled(s.job != nil).frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      ChartBody(s: s)
        .onDisappear { s.editingChord = nil }
    }
  }
}

@MainActor private enum ChartMetrics {
  /// The margin holding the number of the line's first bar, as wide as the piano
  /// keys so both views start under the same edge of the waveform.
  static let gutter = PianoRoll.gutter
  static let bar: CGFloat = 31
  static let line: CGFloat = 34
  /// Pair two four-bar phrases on one row once each bar has enough width to read cleanly.
  static let wideThreshold: CGFloat = 940
  static let spaciousThreshold: CGFloat = 1160
  static let phraseGap: CGFloat = 12
  static let tightPhraseGap: CGFloat = 8
}

private struct Barline: View {
  var body: some View {
    Rectangle().fill(Color.ink.opacity(0.38)).frame(width: 1, height: 22)
  }
}

private struct LineNumber: View {
  let bar: Int
  var body: some View {
    // A pickup is bar 0 and goes unnumbered.
    Text(bar == 0 ? "" : String(bar))
      .font(.system(size: 10.5).monospacedDigit()).foregroundStyle(Color.ink.opacity(0.75))
      .padding(.leading, 12).frame(width: ChartMetrics.gutter, alignment: .leading)
      .accessibilityHidden(true)
  }
}

private struct ChartBody: View {
  let s: Session
  /// The line last clicked. It is under the pointer, so the chart stays put.
  @State private var clicked: SourceFrame?
  @State private var width: CGFloat = 0

  private var wide: Bool { width >= ChartMetrics.wideThreshold }
  private var spacious: Bool { width >= ChartMetrics.spaciousThreshold }

  private var rows: [ChartLine] {
    let base = s.chart.lines
    guard wide else { return base }
    var merged = [ChartLine]()
    var i = 0
    while i < base.count {
      let first = base[i]
      if i + 1 < base.count, first.bars.count == 4, first.bars[0].number != 0,
        base[i + 1].section == nil
      {
        merged.append(ChartLine(bars: first.bars + base[i + 1].bars))
        i += 2
      } else {
        merged.append(first)
        i += 1
      }
    }
    return merged
  }

  var body: some View {
    let lines = rows
    let perLine = wide ? 8 : 4
    let target = s.editingChord?.position ?? s.chart.bar ?? s.chart.line
    let current = target.flatMap { frame in lines.first { $0.contains(frame) }?.id }
    ScrollViewReader { reader in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
            LeadLine(
              s: s, line: line, perLine: perLine, spacious: spacious, first: index == 0
            ) { clicked = line.id }
              .id(line.id)
          }
        }
        .padding(.trailing, 12).padding(.vertical, 4)
      }
      .onGeometryChange(for: CGSize.self) {
        $0.size
      } action: { size in
        if abs(size.width - width) > 1 { width = size.width }
        if let current { reader.scrollTo(current, anchor: .center) }
      }
      .onChange(of: current) { _, id in
        defer { clicked = nil }
        guard let id, id != clicked else { return }
        withAnimation(.easeInOut(duration: 0.18)) {
          reader.scrollTo(id, anchor: .center)
        }
      }
    }
  }
}

private struct LeadLine: View {
  let s: Session
  let line: ChartLine
  let perLine: Int
  let spacious: Bool
  let first: Bool
  let clicked: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let section = line.section { SectionHeading(s: s, section: section, first: first) }
      HStack(spacing: 0) {
        LineNumber(bar: line.bars[0].number)
        phrase(0..<min(4, line.bars.count), slots: 4)
        if perLine == 8 {
          Spacer().frame(width: spacious ? ChartMetrics.phraseGap : ChartMetrics.tightPhraseGap)
          phrase(min(4, line.bars.count)..<line.bars.count, slots: 4)
        }
      }.frame(height: ChartMetrics.line)
    }
  }

  private func phrase(_ range: Range<Int>, slots: Int) -> some View {
    let size: CGFloat = perLine == 8 ? (spacious ? 16.5 : 15) : 18
    return HStack(spacing: 0) {
      ForEach(range, id: \.self) { i in
        let bar = line.bars[i]
        Measure(
          s: s, bar: bar, repeated: i > 0 && bar.matches(line.bars[i - 1]),
          playing: s.chart.bar == bar.id, last: i == range.upperBound - 1,
          chordSize: size, clicked: clicked
        )
        .modifier(ResultArrival(animate: s.revealing))
      }
      ForEach(range.count..<slots, id: \.self) { _ in
        Color.clear.frame(maxWidth: .infinity)
      }
    }
  }
}

/// A click anywhere in the bar plays from it. A double-click corrects the chord
/// under the pointer.
private struct Measure: View {
  let s: Session
  let bar: ChartBar
  let repeated: Bool
  let playing: Bool
  let last: Bool
  let chordSize: CGFloat
  let clicked: () -> Void

  private var edited: ChartBar.Span? {
    guard let target = s.editingChord?.position else { return nil }
    return bar.spans.first { $0.start <= target && target < $0.end }
  }
  private var shorthand: Bool { repeated && !playing && edited == nil }
  private var total: CGFloat { max(1, CGFloat(bar.spans.reduce(0) { $0 + $1.duration })) }

  var body: some View {
    GeometryReader { geo in
      HStack(spacing: 0) {
        ForEach(bar.spans) { span in
          chord(span)
            .frame(width: geo.size.width * CGFloat(span.duration) / total, height: geo.size.height)
        }
      }
      .overlay {
        if shorthand { RepeatMark().accessibilityHidden(true) }
      }
      .contentShape(Rectangle())
      .gesture(
        SpatialTapGesture().onEnded { tap in
          click(at: tap.location.x / max(1, geo.size.width))
        })
    }
    .frame(height: ChartMetrics.bar)
    .overlay(alignment: .leading) { Barline() }
    .overlay(alignment: .trailing) { if last { Barline() } }
    .overlay(alignment: .bottom) { loopLine }
    .overlay { if playing { BarProgress(s: s, bar: bar) } }
    .accessibilityElement(children: .ignore)
    .accessibilityAddTraits(.isButton)
    .accessibilityLabel(
      (bar.number == 0 ? "Pickup" : "Bar \(bar.number)") + ": "
        + bar.spans.compactMap(\.label).joined(separator: ", "))
    .accessibilityAction { play() }
    .accessibilityActions {
      ForEach(bar.spans.filter { $0.label != nil }) { span in
        Button("Correct \(span.label ?? "")") { s.beginChordEdit(at: span.start) }
      }
    }
  }

  private func play() {
    clicked()
    s.seek(bar.id)
  }

  private func click(at fraction: CGFloat) {
    guard (NSApp.currentEvent?.clickCount ?? 1) > 1 else { return play() }
    clicked()
    s.beginChordEdit(at: bar.span(at: fraction).start)
  }

  private var loopLine: some View {
    GeometryReader { geo in
      if let loop = s.chart.loop, bar.id < loop.upperBound, bar.end > loop.lowerBound {
        let left = geo.size.width * bar.progress(at: loop.lowerBound)
        let right = geo.size.width * bar.progress(at: loop.upperBound)
        Rectangle().fill(Color.loopInk).frame(width: max(0, right - left), height: 2)
          .offset(x: left)
      }
    }.frame(height: 2).allowsHitTesting(false)
  }

  private func chord(_ span: ChartBar.Span) -> some View {
    // Only the playing bar reads the span, so only it redraws as the chords pass.
    let active = playing && s.chart.span == span.start
    let shown = Binding(
      get: { edited?.id == span.id },
      set: { if !$0, edited?.id == span.id { s.editingChord = nil } })
    return Group {
      if let label = span.label {
        chordText(label, size: chordSize)
          .foregroundStyle(active ? Color.cue : span.repeats ? .ink : .primary)
          .opacity(shorthand ? 0 : 1)
      } else {
        Text("–").foregroundStyle(.secondary)
      }
    }
    .lineLimit(1).allowsTightening(true).minimumScaleFactor(0.30)
    .padding(.leading, span.id == bar.id ? 6 : 2).padding(.trailing, 1)
    .popover(isPresented: shown, arrowEdge: .bottom) { ChordEditor(s: s) }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// The single-measure repeat sign has solid dots, unlike a text percent sign.
private struct RepeatMark: View {
  var body: some View {
    Canvas { context, size in
      let center = CGPoint(x: size.width / 2, y: size.height / 2 - 1)
      var slash = Path()
      slash.move(to: CGPoint(x: center.x - 6, y: center.y + 6))
      slash.addLine(to: CGPoint(x: center.x + 6, y: center.y - 6))
      let tint = Color.ink.opacity(0.6)
      context.stroke(slash, with: .color(tint), lineWidth: 2)
      for offset in [-4.0, 4.0] {
        let dot = CGRect(x: center.x + offset - 1.5, y: center.y + offset - 1.5, width: 3, height: 3)
        context.fill(Path(ellipseIn: dot), with: .color(tint))
      }
    }
  }
}

private struct ChordEditor: View {
  let s: Session
  @FocusState private var focused: Bool

  private var variants: [String] {
    guard let draft = s.editingChord else { return [] }
    let root = splitChord(s.chart.project.chordLabel(draft.original, mode: .concert)).root
    return ["", "m", "7", "m7", "sus4"].map { root + $0 }.filter { ChordSymbol($0) != nil }
  }

  var body: some View {
    let text = Binding(
      get: { s.editingChord?.text ?? "" }, set: { s.editingChord?.text = $0 })
    VStack(alignment: .leading, spacing: 8) {
      TextField("Chord", text: text)
        .textFieldStyle(.roundedBorder)
        .accessibilityLabel("Concert chord symbol")
        .focused($focused)
        .onAppear { focused = true }
        .onSubmit {
          if !s.commitChord() { focused = true }
        }
        .onExitCommand { s.editingChord = nil }
        .overlay(
          RoundedRectangle(cornerRadius: 5).stroke(
            ChordSymbol(text.wrappedValue) == nil ? .red : .clear))
      HStack(spacing: 4) {
        ForEach(variants, id: \.self) { symbol in
          Button {
            s.editingChord?.text = symbol
            _ = s.commitChord()
          } label: {
            chordText(symbol, size: 14).frame(minWidth: 28)
          }
        }
      }
    }
    .padding(10).frame(minWidth: 220)
  }
}

private struct SectionHeading: View {
  let s: Session
  let section: SongSection
  let first: Bool
  @State private var draft = ""
  /// The section being renamed, as it was when renaming began.
  @State private var original: SongSection?
  @FocusState private var focused: Bool

  var body: some View {
    Group {
      if let original {
        TextField("Section", text: $draft)
          .textFieldStyle(.roundedBorder).frame(width: 160).focused($focused)
          .onAppear { focused = true }
          .onSubmit {
            s.renameSection(original, to: draft)
            self.original = nil
          }
          .onExitCommand { self.original = nil }
          .onChange(of: focused) { if !focused { self.original = nil } }
          .accessibilityLabel("Section name")
      } else {
        Text(section.label)
          .foregroundStyle(Color.section(section, in: s.chart.project))
          .onTapGesture(count: 2) { rename() }
          .accessibilityAddTraits(.isHeader)
          .accessibilityAction(named: "Rename") { rename() }
      }
    }
    .font(.system(size: 12, weight: .semibold))
    .frame(height: 17).padding(.leading, ChartMetrics.gutter).padding(.top, first ? 1 : 5)
  }

  private func rename() {
    draft = section.label
    original = section
  }
}
