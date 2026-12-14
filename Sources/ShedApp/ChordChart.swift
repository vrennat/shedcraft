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
      }
      if s.p.chords.isEmpty {
        Button("Analyze Chords & Sections") { s.analyze() }
          .disabled(s.job != nil).frame(maxHeight: .infinity)
      } else {
        ChartBody(s: s, rows: ChartRow.rows(s.p))
      }
    }.padding(.top, 8)
      .onDisappear { s.editingChord = nil }
  }
}

private struct ChartBody: View {
  let s: Session
  let rows: [ChartRow]

  @ViewBuilder private func content(_ cell: ChartScore.Cell) -> some View {
    if let chord = cell.chord {
      if let target = s.editingChord?.position, cell.start <= target,
        target < cell.end
      {
        // Keep the editor usable even over a very short slice of a beat.
        SymbolField(s: s, target: target).frame(minWidth: 84, maxWidth: .infinity).zIndex(1)
      } else {
        let active = cell.start <= s.frame && s.frame < cell.end
        Button {
          s.beginChordEdit(at: cell.start)
        } label: {
          Text(s.p.chordLabel(chord)).font(.system(size: 16, weight: .semibold))
            .lineLimit(1).minimumScaleFactor(0.65).frame(maxWidth: .infinity)
            .frame(height: 30).contentShape(Rectangle())
        }.buttonStyle(.plain)
          .background(
            active ? Color.accentColor.opacity(0.32) : Color.secondary.opacity(0.09),
            in: .rect(cornerRadius: 5)
          )
          .overlay(
            RoundedRectangle(cornerRadius: 5)
              .stroke(active ? Color.accentColor : .clear, lineWidth: 2)
          )
          .accessibilityLabel("Edit chord \(s.p.chordLabel(chord))")
          .accessibilityValue(active ? "At playhead" : "")
          .help("Edit concert chord · Return to save · Esc to cancel")
      }
    } else {
      Text("–").frame(maxWidth: .infinity)
    }
  }

  var body: some View {
    let cursor = s.editingChord?.position ?? s.frame
    let current = rows.first { $0.contains(cursor) }?.id
    ScrollViewReader { reader in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 4) {
          ForEach(rows) { row in
            VStack(alignment: .leading, spacing: 3) {
              if let section = row.section { SectionHeading(s: s, section: section) }
              HStack(spacing: 4) {
                Text(row.bar == 0 ? "In" : String(row.bar))
                  .monospacedDigit().foregroundStyle(.secondary).frame(width: 36)
                GeometryReader { proxy in
                  HStack(spacing: 4) {
                    ForEach(row.layout(in: proxy.size.width, spacing: 4), id: \.cell.start) { item in
                      content(item.cell).frame(width: item.width)
                    }
                  }
                }.frame(height: 30)
              }
            }.id(row.id)
          }
        }.padding(3)
      }
      .onChange(of: current, initial: true) { _, id in
        if let id { reader.scrollTo(id, anchor: .center) }
      }
      .onChange(of: s.editingChord?.position) { _, frame in
        if frame != nil, let current { reader.scrollTo(current, anchor: .center) }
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
      .help("Enter a Concert symbol such as Ebm7, C/E or N.C.")
  }
}

private struct SectionHeading: View {
  let s: Session
  let section: SongSection
  @State private var draft = ""
  @State private var original: SongSection?
  @FocusState private var renaming: Bool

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
        .help("Rename section · Return to save")
      ScrollView(.horizontal) {
        Text(s.p.romanProgression(in: section).joined(separator: " – "))
          .foregroundStyle(.secondary).fixedSize()
      }
    }.padding(.top, 5)
  }
}
