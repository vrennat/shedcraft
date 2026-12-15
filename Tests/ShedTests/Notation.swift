import AudioToolbox
import Foundation
import ShedAnalysis
import ShedCore
import Testing

@testable import ShedApp

@Test func engravingLayout() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await makeProject(dir, fixture(4))
  p.bpm = 120
  p.setKey(tonic: 7, minor: false)
  p.setKey(tonic: 7, minor: true, in: 96000..<192000)
  let notes = [
    PitchNote(key: 66, start: 10, end: 11950),
    PitchNote(key: 65, start: 12110, end: 24100),
    PitchNote(key: 66, start: 24000, end: 48000),
    PitchNote(key: 74, start: 48000, end: 108000),
    PitchNote(key: 70, start: 96000, end: 108000),
  ]
  let score = NoteScore(p, notes: notes)
  try #require(score.bars.count == 2)
  let line = score.bars[0].groups
  try #require(line.count == 4)
  #expect(line[0].slots == 0..<2)
  #expect(line[0].beam == 0..<2 && line[1].beam == 0..<2)
  #expect(line[0].stemUp && !line[3].stemUp)
  #expect(line[0].pitches[0].accidental == nil)
  #expect(line[1].pitches[0].accidental == 0)
  #expect(line[2].pitches[0].accidental == 1)
  #expect(line[3].pitches[0].tieOut)
  let chord = score.bars[1].groups[0]
  #expect(StaffPitch.fifths(chord.key) == -2)
  #expect(chord.pitches[0].alter == -1 && chord.pitches[0].accidental == nil)
  #expect(chord.pitches[1].tieIn && !chord.pitches[1].tieOut)
  p.beatGrid = try BeatGrid.detected(
    [12000, 36000, 72000, 96000, 120000],
    downbeats: [12000, 120000], generator: "test", source: p.primarySource)
  let grid = NoteGrid(p)
  #expect(
    grid.frames.prefix(11) == [
      0, 6000, 12000, 18000, 24000, 30000, 36000, 45000, 54000, 63000, 72000,
    ])
  let last = grid.slots(PitchNote(key: 38, start: 191997, end: 192000))
  #expect(last.count == 1 && grid.frames[last.upperBound] == 192000)
  try p.setMeter(Meter(6, 8))
  #expect(NoteGrid(p).frames.prefix(4) == [0, 12000, 24000, 36000])
}

@Test func noteExportRoundTrip() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await makeProject(dir, fixture(4))
  p.bpm = 120
  p.setKey(tonic: 5, minor: false)
  p.semitones = 3
  p.chords = [ChordEvent(startFrame: 0, endFrame: 192000, rootPitchClass: 5, quality: "maj")]
  let range: Range<Int64> = 72000..<120000
  p.noteParts[nil] = [
    PitchNote(key: 70, start: 60000, end: 108000),
    PitchNote(key: 72, start: 96000, end: 144000),
    PitchNote(key: 41, start: 144000, end: 168000),
  ]
  let notes = try #require(p.noteParts[nil]).compactMap { $0.clipped(to: range) }
  let data = try ChartScore(p).musicXML(notes: notes, range: range)
  #expect(try validateXML(data, in: dir) == 0)
  let xml = try XMLDocument(data: data)
  func values(_ path: String) throws -> [String] {
    try xml.nodes(forXPath: path).compactMap(\.stringValue)
  }
  #expect(try values("//root-step") == ["F"])
  #expect(try values("//fifths") == ["-1"])
  #expect(try values("//pitch/step") == ["B", "B", "C", "C"])
  #expect(try values("//pitch/alter") == ["-1", "-1", "0", "0"])
  #expect(try values("//note[not(chord)]/duration") == ["4", "2", "2"])
  #expect(try values("//tie/@type") == ["start", "stop", "start", "stop"])
  let midi = try NoteMIDI.encode(notes, range: range, rate: 48000, grid: nil)
  var sequence: MusicSequence?
  try #require(NewMusicSequence(&sequence) == noErr)
  let song = try #require(sequence)
  defer { DisposeMusicSequence(song) }
  try #require(MusicSequenceFileLoadData(song, midi as CFData, .midiType, []) == noErr)
  var track: MusicTrack?
  try #require(MusicSequenceGetIndTrack(song, 0, &track) == noErr)
  var iterator: MusicEventIterator?
  try #require(NewMusicEventIterator(try #require(track), &iterator) == noErr)
  let events = try #require(iterator)
  defer { DisposeMusicEventIterator(events) }
  var loaded = [PitchNote]()
  var more: DarwinBoolean = false
  while MusicEventIteratorHasCurrentEvent(events, &more) == noErr && more.boolValue {
    var time = MusicTimeStamp()
    var type = MusicEventType()
    var bytes: UnsafeRawPointer?
    var size = UInt32()
    try #require(MusicEventIteratorGetEventInfo(events, &time, &type, &bytes, &size) == noErr)
    if type == kMusicEventType_MIDINoteMessage, let bytes {
      let event = bytes.loadUnaligned(as: MIDINoteMessage.self)
      let start = range.lowerBound + Int64(time * 24000)
      loaded.append(
        PitchNote(key: Int(event.note), start: start, end: start + Int64(event.duration * 24000)))
    }
    MusicEventIteratorNextEvent(events)
  }
  #expect(loaded == notes)
}

@Test @MainActor func tabAndPlaybackPages() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await makeProject(dir, fixture(12))
  p.bpm = 120
  let notes = [40, 47, 52, 56, 59, 64].map { PitchNote(key: $0, start: 0, end: 48000) }
  let score = NoteScore(p, notes: notes)
  let frets = try #require(NotationMode.guitar.frets(score.bars[0].groups[0].pitches))
  #expect(frets.map(\.string) == [0, 1, 2, 3, 4, 5])
  #expect(frets.map(\.fret) == [0, 0, 1, 2, 2, 0])
  #expect(!NotationMode.guitar.supports([PitchNote(key: 30, start: 0, end: 12000)]))
  #expect(NotationMode.bass.supports([PitchNote(key: 30, start: 0, end: 12000)]))
  let paper = ScoreView(frame: CGRect(x: 0, y: 0, width: 1000, height: 150))
  paper.update(project: p, notes: notes, mode: .staff, loop: 24000...480000, frame: 24000)
  #expect(paper.page.contains(24000))
  let start = paper.page
  paper.needsDisplay = false
  for frame in 24001...24120 { paper.show(Int64(frame)) }
  #expect(paper.page == start && !paper.needsDisplay)
  paper.show(479999)
  #expect(paper.page.contains(479999) && paper.page != start)
  paper.show(24000)
  #expect(paper.page == start)
}

@Test func tiesKeepSpellingAcrossKeyChanges() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await makeProject(dir, fixture(4))
  p.bpm = 120
  p.setKey(tonic: 7, minor: false)
  p.setKey(tonic: 5, minor: false, in: 96000..<192000)
  let notes = [
    PitchNote(key: 66, start: 90000, end: 108000),
    PitchNote(key: 66, start: 108000, end: 114000),
    PitchNote(key: 67, start: 114000, end: 120000),
  ]
  let xml = try ChartScore(p).musicXML(notes: notes, range: 0..<192000)
  let doc = try XMLDocument(data: xml)
  let steps = try doc.nodes(forXPath: "//pitch/step").compactMap(\.stringValue)
  #expect(steps == ["F", "F", "G", "G"])
  let beams = try doc.nodes(forXPath: "//beam[@number='2']").compactMap(\.stringValue)
  #expect(beams == ["begin", "end"])
  #expect(try validateXML(xml, in: dir) == 0)
}
