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
    }.labelsHidden().pickerStyle(.segmented).frame(width: 215)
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
    if s.chart.lines.isEmpty {
      Group {
        if s.job != nil {
          JobProgress(s: s)
        } else {
          Button("Analyze Chords & Sections") { s.analyze() }
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      ChartBody(s: s)
        .onDisappear { s.editingChord = nil }
    }
  }
}

private struct ChartBody: View {
  let s: Session

  var body: some View {
    let lines = s.chart.lines
    let current =
      s.editingChord.flatMap { draft in lines.first { $0.contains(draft.position) }?.id }
      ?? s.chart.line
    ScrollViewReader { reader in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(lines) { line in
            LeadLine(s: s, line: line).id(line.id)
          }
        }
        .padding(.horizontal, 18).padding(.vertical, 6)
      }
      .onGeometryChange(for: CGFloat.self) {
        $0.size.height
      } action: { _ in
        if let current { reader.scrollTo(current, anchor: .center) }
      }
      .onChange(of: current) { _, id in
        guard let id else { return }
        withAnimation(.easeInOut(duration: 0.18)) {
          reader.scrollTo(id, anchor: .center)
        }
      }
      .onChange(of: s.editingChord?.position) { _, frame in
        if frame != nil, let current { reader.scrollTo(current, anchor: .center) }
      }
    }
  }
}

private struct LeadLine: View {
  let s: Session
  let line: ChartLine

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let section = line.section { SectionHeading(s: s, section: section) }
      HStack(spacing: 0) {
        ForEach(Array(line.bars.enumerated()), id: \.element.id) { i, bar in
          Measure(
            s: s, bar: bar, repeated: i > 0 && bar.matches(line.bars[i - 1]),
            playing: s.chart.bar == bar.id)
        }
        ForEach(line.bars.count..<4, id: \.self) { _ in
          Color.clear.frame(maxWidth: .infinity)
        }
      }.frame(height: 55)
    }
  }
}

private struct Measure: View {
  let s: Session
  let bar: ChartBar
  let repeated: Bool
  let playing: Bool
  @State private var hovered = false
  /// Only the playing bar reads the frame, so only it redraws as the song moves.
  private var playhead: SourceFrame? { playing ? s.frame : nil }

  private var shorthand: Bool {
    repeated && !hovered && playhead == nil
      && !(s.editingChord.map { bar.contains($0.position) } ?? false)
  }

  var body: some View {
    VStack(spacing: 0) {
      Button {
        s.seek(bar.id)
      } label: {
        Text(bar.number == 0 ? "Pickup" : String(bar.number))
          .font(.system(size: 11, weight: .medium).monospacedDigit())
          .foregroundStyle(playhead == nil ? Color.ink : .cue)
          .padding(.leading, 9)
          .frame(maxWidth: .infinity, alignment: .leading).frame(height: 18)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain).accessibilityLabel("Go to bar \(bar.number)")
      .tip("Bar \(bar.number)", "Click to play from here.")
      symbols
    }
    .frame(height: 49)
    .background(
      playhead != nil ? Color.signal.opacity(0.15) : Color.primary.opacity(hovered ? 0.05 : 0)
    )
    .overlay(alignment: .leading) {
      Rectangle().fill(Color.ink.opacity(0.35)).frame(width: 1, height: 30)
    }
    .overlay(alignment: .bottom) { timeline }
    .onHover { hovered = $0 }
    .zIndex(s.editingChord.map { bar.contains($0.position) } == true ? 1 : 0)
  }

  private var timeline: some View {
    GeometryReader { geo in
      let width = geo.size.width
      if let loop = s.chart.loop, bar.id < loop.upperBound, bar.end > loop.lowerBound {
        let left = width * bar.progress(at: loop.lowerBound)
        let right = width * bar.progress(at: loop.upperBound)
        Rectangle().fill(Color.loopInk).frame(width: max(0, right - left), height: 2)
          .offset(x: left)
      }
      if let playhead {
        let x = width * bar.progress(at: playhead)
        Rectangle().fill(Color.signal).frame(width: x, height: 3)
        Circle().fill(Color.signal).frame(width: 7, height: 7).offset(x: x - 3, y: -2)
      }
    }.frame(height: 2).allowsHitTesting(false)
  }

  private var symbols: some View {
    GeometryReader { geo in
      let total = CGFloat(bar.spans.reduce(0) { $0 + $1.duration })
      HStack(spacing: 0) {
        ForEach(bar.spans) { span in
          let width = geo.size.width * CGFloat(span.duration) / max(1, total)
          chord(span, width: width).frame(width: width)
            .zIndex(editing(span) ? 1 : 0)
        }
      }
      if shorthand {
        RepeatMark().frame(maxWidth: .infinity, maxHeight: .infinity)
          .allowsHitTesting(false).accessibilityHidden(true)
      }
    }.frame(height: 31)
  }

  private func editing(_ span: ChartBar.Span) -> Bool {
    guard let target = s.editingChord?.position else { return false }
    return span.start <= target && target < span.end
  }

  @ViewBuilder private func chord(_ span: ChartBar.Span, width: CGFloat) -> some View {
    if editing(span), let target = s.editingChord?.position {
      SymbolField(s: s, target: target).frame(minWidth: 76)
    } else if let label = span.label {
      let active = playhead.map { span.start <= $0 && $0 < span.end } ?? false
      let normal: Color = span.repeats ? .ink : .primary
      Button {
        s.beginChordEdit(at: span.start)
      } label: {
        chordText(label, size: 22)
          .lineLimit(1).minimumScaleFactor(0.30)
          .foregroundStyle(active ? Color.black : normal)
          .opacity(shorthand ? 0 : 1)
          .padding(.leading, width < 62 ? 3 : 6)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
          .background(active ? Color.signal : .clear, in: .rect(cornerRadius: 3))
          .padding(.horizontal, width < 62 ? 1 : 3).padding(.bottom, 4)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Edit chord \(label)")
      .accessibilityValue(active ? "At playhead" : "")
      .tip(label, "Click to correct. Return saves, Esc cancels.")
    } else {
      Text("–").foregroundStyle(.secondary).frame(maxWidth: .infinity)
    }
  }
}

/// The single-measure repeat sign has solid dots, unlike a text percent sign.
private struct RepeatMark: View {
  var body: some View {
    Canvas { context, size in
      let center = CGPoint(x: size.width / 2, y: size.height / 2 - 2)
      var slash = Path()
      slash.move(to: CGPoint(x: center.x - 8, y: center.y + 8))
      slash.addLine(to: CGPoint(x: center.x + 8, y: center.y - 8))
      context.stroke(slash, with: .color(.ink), lineWidth: 3)
      for offset in [-5.0, 5.0] {
        let dot = CGRect(x: center.x + offset - 2, y: center.y + offset - 2, width: 4, height: 4)
        context.fill(Path(ellipseIn: dot), with: .color(.ink))
      }
    }
  }
}

private struct SymbolField: View {
  let s: Session
  let target: SourceFrame
  @FocusState private var focused: Bool

  var body: some View {
    let draft = Binding(
      get: { s.editingChord?.text ?? "" },
      set: { text in
        if s.editingChord?.position == target { s.editingChord?.text = text }
      })
    TextField("Concert", text: draft)
      .accessibilityLabel("Concert chord symbol")
      .focused($focused)
      .onAppear { focused = true }
      .onSubmit {
        if !s.commitChord() { focused = true }
      }
      .onExitCommand { s.editingChord = nil }
      .onChange(of: focused) {
        if !focused, s.editingChord?.position == target { s.editingChord = nil }
      }
      .overlay(
        RoundedRectangle(cornerRadius: 4).stroke(
          ChordSymbol(draft.wrappedValue) == nil ? .red : .clear)
      )
      .tip("Concert symbol", "For example Ebm7, C/E or N.C.")
  }
}

private struct SectionHeading: View {
  let s: Session
  let section: SongSection
  @State private var draft = ""
  @State private var original: SongSection?
  @FocusState private var renaming: Bool

  private var progression: String {
    let all = s.chart.project.romanProgression(in: section)
    return all.prefix(8).joined(separator: " – ") + (all.count > 8 ? " …" : "")
  }

  var body: some View {
    let color = Color.section(section, in: s.chart.project)
    HStack(spacing: 10) {
      Rectangle().fill(color).frame(width: 4, height: 17)
      TextField("Section", text: $draft)
        .font(.system(size: 15, weight: .bold)).foregroundStyle(color)
        .textFieldStyle(.plain).frame(width: 116).focused($renaming)
        .onChange(of: section.label, initial: true) { if !renaming { draft = section.label } }
        .onSubmit {
          if let original { s.renameSection(original, to: draft) }
          renaming = false
        }
        .onExitCommand { renaming = false }
        .onChange(of: renaming) {
          original = renaming ? section : nil
          if !renaming { draft = section.label }
        }
        .accessibilityLabel("Section name")
        .tip("Section name", "Type to rename. Return saves.")
      Rectangle().fill(color.opacity(0.32)).frame(height: 1)
      Text(progression).font(.callout).foregroundStyle(Color.ink).lineLimit(1)
        .truncationMode(.tail)
        .tip("Progression", progression)
    }.padding(.top, 12).padding(.bottom, 4)
  }
}
