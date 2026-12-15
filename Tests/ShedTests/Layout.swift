import Foundation
import ShedCore
import Testing

@testable import ShedApp

/// Bars of two chords each, every eighth one opening a section.
private func bars(_ count: Int, labels: [String] = ["E♭sus4", "B♭m7"]) -> [ChartBar] {
  (0..<count).map { i in
    let start = SourceFrame(i * 1000)
    var bar = ChartBar(
      number: i + 1,
      spans: labels.enumerated().map { j, label in
        ChartBar.Span(
          start: start + SourceFrame(j * 1000 / labels.count),
          end: start + SourceFrame((j + 1) * 1000 / labels.count), duration: 4 / labels.count,
          label: label)
      })
    if i % 8 == 0 { bar.section = SongSection(startFrame: start, endFrame: start + 8000, label: "A") }
    return bar
  }
}

@Test func chartRowsHoldFewerBarsRatherThanShrinkTheChords() {
  let chart = bars(32)
  var previous = Int.max
  for step in ChartSize.scales.indices {
    let fit = ChartFit(width: 1000, scale: ChartSize.scale(step), bars: chart)
    #expect(fit.barsPerRow <= previous)
    previous = fit.barsPerRow
    // Each bar is wide enough for its chords at the chosen size.
    let room = (1000 - PianoRoll.gutter - 12) / CGFloat(fit.barsPerRow)
    #expect(fit.barsPerRow == 1 || room >= ChartFit.need(chart, size: fit.size))
  }
  #expect(ChartFit(width: 1000, scale: 1, bars: chart).barsPerRow == 8)
  #expect(ChartFit(width: 1000, scale: 2, bars: chart).barsPerRow <= 4)
  #expect(ChartFit(width: 2400, scale: 0.75, bars: chart).barsPerRow == 16)
  #expect(ChartFit(width: 400, scale: 2, bars: chart).barsPerRow == 1)
  // A crowded bar asks for more room than a simple one.
  let crowded = bars(8, labels: ["E♭sus4", "B♭m7", "A♭maj7", "Fm7"])
  #expect(ChartFit.need(crowded, size: 16) > ChartFit.need(chart, size: 16))
}

@Test func chartRowsKeepSectionsAndPhrasesTogether() {
  let lines = ChartLine.lines(bars(24), perLine: 4)
  #expect(lines.count == 6)
  for n in ChartFit.counts {
    let rows = ChartFit(size: 16, barsPerRow: n).rows(lines)
    #expect(rows.flatMap(\.bars).map(\.number) == Array(1...24))
    #expect(rows.allSatisfy { $0.bars.count <= n })
    // A section always starts a row; with rows of eight or more each section is one row.
    #expect(rows.filter { $0.section != nil }.count == 3)
    if n >= 8 { #expect(rows.count == 3) }
    if n < 4 { #expect(rows.count == 24 / n) }
  }
}

@Test func chartSizeStepsStayInRangeAndPersist() throws {
  let defaults = try #require(UserDefaults(suiteName: "layout-test-\(UUID().uuidString)"))
  for _ in 0..<20 { ChartSize.change(by: 1, defaults: defaults) }
  #expect(defaults.integer(forKey: LayoutPreference.chartSize) == ChartSize.scales.count - 1)
  for _ in 0..<20 { ChartSize.change(by: -1, defaults: defaults) }
  #expect(defaults.integer(forKey: LayoutPreference.chartSize) == 0)
  ChartSize.reset(defaults: defaults)
  #expect(defaults.object(forKey: LayoutPreference.chartSize) == nil)
  #expect(ChartSize.scale(ChartSize.standard) == 1)
}

@Test @MainActor func savedSplitsStaySaneInASmallWindow() {
  // A waveform dragged to most of a tall window still leaves the chart its room.
  let tall = Deck.waveHeight(900, share: 0.9)
  #expect(tall == 780)
  #expect(Deck.waveHeight(200, share: 0.9) == 80)
  #expect(Deck.waveHeight(900, share: 0.01) == 56)
  #expect(Deck.waveHeight(400, share: 0) == 100)
  #expect(Deck.waveHeight(1000, share: 0) == 164)
  // An equalizer dragged tall shrinks back to fit a short window.
  #expect(Deck.equalizerHeight(600, short: false, window: 1300, detailed: true) == 600)
  #expect(Deck.equalizerHeight(600, short: true, window: 660, detailed: true) == 220)
  #expect(Deck.equalizerHeight(600, short: true, window: 600, detailed: true) == 160)
  #expect(Deck.equalizerHeight(0, short: true, window: 660, detailed: false) == 150)
  #expect(Deck.equalizerHeight(20, short: true, window: 660, detailed: false) == 110)
}
