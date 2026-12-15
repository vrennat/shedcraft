import Foundation

/// A read-only projection shared by the chart, print view and notation writers.
/// Cut at edits too, since a new grid can put an old edit inside a beat.
public struct ChartScore: Sendable {
  public struct Cell: Sendable {
    public let start, end: SourceFrame
    public let chord: ChordEvent?
    public let section: SongSection?
    public let keyChange: KeySegment?
    let tick: Int
    /// Musical duration in ticks, independent of the local tempo.
    public let duration: Int
    let tempo: Int?
  }
  public struct Bar: Sendable {
    public let number: Int
    public fileprivate(set) var cells: [Cell] = []
  }
  public let project: Project
  public let meter: Meter
  public let bars: [Bar]
  static let ppq = 960

  public init(_ project: Project) {
    self.project = project
    let grid = project.resolvedGrid
    meter = grid.meter
    let width = Self.ppq * 4 / grid.meter.denominator
    let source = project.primarySource
    var cuts = Set(project.sections.map(\.startFrame))
    let keyStarts = Dictionary(uniqueKeysWithValues: project.keys.map { ($0.startFrame, $0) })
    cuts.formUnion(keyStarts.keys)
    cuts.formUnion(project.keys.map(\.endFrame))
    for c in project.chords {
      cuts.insert(c.startFrame)
      cuts.insert(c.endFrame)
    }
    let boundaries = cuts.sorted()
    var anchors = grid.beats.map(\.sourceFrame)
    if anchors.first != 0 { anchors.insert(0, at: 0) }
    anchors.append(source.frameCount)

    var bars = [Bar]()
    var tick = 0
    var cut = 0
    var chord = 0
    var section = 0
    for (a, b) in zip(anchors, anchors.dropFirst()) {
      let beat = grid.index(at: a).map { grid.beats[$0] }
      if bars.isEmpty || beat?.isDownbeat == true {
        bars.append(Bar(number: beat?.barNumber ?? 0))
      }
      let first = cut
      while cut < boundaries.count && boundaries[cut] < b { cut += 1 }
      let internalCuts = boundaries[first..<cut].drop(while: { $0 <= a })
      // The lead-in and tail have no enclosing pair of anchors. Use the
      // adjacent pulse length there. Keep MIDI tempo within its 24-bit field.
      let frames = Double(b - a)
      let micros = frames * 1e6 / source.sampleRate
      var pulse = frames
      if beat == nil || b == source.frameCount {
        let pair = beat == nil ? grid.beats.prefix(2) : grid.beats.suffix(2)
        pulse =
          pair.count == 2
          ? Double(pair.last!.sourceFrame - pair.first!.sourceFrame)
          : source.sampleRate * 60 / project.bpm
      }
      let ticks = max(
        internalCuts.count + 1, Int((frames / pulse * Double(width)).rounded()),
        Int(ceil(micros * Double(Self.ppq) / 0xffffff)))
      let tempo = max(1, Int((micros * Double(Self.ppq) / Double(ticks)).rounded()))
      var start = a
      var offset = 0
      for (i, end) in (Array(internalCuts) + [b]).enumerated() {
        let ideal = Int((Double(end - a) / frames * Double(ticks)).rounded())
        let next = max(offset + 1, min(ideal, ticks - (internalCuts.count - i)))
        while chord < project.chords.count && project.chords[chord].endFrame <= start { chord += 1 }
        let event =
          chord < project.chords.count && project.chords[chord].startFrame <= start
          ? project.chords[chord] : nil
        var mark: SongSection?
        if section < project.sections.count && project.sections[section].startFrame == start {
          mark = project.sections[section]
          section += 1
        }
        bars[bars.count - 1].cells.append(
          Cell(
            start: start, end: end, chord: event, section: mark,
            keyChange: keyStarts[start], tick: tick + offset,
            duration: next - offset, tempo: offset == 0 ? tempo : nil))
        start = end
        offset = next
      }
      tick += ticks
    }
    self.bars = bars
  }
}
