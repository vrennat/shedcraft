import Foundation
import PDFKit
import ShedCore
import Testing

@testable import ShedApp

@Test @MainActor func sectionCutInsideHeldChord() throws {
  let source = try AudioSourceRef(
    url: URL(fileURLWithPath: #filePath), hash: String(repeating: "a", count: 64),
    rate: 48000, frames: 384000, tuning: 0)
  var p = Project(source)
  p.sections = [
    SongSection(startFrame: 0, endFrame: 192000, label: "Verse"),
    SongSection(startFrame: 192000, endFrame: 384000, label: "Chorus"),
  ]
  p.chords = [
    ChordEvent(startFrame: 0, endFrame: 96000, rootPitchClass: 0, quality: "maj"),
    ChordEvent(startFrame: 96000, endFrame: 120000, rootPitchClass: 7, quality: "7"),
    ChordEvent(startFrame: 120000, endFrame: 384000, rootPitchClass: 5, quality: "maj"),
  ]
  p.setKey(tonic: 0, minor: false)
  p.loop = true
  p.a = p.sections[1].startFrame
  let cut: Int64 = 119999
  let chart = ChartState(p, frame: cut)
  let id = p.sections[1].id
  #expect(chart.progressions[id] == nil)

  // A free edit leaves just the last frame of G7 in the new section.
  p.moveSectionStart(id: id, to: cut)
  p.renameSection(id: id, to: "Hook")
  try p.validate()
  chart.update(p, frame: cut)
  #expect(chart.loop == cut..<source.frameCount)
  #expect(chart.progressions[id]?.labels == ["G7", "F"])
  #expect(chart.lines.compactMap(\.section) == p.sections)
  #expect(chart.line == cut && chart.span == cut && chart.bar == cut)
  chart.follow(cut - 1)
  #expect(chart.line == 0 && chart.bar == 96000)
  let bars = chart.lines.flatMap(\.bars)
  let hook = try #require(bars.first { $0.id == cut })
  #expect(hook.number == 2 && hook.spans.first?.duration == 1)
  #expect(ChartFit(width: 1000, scale: 1, bars: bars).barsPerRow >= 2)
  #expect(hook.span(at: 0.05).label == "G7")
  #expect(hook.span(at: hook.progress(at: 120000)).label == "F")

  let rows = ChartRow.rows(p)
  #expect(rows.compactMap(\.section) == p.sections)
  let row = try #require(rows.first { $0.section?.id == id })
  #expect(row.bar == 2 && row.cells[0].start == cut)
  let widths = row.layout(in: 472).map(\.width)
  #expect(widths[0] >= 25 && abs(widths.reduce(0, +) - 472) < 0.001)
  let pdf = try #require(PDFDocument(data: ChartPrintView(p).pdf()))
  #expect(pdf.string?.contains("Hook") == true)
  let score = ChartScore(p)
  #expect(score.bars[1].cells.map(\.duration) == [959, 1, 960, 960, 960])
  let xml = String(decoding: try score.musicXML(), as: UTF8.self)
  #expect(xml.contains("<duration>959</duration></note>\n<direction><direction-type><rehearsal>Hook"))
  let marker = Data([0xff, 0x06, 4]) + Data("Hook".utf8)
  #expect(try score.midi().range(of: marker) != nil)

  p.deleteSection(id: id)
  chart.update(p, frame: cut)
  #expect(chart.progressions[id] == nil)
  #expect(chart.lines.compactMap(\.section) == p.sections)
  #expect(chart.line == 0 && chart.bar == 96000)
  #expect(ChartRow.rows(p).compactMap(\.section) == p.sections)
  #expect(try ChartScore(p).midi().range(of: marker) == nil)
}
