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

  func layout(in width: CGFloat, spacing: CGFloat = 0) -> [(cell: ChartScore.Cell, width: CGFloat)] {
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

struct ChordChart: View {
  let s: Session
  var body: some View {
    VStack(spacing: 6) {
      HStack {
        Text("Chord Chart").font(.headline)
        Spacer()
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
            s.p.keys.first.map {
              "Key  " + ChordSymbol.name($0.tonicPitchClass + s.p.semitones)
                + ($0.isMinor ? " minor" : " major")
            } ?? "Set key")
        }.fixedSize()
        Picker("Notation", selection: s.binding(\.chordDisplayMode)) {
          ForEach(ChordDisplayMode.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
        }.labelsHidden().pickerStyle(.segmented).frame(width: 260)
          .tip("Notation", "Show chords as letters, Roman numerals or Nashville numbers.")
      }
      if s.p.chords.isEmpty {
        Button("Analyze Chords & Sections") { s.analyze() }
          .disabled(s.job != nil).frame(maxHeight: .infinity)
      } else {
        ChartBody(s: s, bars: ChartBar.bars(s.p))
      }
    }.padding(.top, 8)
      .onDisappear { s.editingChord = nil }
  }
}

private struct ChartBody: View {
  let s: Session
  let bars: [ChartBar]

  var body: some View {
    GeometryReader { geo in
      let lines = ChartLine.lines(bars, perLine: geo.size.width >= 560 ? 4 : 2)
      let perLine = geo.size.width >= 560 ? 4 : 2
      let cursor = s.editingChord?.position ?? s.frame
      let current = lines.first { $0.contains(cursor) }?.id
      ScrollViewReader { reader in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 6) {
            ForEach(lines) { line in
              VStack(alignment: .leading, spacing: 4) {
                if let section = line.section { SectionHeading(s: s, section: section) }
                HStack(spacing: 6) {
                  ForEach(line.bars) { bar in
                    BarBox(s: s, bar: bar, playhead: bar.contains(s.frame) ? s.frame : nil)
                  }
                  // Short lines keep the same bar width as full ones.
                  ForEach(line.bars.count..<max(line.bars.count, perLine), id: \.self) { _ in
                    Color.clear.frame(maxWidth: .infinity)
                  }
                }
              }.id(line.id)
            }
          }.padding(3)
        }
        .onChange(of: current, initial: true) { _, id in
          if let id { withAnimation(.easeInOut(duration: 0.25)) { reader.scrollTo(id, anchor: .center) } }
        }
        .onChange(of: s.editingChord?.position) { _, frame in
          if frame != nil, let current { reader.scrollTo(current, anchor: .center) }
        }
      }
    }
  }
}

private struct BarBox: View {
  let s: Session
  let bar: ChartBar
  let playhead: SourceFrame?

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 7)
    VStack(alignment: .leading, spacing: 0) {
      Button {
        s.seek(bar.id)
      } label: {
        Text(bar.number == 0 ? "Pickup" : String(bar.number))
          .font(.caption2.monospacedDigit())
          .foregroundStyle(playhead == nil ? .secondary : Color.accentColor)
          .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Go to bar \(bar.number)")
      .tip("Bar \(bar.number)", "Click to play from here.")
      GeometryReader { geo in
        let total = CGFloat(bar.spans.reduce(0) { $0 + $1.duration })
        HStack(spacing: 0) {
          ForEach(bar.spans) { span in
            chord(span).frame(width: geo.size.width * CGFloat(span.duration) / max(1, total))
          }
        }
      }.frame(height: 34)
    }
    .padding(.horizontal, 5).padding(.top, 3).padding(.bottom, 4)
    .frame(maxWidth: .infinity)
    .background(Color.primary.opacity(playhead == nil ? 0.05 : 0.1), in: shape)
    .overlay(alignment: .leading) {
      if let playhead {
        GeometryReader { geo in
          Rectangle().fill(Color.accentColor).frame(width: 2)
            .offset(x: (geo.size.width - 2) * bar.progress(at: playhead))
        }.allowsHitTesting(false)
      }
    }
    .clipShape(shape)
    .overlay(shape.stroke(playhead == nil ? Color.primary.opacity(0.1) : .accentColor))
  }

  @ViewBuilder private func chord(_ span: ChartBar.Span) -> some View {
    if let target = s.editingChord?.position, span.start <= target, target < span.end {
      // Keep the editor usable even over a very short slice of a beat.
      SymbolField(s: s, target: target).frame(minWidth: 72).zIndex(1)
    } else if let label = span.label {
      let active = playhead.map { span.start <= $0 && $0 < span.end } ?? false
      let parts = splitChord(label)
      Button {
        s.beginChordEdit(at: span.start)
      } label: {
        (Text(parts.root).font(.system(size: 19, weight: .semibold))
          + Text(parts.rest).font(.system(size: 13, weight: .medium)))
          .lineLimit(1).minimumScaleFactor(0.5)
          .foregroundStyle(span.repeats && !active ? .secondary : .primary)
          .padding(.horizontal, 3)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
          .background(
            active ? Color.accentColor.opacity(0.3) : .clear, in: .rect(cornerRadius: 4)
          )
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
    let all = s.p.romanProgression(in: section)
    return all.prefix(8).joined(separator: " – ") + (all.count > 8 ? " …" : "")
  }

  var body: some View {
    HStack {
      TextField("Section", text: $draft)
        .font(.headline).textFieldStyle(.plain).frame(width: 115).focused($renaming)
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
      Text(progression).font(.callout).foregroundStyle(.secondary).lineLimit(1)
        .truncationMode(.tail)
        .tip("Progression", progression)
      Spacer(minLength: 0)
    }.padding(.top, 5)
  }
}
