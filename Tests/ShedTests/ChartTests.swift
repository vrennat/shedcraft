import AppKit
import AudioToolbox
import PDFKit
import ShedAudio
import ShedCore
import Testing

@testable import ShedApp

private func example(_ dir: URL) async throws -> Project {
  var p = try await makeProject(dir, fixture(3))
  p.primarySource.name = "A & B <song>"
  p.semitones = -2
  p.chordDisplayMode = .roman
  p.speedRatio = 0.5
  p.beatGrid = try BeatGrid.detected(
    [12000, 36000, 60000, 84000, 108000, 120000, 132000], downbeats: [12000, 108000],
    generator: "test", source: p.primarySource)
  p.setKey(tonic: 5, minor: true)
  p.sections = [
    SongSection(startFrame: 0, endFrame: 108000, label: "A & <B>"),
    SongSection(startFrame: 108000, endFrame: 144000, label: "Café"),
  ]
  p.chords = [
    ChordEvent(startFrame: 0, endFrame: 12000, rootPitchClass: nil, quality: ""),
    ChordEvent(
      startFrame: 12000, endFrame: 48000, rootPitchClass: 5, quality: "m7",
      bassPitchClass: 0),
    ChordEvent(startFrame: 48000, endFrame: 108000, rootPitchClass: 0, quality: "7"),
    ChordEvent(startFrame: 108000, endFrame: 144000, rootPitchClass: 5, quality: "m"),
  ]
  try p.validate()
  return p
}

func validateXML(_ data: Data, in dir: URL) throws -> Int32 {
  let xml = dir.appendingPathComponent("chart.musicxml")
  try data.write(to: xml)
  let schema = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Fixtures/musicxml/musicxml.xsd")
  let task = Process()
  task.executableURL = URL(fileURLWithPath: "/usr/bin/xmllint")
  task.arguments = ["--nonet", "--noout", "--schema", schema.path, xml.path]
  try task.run()
  task.waitUntilExit()
  return task.terminationStatus
}

@Test func chartXML() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await example(dir)
  let data = try ChartScore(p).musicXML()
  let xml = String(decoding: data, as: UTF8.self)
  #expect(xml.contains("<rehearsal>A &amp; &lt;B&gt;</rehearsal>"))
  #expect(xml.contains("<rehearsal>Café</rehearsal>"))
  #expect(xml.contains("<root-step>E</root-step><root-alter>-1</root-alter>"))
  #expect(xml.contains("<bass-step>B</bass-step><bass-alter>-1</bass-alter>"))
  #expect(xml.contains("<kind>minor-seventh</kind>"))
  #expect(xml.contains("<duration>480</duration>"))
  #expect(xml.components(separatedBy: "<measure ").count == 4)
  #expect(try validateXML(data, in: dir) == 0)
  let invalid = xml.replacingOccurrences(of: "minor-seventh", with: "invalid-quality")
  #expect(try validateXML(Data(invalid.utf8), in: dir) != 0)

  let kinds = ["maj", "m", "7", "m7", "maj7", "dim", "dim7", "m7b5", "aug", "sus2", "sus4"]
  p.beatGrid = nil
  p.chords = kinds.enumerated().map { i, quality in
    ChordEvent(
      startFrame: Int64(i * 12000), endFrame: Int64((i + 1) * 12000),
      rootPitchClass: i, quality: quality)
  }
  #expect(try validateXML(ChartScore(p).musicXML(), in: dir) == 0)
}

@Test func chartMIDI() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await example(dir)
  let data = try ChartScore(p).midi()
  #expect(data.range(of: Data([0xff, 6, 7]) + Data("A & <B>".utf8)) != nil)
  #expect(data.range(of: Data([0xff, 6, 5]) + Data("Café".utf8)) != nil)
  #expect(data.range(of: Data([0x90, 63, 80])) != nil)
  #expect(data.range(of: Data([0x90, 58, 80])) != nil)
  var handle: MusicSequence?
  try #require(NewMusicSequence(&handle) == noErr)
  let sequence = try #require(handle)
  defer { DisposeMusicSequence(sequence) }
  try #require(MusicSequenceFileLoadData(sequence, data as CFData, .midiType, []) == noErr)
  for (beat, second) in [(0.5, 0.25), (2.0, 1.0), (4.5, 2.25), (7.5, 3.0)] {
    var time = 0.0
    #expect(MusicSequenceGetSecondsForBeats(sequence, beat, &time) == noErr)
    #expect(abs(time - second) < 0.00001)
  }
  p.beatGrid?.setMeter(Meter(6, 8))
  let compound = try ChartScore(p).midi()
  #expect(compound.range(of: Data([0xff, 0x58, 4, 6, 3, 24, 8])) != nil)
  var secondHandle: MusicSequence?
  try #require(NewMusicSequence(&secondHandle) == noErr)
  let sixEight = try #require(secondHandle)
  defer { DisposeMusicSequence(sixEight) }
  try #require(MusicSequenceFileLoadData(sixEight, compound as CFData, .midiType, []) == noErr)
  var end = 0.0
  #expect(MusicSequenceGetSecondsForBeats(sixEight, 3.75, &end) == noErr)
  #expect(abs(end - 3) < 0.00001)
}

@Test(arguments: [6000, 4000] as [SourceFrame])
func midiMeasureBoundaries(lead: SourceFrame) async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await example(dir)
  // A half or a third of a beat, then 4/4, 3/4 and 4/4 again.
  p.beatGrid = try BeatGrid.detected(
    Array(stride(from: lead, to: 144000, by: 12000)),
    downbeats: [lead, lead + 48000, lead + 84000, lead + 132000],
    generator: "test", source: p.primarySource)
  let data = try ChartScore(p).midi()
  if lead == 6000 {
    #expect(data.range(of: Data([0xff, 0x58, 4, 1, 3, 24, 8])) != nil)
  }
  #expect(data.range(of: Data([0xff, 0x58, 4, 3, 2, 24, 8])) != nil)
  var handle: MusicSequence?
  try #require(NewMusicSequence(&handle) == noErr)
  let sequence = try #require(handle)
  defer { DisposeMusicSequence(sequence) }
  try #require(MusicSequenceFileLoadData(sequence, data as CFData, .midiType, []) == noErr)
  for (i, offset) in [0.0, 4, 7, 11].enumerated() {
    var beat = 0.0
    let seconds = Double(lead) / 48000 + offset / 4
    try #require(MusicSequenceGetBeatsForSeconds(sequence, seconds, &beat) == noErr)
    beat = (beat * 960).rounded() / 960
    var position = CABarBeatTime()
    try #require(MusicSequenceBeatsToBarBeatTime(sequence, beat, 960, &position) == noErr)
    #expect(position.bar == i + 2)
    #expect(position.beat == 1 && position.subbeat == 0)
  }
}

@Test @MainActor func partialBeatSpacing() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await example(dir)
  p.chordDisplayMode = .concert
  p.semitones = 0
  // The last two beats differ in elapsed time but get the same musical width.
  p.beatGrid = try BeatGrid.detected(
    [12000, 36000, 60000, 72000, 108000, 120000, 132000], downbeats: [12000, 108000],
    generator: "test", source: p.primarySource)
  let row = try #require(ChartRow.rows(p).first { $0.bar == 1 })
  let screen = row.layout(in: 416, spacing: 4)
  #expect(screen.map(\.width) == [100, 50, 50, 100, 100])
  let pdf = try #require(PDFDocument(data: ChartPrintView(p).pdf()))
  let page = try #require(pdf.page(at: 0))
  let chord = try #require(pdf.findString("C7", withOptions: []).first)
  // The first C7 starts one and a half beats into a four-beat bar.
  #expect(abs(chord.bounds(for: page).minX - (44 + 472 * 1.5 / 4)) < 1)
}

@Test @MainActor func chartPDF() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await example(dir)
  p.beatGrid = nil
  p.bpm = 400
  p.semitones = 0
  p.chordDisplayMode = .concert
  var grid = p.resolvedGrid
  grid.setMeter(Meter(2, 4))
  p.beatGrid = grid
  let single = try #require(PDFDocument(data: ChartPrintView(p).pdf()))
  #expect(single.pageCount == 1)
  #expect(single.string?.contains("Fm7/C") == true)
  p.primarySource.frameCount = 48_000 * 24
  p.sections[1].endFrame = p.primarySource.frameCount
  p.sections[1].label = "Last"
  p.sections[0].endFrame = p.primarySource.frameCount - 48_000
  p.sections[1].startFrame = p.sections[0].endFrame
  p.chords[3].endFrame = p.primarySource.frameCount
  p.beatGrid = nil
  let view = ChartPrintView(p)
  let multi = try #require(PDFDocument(data: view.pdf()))
  try #require(multi.pageCount == view.pages && view.pages > 1)
  #expect(multi.page(at: 0)?.string?.contains("Fm7/C") == true)
  #expect(multi.page(at: view.pages - 1)?.string?.contains("Last") == true)
}

private final class ChartPlayer: Transport {
  var renderFailed = false
  var sent = [Int32]()
  func poll(at time: Double) -> Position? { nil }
  func send(_ p: Project, audio: StemAudio, tone: Bool, frame: Int64, playing: Int32) -> Bool {
    sent.append(playing)
    return true
  }
}

@Test @MainActor func sectionGridEdits() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var project = try await example(dir)
  project.renameSection(id: project.sections[1].id, to: "Verse")
  let file = dir.appendingPathComponent("test.wav")
  let s = Session(
    try await Track.open(file), url: file, player: ChartPlayer(),
    recovery: RecoverySnapshot(in: dir))
  defer { s.close() }
  s.undo.groupsByEvent = false
  s.undo.beginUndoGrouping()
  s.edit { $0 = project }
  s.undo.endUndoGrouping()

  func check(_ boundary: SourceFrame) {
    var expected = project.sections
    expected[0].endFrame = boundary
    expected[1].startFrame = boundary
    #expect(s.p.sections == expected)
    #expect(s.p.chords == project.chords)
    #expect(ChartRow.rows(s.p).compactMap(\.section) == expected)
    s.undo.undo()
    #expect(s.p == project)
  }
  s.undo.beginUndoGrouping()
  s.lockBar(2, at: 103200)
  s.undo.endUndoGrouping()
  check(103200)
  s.undo.beginUndoGrouping()
  s.setMeter(Meter(3, 4))
  s.undo.endUndoGrouping()
  check(84000)
  s.undo.beginUndoGrouping()
  s.setTempo(120, barOne: 0)
  s.undo.endUndoGrouping()
  check(96000)
}

@Test func sectionGridReplacement() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await example(dir)
  p.beatGrid = nil
  try p.useManualTempo(120, barOne: 4000)
  #expect(p.sections.map(\.startFrame) == [0, 100000])
  let grid = try BeatGrid.detected(
    [0, 20000, 40000, 60000, 80000, 100000], downbeats: [0, 80000],
    generator: "test", source: p.primarySource)
  try p.replaceGrid(grid)
  #expect(p.sections.map(\.startFrame) == [0, 80000])
  #expect(p.sections.map(\.endFrame) == [80000, 144000])
  let before = p
  #expect(throws: Error.self) { try p.useManualTempo(60, barOne: 0) }
  #expect(p == before)
}

@Test func crowdedSectionGrid() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await example(dir)
  p.sections = [
    SongSection(startFrame: 0, endFrame: 60000, label: "Intro"),
    SongSection(startFrame: 60000, endFrame: 108000, label: "Verse"),
    SongSection(startFrame: 108000, endFrame: 144000, label: "Chorus"),
  ]
  let ids = p.sections.map(\.id)
  // Both cuts prefer 64000. The final downbeat leaves too little audio to loop.
  let grid = try BeatGrid.detected(
    [0, 15000, 30000, 47000, 64000, 105000, 143999],
    downbeats: [0, 30000, 64000, 143999], generator: "test", source: p.primarySource)
  try p.replaceGrid(grid)
  #expect(p.sections.map(\.startFrame) == [0, 30000, 64000])
  #expect(p.sections.map(\.endFrame) == [30000, 64000, 144000])
  #expect(p.sections.map(\.id) == ids)
  try p.validate()
}

@Test @MainActor func chartEditor() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let project = try await example(dir)
  let file = dir.appendingPathComponent("test.wav")
  let s = Session(
    try await Track.open(file), url: file, player: ChartPlayer(),
    recovery: RecoverySnapshot(in: dir))
  defer { s.close() }
  s.undo.groupsByEvent = false
  s.undo.beginUndoGrouping()
  s.edit { $0 = project }
  s.undo.endUndoGrouping()
  let rows = ChartRow.rows(s.p)
  #expect(rows.map(\.bar) == [0, 1, 2])
  #expect(rows.filter { $0.contains(108000) }.map(\.bar) == [2])
  #expect(rows[1].cells.map(\.start) == [12000, 36000, 48000, 60000, 84000])
  s.beginChordEdit(at: 36000)
  #expect(s.chartVisible && s.editingChord?.position == 36000)
  s.editingChord?.text = "?"
  #expect(!s.commitChord())
  s.undo.beginUndoGrouping()
  s.editingChord?.text = "C/G"
  #expect(s.commitChord())
  s.undo.endUndoGrouping()
  #expect(s.p.chords[1].rootPitchClass == 2 && s.p.chords[1].bassPitchClass == 9)
  #expect(!s.commitChord())
  s.undo.undo()
  #expect(s.p == project)
  s.beginChordEdit(at: 36000)
  s.undo.beginUndoGrouping()
  s.perform(.up)
  #expect(s.commitChord())
  s.undo.endUndoGrouping()
  #expect(s.p.chords[1].rootPitchClass == 5)
  s.undo.undo()
  // Transposing is a practice setting, so undo leaves it where it was put.
  s.edit { $0.semitones = project.semitones }
  s.beginChordEdit(at: 36000)
  s.editingChord?.text = "Ab"
  s.undo.beginUndoGrouping()
  s.edit { $0.chords[1].id = UUID() }
  #expect(s.editingChord?.text == "Ab")
  #expect(s.commitChord())
  #expect(s.p.chords[1].rootPitchClass == 10)
  s.undo.endUndoGrouping()
  s.undo.undo()
  s.beginChordEdit(at: 36000)
  s.undo.beginUndoGrouping()
  s.edit { $0.chords[1].endFrame -= 1 }
  #expect(!s.commitChord())
  #expect(!s.p.chords[1].isUserEdited)
  s.undo.endUndoGrouping()
  s.undo.undo()
  let heading = s.p.sections[0]
  s.undo.beginUndoGrouping()
  s.edit {
    $0.sections[0].id = UUID()
    $0.sections[0].endFrame = 84000
    $0.sections[1].startFrame = 84000
  }
  s.renameSection(heading, to: "Verse")
  #expect(s.p.sections[0].label == heading.label)
  s.renameSection(s.p.sections[0], to: "Intro")
  #expect(s.p.sections[0].label == "Intro" && s.p.sections[0].isUserEdited)
  s.undo.endUndoGrouping()
  s.undo.undo()
  let page = TimeWindow(start: 72000, span: s.length / 2)
  let moved = page.position(page.x(103200, 900), 900)
  s.undo.beginUndoGrouping()
  s.lockBar(2, at: moved)
  s.undo.endUndoGrouping()
  #expect(s.timing.beats[4].sourceFrame == 103200 && s.timing.beats[4].isUserLocked)
  s.undo.undo()
  #expect(s.p == project)
}

@Test @MainActor func rollKeyboardAndVoiceOver() async throws {
  _ = NSApplication.shared
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appendingPathComponent("input.wav")
  try fixture().write(file)
  let session = Session(
    try await Track.open(file), url: file, player: ChartPlayer(),
    recovery: RecoverySnapshot(in: dir))
  let window = PracticeWindow(
    contentRect: NSRect(x: 0, y: 0, width: 720, height: 250),
    styleMask: .titled, backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.session = session
  defer {
    window.close()
    session.close()
  }
  func key(_ letter: String, repeatKey: Bool = false) throws {
    let event = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: letter,
        charactersIgnoringModifiers: letter, isARepeat: repeatKey, keyCode: letter == "p" ? 35 : 8))
    window.sendEvent(event)
  }
  try key("p")
  try key("p", repeatKey: true)
  #expect(session.rollVisible && !session.chartVisible)
  try key("c")
  #expect(!session.rollVisible && session.chartVisible)
  let field = NSTextView(frame: window.frame)
  window.contentView = field
  try #require(window.makeFirstResponder(field))
  try key("p")
  #expect(!session.rollVisible)
  try key("z")
  #expect(session.timeline.previous == nil)
  #expect(session.timeline.visible.span < session.length)
  let view = TimelineInputView(session, .roll)
  #expect(view.accessibilityLabel() == "Piano roll")
  #expect(view.accessibilityCustomActions()?.count == 2)
  #expect(view.accessibilityValue() as? String == "0 notes. ")
}

@Test @MainActor func closingStopsPlayback() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  _ = try await makeProject(dir, fixture())
  let file = dir.appendingPathComponent("test.wav")
  let player = ChartPlayer()
  let s = Session(
    try await Track.open(file), url: file, player: player,
    recovery: RecoverySnapshot(in: dir))
  s.perform(.play)
  #expect(s.playing && player.sent.last == 1)
  s.close()
  #expect(!s.playing && player.sent.last == 0)
}

@Test func chartBarsMergeHeldChordsIntoLines() async throws {
  #expect(splitChord("Bbm7").root == "Bb" && splitChord("Bbm7").rest == "m7")
  #expect(splitChord("IVmaj7").root == "IV" && splitChord("IVmaj7").rest == "maj7")
  #expect(splitChord("b7").root == "b7" && splitChord("C/E").rest == "/E")

  let span = { (start: SourceFrame, end: SourceFrame, ticks: Int) in
    ChartBar.Span(start: start, end: end, duration: ticks, label: "C")
  }
  let bar = ChartBar(number: 1, spans: [span(0, 100, 3), span(100, 500, 1)])
  #expect(bar.progress(at: 50) == 0.375 && bar.progress(at: 300) == 0.875)
  let bars = (0...9).map {
    ChartBar(number: $0, spans: [span(SourceFrame($0) * 10, SourceFrame($0) * 10 + 10, 1)])
  }
  #expect(ChartLine.lines(bars, perLine: 4).map { $0.bars.map(\.number) }
    == [[0], [1, 2, 3, 4], [5, 6, 7, 8], [9]])
}

@Test func repeatMarkRequiresMatchingRhythmAndHarmony() {
  let first = ChartBar(number: 1, spans: [
    ChartBar.Span(start: 0, end: 100, duration: 2, label: "Db"),
    ChartBar.Span(start: 100, end: 200, duration: 2, label: "Ab"),
  ])
  var second = ChartBar(number: 2, spans: [
    ChartBar.Span(start: 200, end: 305, duration: 2, label: "Db"),
    ChartBar.Span(start: 305, end: 390, duration: 2, label: "Ab"),
  ])
  #expect(second.matches(first))
  second.spans[0].duration = 1
  second.spans[1].duration = 3
  #expect(!second.matches(first))
  second.spans = first.spans
  second.spans[1] = ChartBar.Span(start: 100, end: 200, duration: 2, label: "Ab7")
  #expect(!second.matches(first))
  let gap = ChartBar(number: 3, spans: [
    ChartBar.Span(start: 390, end: 590, duration: 4, label: nil)
  ])
  #expect(!gap.matches(gap))
}

@Test func chordCueFollowsPlaybackOrder() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await example(dir)
  p.chordDisplayMode = .concert
  let pickup = ChordCue(p, at: 11999)
  #expect(pickup.now == "N.C." && pickup.next == "Ebm7/Bb")
  #expect(ChordCue(p, at: 12000).now == "Ebm7/Bb")
  #expect(ChordCue(p, at: 48000).next == "Ebm")
  #expect(ChordCue(p, at: 108000).next == nil)
  p.loop = true
  p.a = 20000
  p.b = 108000
  let wrapped = ChordCue(p, at: 107999)
  #expect(wrapped.now == "Bb7" && wrapped.next == "Ebm7/Bb")
  p.b = 48000
  #expect(ChordCue(p, at: 24000).next == nil)
  p.loop = false
  p.chordDisplayMode = .roman
  #expect(ChordCue(p, at: 48000).now == p.chordLabel(p.chords[2]))
  p.chords[2].endFrame = 98000
  let gap = ChordCue(p, at: 98000)
  #expect(gap.now == nil && gap.next == p.chordLabel(p.chords[3]))
  p.chords.removeAll()
  #expect(ChordCue(p, at: 0).next == nil)
}

@Test func aDoubleClickPicksTheChordUnderThePointer() {
  let bar = ChartBar(
    number: 1,
    spans: [
      .init(start: 0, end: 300, duration: 3, label: "C"),
      .init(start: 300, end: 400, duration: 1, label: "G7"),
    ])
  #expect(bar.span(at: 0).label == "C")
  #expect(bar.span(at: 0.74).label == "C")
  #expect(bar.span(at: 0.76).label == "G7")
  #expect(bar.span(at: 1.2).label == "G7")
}

@Test @MainActor func theOpeningScreenTakesRecordingsAndProjects() {
  for name in ["a.mp3", "a.WAV", "a.mov", "a.shed"] {
    #expect(WelcomeView.opens(URL(fileURLWithPath: "/tmp/" + name)), "\(name)")
  }
  for name in ["a.pdf", "a.txt", "a"] {
    #expect(!WelcomeView.opens(URL(fileURLWithPath: "/tmp/" + name)), "\(name)")
  }
}

@Test @MainActor func chartExtensionInterchange() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await example(dir)
  p.chordDisplayMode = .concert
  p.sections = []
  p.beatGrid = nil
  p.bpm = 160
  let kinds = [
    "major-sixth": "6", "minor-sixth": "m6", "major+9": "add9", "dominant-ninth": "9",
    "major-ninth": "maj9", "minor-ninth": "m9", "suspended-fourth+7": "7sus4", "diminished": "dim",
  ]
  let names = kinds.values.sorted().map { "C" + $0 + "/Gb" }
  p.chords = try names.enumerated().map { i, name in
    var chord = ChordEvent(
      startFrame: Int64(i * 18000), endFrame: Int64((i + 1) * 18000), rootPitchClass: nil, quality: "")
    chord.edit(try #require(ChordSymbol(name)), semitones: p.semitones)
    return chord
  }
  try p.validate()
  let score = ChartScore(p)
  let xml = try score.musicXML()
  #expect(try validateXML(xml, in: dir) == 0)
  let harmonies = try XMLDocument(data: xml).nodes(forXPath: "//harmony")
  let symbols = try harmonies.map { node -> String in
    func value(_ path: String) throws -> String {
      try node.nodes(forXPath: path).first?.stringValue ?? ""
    }
    let degree = try value("degree/degree-value")
    if !degree.isEmpty {
      #expect(try value("degree/degree-type") == "add")
      #expect(try value("degree/degree-alter") == "0")
    }
    let kind = try value("kind") + (degree.isEmpty ? "" : "+" + degree)
    let suffix = try #require(kinds[kind])
    #expect(try value("bass/bass-alter") == "-1")
    return try value("root/root-step") + suffix + "/" + value("bass/bass-step") + "b"
  }
  #expect(symbols == names)

  let pdf = try #require(PDFDocument(data: ChartPrintView(p).pdf()))
  let printed = try #require(pdf.string).components(separatedBy: .whitespacesAndNewlines)
  let midi = try score.midi()
  var handle: MusicSequence?
  try #require(NewMusicSequence(&handle) == noErr)
  let sequence = try #require(handle)
  defer { DisposeMusicSequence(sequence) }
  try #require(MusicSequenceFileLoadData(sequence, midi as CFData, .midiType, []) == noErr)
  var output: Unmanaged<CFData>?
  try #require(MusicSequenceFileCreateData(sequence, .midiType, [], 960, &output) == noErr)
  let imported = try #require(output?.takeRetainedValue()) as Data
  for (index, name) in names.enumerated() {
    let prefix = Data([0xff, 1, UInt8(name.utf8.count)])
    let range = try #require(imported.range(of: prefix + Data(name.utf8)))
    let label = String(decoding: imported[range].dropFirst(3), as: UTF8.self)
    for text in [label, symbols[index], try #require(printed.first { $0 == name })] {
      var event = p.chords[index]
      event.edit(try #require(ChordSymbol(text)), semitones: p.semitones)
      #expect(event == p.chords[index])
    }
  }
  #expect(midi.range(of: Data([0x90, 74, 80])) != nil)  // ninth
  #expect(midi.range(of: Data([0x90, 54, 80])) != nil)  // slash bass
}

@Test @MainActor func chartKeySegments() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await example(dir)
  p.setKey(tonic: 0, minor: false)
  p.keys[0].isUserEdited = false
  let original = p.keys[0]
  p.chords = [ChordEvent(startFrame: 0, endFrame: 144000, rootPitchClass: 0, quality: "maj")]
  p.setKey(tonic: 5, minor: false, in: 48000..<108000)
  try p.validate()
  #expect(p.keys.map(\.startFrame) == [0, 48000, 108000])
  #expect(p.keys.map(\.endFrame) == [48000, 108000, 144000])
  #expect(p.keys.map(\.isUserEdited) == [false, true, false])
  #expect(p.keys[0].id == original.id)
  #expect(p.key(at: 47999)?.tonicPitchClass == 0)
  #expect(p.key(at: 48000)?.tonicPitchClass == 5)
  #expect(p.key(at: 144000) == nil)
  #expect(ChordCue(p, at: 47999).next == "V")
  #expect(ChordCue(p, at: 48000).now == "V")
  #expect(p.romanProgression(in: p.sections[0]) == ["I", "V"])
  #expect(p.romanProgression(in: p.sections[1]) == ["I"])
  let chart = ChartState(p, frame: 48000)
  #expect(chart.line == 48000)
  #expect(chart.lines.flatMap(\.bars).compactMap(\.keyChange) == p.keys)
  #expect(ChartBar.bars(p).flatMap(\.spans).map(\.label) == ["I", "I", "V", "I"])
  let pdf = try #require(PDFDocument(data: ChartPrintView(p).pdf()))
  #expect(pdf.string?.contains("Eb major") == true)
  p.chordDisplayMode = .nashville
  #expect(ChordCue(p, at: 48000).now == "5")
  p.chordDisplayMode = .concert
  #expect(ChordCue(p, at: 48000).now == "Bb")
  #expect(ChordCue(p, at: 0).next == nil)
  let section = p.sections[0]
  p.setKey(tonic: 7, minor: true, in: section.startFrame..<section.endFrame)
  #expect(p.keys.map(\.tonicPitchClass) == [7, 0])
  #expect(p.key(at: 108000)?.isUserEdited == false)
  try PackageStore.save(p, to: dir.appendingPathComponent("keys.shed"))
  #expect(try PackageStore.read(dir.appendingPathComponent("keys.shed")) == p)
}
