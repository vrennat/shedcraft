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

private extension ChartScore.Bar {
  /// A free section cut can leave one tick of a chord beside a long hold.
  /// Reserve up to an eighth of a bar for that fragment in the layout only.
  var minimumDisplayTicks: Int {
    guard cells.dropFirst().contains(where: { $0.section != nil }) else { return 0 }
    return cells.reduce(0) { $0 + $1.duration } / 8
  }
}

struct ChartRow {
  let bar: Int
  var cells: [ChartScore.Cell]
  let minimumDisplayTicks: Int
  var section: SongSection? { cells[0].section }
  func contains(_ frame: SourceFrame) -> Bool { cells[0].start <= frame && frame < cells.last!.end }

  func layout(in width: CGFloat, spacing: CGFloat = 0) -> [(cell: ChartScore.Cell, width: CGFloat)]
  {
    let available = max(0, width - spacing * CGFloat(cells.count - 1))
    let weights = cells.map { max(minimumDisplayTicks, $0.duration) }
    let ticks = weights.reduce(0, +)
    return zip(cells, weights).map { ($0, available * CGFloat($1) / CGFloat(ticks)) }
  }

  static func rows(_ project: Project) -> [ChartRow] {
    var rows = [ChartRow]()
    for bar in ChartScore(project).bars {
      let minimum = bar.minimumDisplayTicks
      for (i, cell) in bar.cells.enumerated() {
        if i == 0 || cell.section != nil || cell.keyChange != nil || rows.last?.cells.count == 8 {
          rows.append(ChartRow(bar: bar.number, cells: [], minimumDisplayTicks: minimum))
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
    var minimumDisplayTicks = 0
    var weight: Int { max(duration, minimumDisplayTicks) }
    let label: String?
    /// Carries over the chord that ended the bar before.
    var repeats = false
    var id: SourceFrame { start }
  }
  let number: Int
  var spans: [Span]
  var section: SongSection?
  var keyChange: KeySegment?
  var id: SourceFrame { spans[0].start }
  var end: SourceFrame { spans[spans.count - 1].end }
  func contains(_ frame: SourceFrame) -> Bool { id <= frame && frame < end }

  /// Where the playhead sits across the bar, following musical time rather than frames.
  func progress(at frame: SourceFrame) -> Double {
    let total = spans.reduce(0) { $0 + $1.weight }
    var before = 0
    for span in spans {
      if frame < span.end {
        let inside = Double(max(0, frame - span.start)) / Double(max(1, span.end - span.start))
        return (Double(before) + inside * Double(span.weight)) / Double(max(1, total))
      }
      before += span.weight
    }
    return 1
  }

  /// The chord drawn at a fraction of the bar's width.
  func span(at fraction: Double) -> Span {
    let total = Double(max(1, spans.reduce(0) { $0 + $1.weight }))
    var end = 0.0
    return spans.first {
      end += Double($0.weight) / total
      return fraction < end
    } ?? spans[spans.count - 1]
  }

  func matches(_ other: ChartBar) -> Bool {
    spans.count == other.spans.count && spans.allSatisfy { $0.label != nil && $0.label != "—" }
      && zip(spans, other.spans).allSatisfy { $0.label == $1.label && $0.duration == $1.duration }
  }

  static func bars(_ project: Project) -> [ChartBar] {
    var previous: String?
    var bars = [ChartBar]()
    for bar in ChartScore(project).bars {
      let minimum = bar.minimumDisplayTicks
      var result = ChartBar(number: bar.number, spans: [])
      for cell in bar.cells {
        if cell.keyChange != nil || cell.section != nil {
          if !result.spans.isEmpty {
            bars.append(result)
            result = ChartBar(number: bar.number, spans: [])
          }
          result.section = cell.section
          result.keyChange = cell.keyChange
          previous = nil
        }
        let label = cell.chord.map { project.chordLabel($0, at: cell.start) }
        if let last = result.spans.last, last.label == label {
          result.spans[result.spans.count - 1].end = cell.end
          result.spans[result.spans.count - 1].duration += cell.duration
        } else {
          result.spans.append(
            Span(
              start: cell.start, end: cell.end, duration: cell.duration,
              minimumDisplayTicks: minimum, label: label,
              repeats: result.spans.isEmpty && label == previous))
        }
      }
      previous = result.spans.last?.label
      bars.append(result)
    }
    return bars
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
      if lines.isEmpty || bar.section != nil || bar.keyChange != nil
        || lines[lines.count - 1].bars.count == perLine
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
    let project = s.chart.project
    let frame = s.chart.span ?? 0
    let key = project.key(at: frame)
    Menu {
      if let section = project.sections.first(where: { $0.startFrame <= frame && frame < $0.endFrame }) {
        Menu(section.label) {
          KeyChoices(s: s, range: section.startFrame..<section.endFrame)
        }
      }
      if let key, key.startFrame > 0 || key.endFrame < project.primarySource.frameCount {
        Menu("This key segment") { KeyChoices(s: s, range: key.startFrame..<key.endFrame) }
      }
      Menu("Whole song") { KeyChoices(s: s, range: nil) }
    } label: {
      Text(key.map { "Key  " + $0.name(semitones: project.semitones) } ?? "Set key")
    }.fixedSize()
    Picker("Notation", selection: notation) {
      ForEach(ChordDisplayMode.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
    }.labelsHidden().pickerStyle(.segmented).frame(width: 196)
      .tip("Notation", "Show chords as letters, Roman numerals or Nashville numbers.")
  }
}

private struct KeyChoices: View {
  let s: Session
  let range: Range<SourceFrame>?

  var body: some View {
    ForEach([false, true], id: \.self) { minor in
      Section(minor ? "Minor" : "Major") {
        ForEach(0..<12, id: \.self) { pitch in
          Button(ChordSymbol.name(pitch) + (minor ? " minor" : " major")) {
            s.edit { $0.setKey(tonic: (pitch - $0.semitones + 12) % 12, minor: minor, in: range) }
          }
        }
      }
    }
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
    if s.chart.lines.isEmpty {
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
}

/// How many bars share a row: as many as the width holds at the chosen text size, in whole
/// four-bar phrases where they fit. Text keeps its size and rows get fewer bars instead.
struct ChartFit: Equatable {
  /// A chord's root at the default size.
  static let base: CGFloat = 16
  static let counts = [16, 12, 8, 4, 2, 1]
  static let phraseGap: CGFloat = 12
  /// Chords never shrink below this share of the chosen size to squeeze into a bar.
  static let shrink: CGFloat = 0.8
  let size: CGFloat
  let barsPerRow: Int
  var scale: CGFloat { size / Self.base }

  init(size: CGFloat, barsPerRow: Int) {
    self.size = size
    self.barsPerRow = barsPerRow
  }

  init(width: CGFloat, scale: Double, bars: [ChartBar]) {
    size = Self.base * CGFloat(scale)
    let need = Self.need(bars, size: size)
    let room = width - PianoRoll.gutter - 12
    barsPerRow =
      Self.counts.first { n in
        (room - CGFloat(max(0, n / 4 - 1)) * Self.phraseGap) / CGFloat(n) >= need
      } ?? 1
  }

  /// The width every bar needs for its chords to read at `size`.
  static func need(_ bars: [ChartBar], size: CGFloat) -> CGFloat {
    let widths = bars.map { bar -> CGFloat in
      let total = CGFloat(max(1, bar.spans.reduce(0) { $0 + $1.weight }))
      return bar.spans.map { span in
        let text = span.label.map { label(width: $0, size: size) } ?? size
        return (text + 9) * total / CGFloat(max(1, span.weight))
      }.max() ?? 0
    }
    return max(size * 3, widths.max() ?? 0)
  }

  /// Roughly how wide `chordText` sets a label.
  static func label(width label: String, size: CGFloat) -> CGFloat {
    let parts = splitChord(label)
    return 0.64 * size * (CGFloat(parts.root.count) + 0.68 * CGFloat(parts.rest.count))
  }

  /// The four-bar lines regrouped into rows of `barsPerRow`. Sections and pickups still
  /// start rows, and only whole phrases are joined.
  func rows(_ lines: [ChartLine]) -> [ChartLine] {
    let n = barsPerRow
    if n < 4 {
      return lines.flatMap { line in
        stride(from: 0, to: line.bars.count, by: n).map {
          ChartLine(bars: Array(line.bars[$0..<min($0 + n, line.bars.count)]))
        }
      }
    }
    var rows = [ChartLine]()
    var i = 0
    while i < lines.count {
      var row = lines[i]
      i += 1
      while i < lines.count, lines[i - 1].bars.count == 4, row.bars[0].number != 0,
        lines[i].section == nil, lines[i].bars[0].keyChange == nil,
        row.bars.count + lines[i].bars.count <= n
      {
        row.bars += lines[i].bars
        i += 1
      }
      rows.append(row)
    }
    return rows
  }
}

private struct Barline: View {
  let height: CGFloat
  var body: some View {
    Rectangle().fill(Color.ink.opacity(0.38)).frame(width: 1, height: height)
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
  @AppStorage(LayoutPreference.chartSize) private var step = ChartSize.standard

  var body: some View {
    let fit = ChartFit(
      width: width, scale: ChartSize.scale(step), bars: s.chart.lines.flatMap(\.bars))
    let lines = fit.rows(s.chart.lines)
    let target = s.editingChord?.position ?? s.chart.bar ?? s.chart.line
    let current = target.flatMap { frame in lines.first { $0.contains(frame) }?.id }
    ScrollViewReader { reader in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
            LeadLine(s: s, line: line, fit: fit, first: index == 0) { clicked = line.id }
              .id(line.id)
          }
        }
        .padding(.trailing, 12).padding(.vertical, 4)
      }
      .onGeometryChange(for: CGSize.self) {
        $0.size
      } action: { size in
        if abs(size.width - width) > 1 {
          width = size.width
        } else if let current {
          reader.scrollTo(current, anchor: .center)
        }
      }
      // Wait for the visible width to regroup the bars before centering the row.
      .onChange(of: width) {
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
  let fit: ChartFit
  let first: Bool
  let clicked: () -> Void

  private var slots: Int { min(4, fit.barsPerRow) }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if line.section != nil || line.bars[0].keyChange != nil {
        heading
      }
      HStack(spacing: 0) {
        LineNumber(bar: line.bars[0].number)
        ForEach(0..<max(1, fit.barsPerRow / 4), id: \.self) { i in
          if i > 0 { Spacer().frame(width: ChartFit.phraseGap) }
          let start = min(i * slots, line.bars.count)
          phrase(start..<min(start + slots, line.bars.count))
        }
      }.frame(height: ChartMetrics.line * fit.scale)
    }
  }

  private var heading: some View {
    HStack(spacing: 12) {
      if let section = line.section { SectionHeading(s: s, section: section) }
      if let key = line.bars[0].keyChange {
        Menu {
          KeyChoices(s: s, range: key.startFrame..<key.endFrame)
        } label: {
          Text(key.name(semitones: s.chart.project.semitones).replacingOccurrences(of: "b", with: "♭"))
        }
        .menuStyle(.borderlessButton).controlSize(.small).fixedSize().tint(Color.ink)
      }
      if let section = line.section, let progression = s.chart.progressions[section.id] {
        ProgressionText(progression: progression)
      }
    }
    .frame(height: 17).padding(.leading, ChartMetrics.gutter).padding(.top, first ? 1 : 5)
  }

  private func phrase(_ range: Range<Int>) -> some View {
    let size = fit.size
    return HStack(spacing: 0) {
      ForEach(range, id: \.self) { i in
        let bar = line.bars[i]
        Measure(
          s: s, bar: bar, repeated: i > 0 && bar.matches(line.bars[i - 1]),
          playing: s.chart.bar == bar.id, last: i == range.upperBound - 1,
          chordSize: size, scale: fit.scale, clicked: clicked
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
  let scale: CGFloat
  let clicked: () -> Void

  private var edited: ChartBar.Span? {
    guard let target = s.editingChord?.position else { return nil }
    return bar.spans.first { $0.start <= target && target < $0.end }
  }
  private var shorthand: Bool { repeated && !playing && edited == nil }
  private var total: CGFloat { max(1, CGFloat(bar.spans.reduce(0) { $0 + $1.weight })) }

  var body: some View {
    GeometryReader { geo in
      HStack(spacing: 0) {
        ForEach(bar.spans) { span in
          chord(span)
            .frame(width: geo.size.width * CGFloat(span.weight) / total, height: geo.size.height)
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
    .frame(height: ChartMetrics.bar * scale)
    .overlay(alignment: .leading) { Barline(height: 22 * scale) }
    .overlay(alignment: .trailing) { if last { Barline(height: 22 * scale) } }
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
    .lineLimit(1).allowsTightening(true).minimumScaleFactor(ChartFit.shrink)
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
    guard let draft = s.editingChord, let symbol = ChordSymbol(draft.text),
      let root = symbol.root else { return [] }
    let bass = symbol.bass.map { "/" + ChordSymbol.name($0) } ?? ""
    return ChordQuality.all.map {
      ChordSymbol.name(root) + ($0.name == "maj" ? "" : $0.name) + bass
    }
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
      LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3)) {
        ForEach(variants, id: \.self) { symbol in
          Button {
            s.editingChord?.text = symbol
            _ = s.commitChord()
          } label: {
            chordText(symbol, size: 14).frame(maxWidth: .infinity)
          }
        }
      }
    }
    .padding(10).frame(width: 310)
  }
}

private struct ProgressionText: View {
  let progression: SectionProgression

  private func names(_ labels: [String]) -> Text {
    Text(labels.joined(separator: "  ").replacingOccurrences(of: "b", with: "♭"))
  }

  var body: some View {
    let labels = progression.labels
    HStack(spacing: 8) {
      // Shorten between symbols so an accidental or slash bass never gets cut off.
      ViewThatFits(in: .horizontal) {
        names(labels)
        if labels.count > 8 {
          names(Array(labels.prefix(6)) + ["…"] + labels.suffix(2))
        }
        if labels.count > 3 {
          names(Array(labels.prefix(2)) + ["…"] + labels.suffix(1))
        }
      }
      .accessibilityLabel(names(labels))
      if progression.repeats > 1 { Text("×\(progression.repeats)").fixedSize() }
      if let first = progression.firstSection { Text("= \(first)") }
    }
    .lineLimit(1).font(.system(size: 11)).foregroundStyle(Color.ink)
    .frame(maxWidth: 440, alignment: .leading)
    .accessibilityElement(children: .combine)
  }
}

private struct SectionHeading: View {
  let s: Session
  let section: SongSection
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
          .lineLimit(1).layoutPriority(1)
          .foregroundStyle(Color.section(section, in: s.chart.project))
          .onTapGesture(count: 2) { rename() }
          .contextMenu {
            Button("Rename…") { rename() }
            Menu("Key") { KeyChoices(s: s, range: section.startFrame..<section.endFrame) }
            Divider()
            Button("Merge with Previous") { s.edit { $0.mergeSection(id: section.id, withNext: false) } }
              .disabled(section.startFrame == 0)
            Button("Merge with Next") { s.edit { $0.mergeSection(id: section.id, withNext: true) } }
              .disabled(section.endFrame == s.length)
            Button("Delete Section") { s.edit { $0.deleteSection(id: section.id) } }
              .disabled(s.timelineSections.count < 2)
          }
          .accessibilityAddTraits(.isHeader)
          .accessibilityAction(named: "Rename") { rename() }
      }
    }
    .font(.system(size: 12, weight: .semibold))
  }

  private func rename() {
    draft = section.label
    original = section
  }
}
