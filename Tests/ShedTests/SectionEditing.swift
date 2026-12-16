import Foundation
import ShedAnalysis
import ShedAudio
import ShedCore
import Testing

struct SectionEditingTests {
  private func song() throws -> Project {
    let source = try AudioSourceRef(
      url: URL(fileURLWithPath: #filePath), hash: String(repeating: "f", count: 64),
      rate: 48000, frames: 480000, tuning: 0)
    var p = Project(source)
    p.sections = [
      SongSection(startFrame: 0, endFrame: 96000, label: "Intro"),
      SongSection(startFrame: 96000, endFrame: 288000, label: "Verse"),
      SongSection(startFrame: 288000, endFrame: 480000, label: "Chorus"),
    ]
    p.loop = true
    p.a = 96000
    p.anchor = p.a
    p.b = 288000
    return p
  }

  @Test func clampAndSnap() throws {
    var p = try song()
    let first = p.sections[0].id, middle = p.sections[1].id
    #expect(p.sectionCut(id: first, near: 100, splitting: false, snap: false) == nil)
    #expect(p.sectionCut(id: first, near: 48000, splitting: true, snap: true) == nil)
    #expect(p.sectionCut(id: first, near: Int64.min, splitting: true, snap: false) == 2400)
    #expect(p.sectionCut(id: middle, near: Int64.max, splitting: false, snap: false) == 285600)
    #expect(p.sectionCut(id: middle, near: 184643, splitting: false, snap: true) == 192000)
    #expect(p.sectionCut(id: middle, near: 184643, splitting: false, snap: false) == 184643)
    #expect(p.sectionCut(id: middle, near: 97000, splitting: true, snap: true) == 192000)
    p.beatGrid = try BeatGrid.detected(
      [0, 76543, 125000, 207000, 286999], downbeats: [0, 76543, 207000, 286999],
      generator: "test", source: p.primarySource)
    #expect(p.sectionCut(id: middle, near: 180000, splitting: false, snap: true) == 207000)
    #expect(p.sectionCut(id: middle, near: 286999, splitting: true, snap: true) == 207000)
  }

  @Test func rejectStaleAndInvalidEdits() throws {
    var p = try song()
    let before = p
    let missing = UUID()
    p.moveSectionStart(id: missing, to: 98000)
    p.splitSection(id: missing, at: 132000)
    p.deleteSection(id: missing)
    p.mergeSection(id: missing, withNext: true)
    p.mergeSection(id: p.sections[0].id, withNext: false)
    p.mergeSection(id: p.sections[2].id, withNext: true)
    p.moveSectionStart(id: p.sections[0].id, to: 23000)
    p.moveSectionStart(id: p.sections[1].id, to: 96000)
    p.moveSectionStart(id: p.sections[1].id, to: 2399)
    p.moveSectionStart(id: p.sections[1].id, to: 285601)
    p.splitSection(id: p.sections[1].id, at: 96001)
    p.splitSection(id: p.sections[1].id, at: Int64.max)
    #expect(p == before)
  }

  @Test func sharedEdgeAndMatchingLoops() throws {
    var p = try song()
    p.savedLoops = [
      SavedLoop("Warm-up", 0, 96000), SavedLoop("Main", 96000, 288000),
      SavedLoop("Riff", 97000, 188000),
    ]
    let before = p
    p.moveSectionStart(id: p.sections[1].id, to: 135700)
    try p.validate()
    #expect(p.sections.map(\.id) == before.sections.map(\.id))
    #expect(p.sections.map(\.startFrame) == [0, 135700, 288000])
    #expect(p.sections.map(\.endFrame) == [135700, 288000, 480000])
    #expect(p.a == 135700 && p.anchor == p.a && p.b == 288000)
    #expect(p.savedLoops.map(\.id) == before.savedLoops.map(\.id))
    #expect(p.savedLoops[0].b == p.a && p.savedLoops[1].a == p.a)
    #expect(p.savedLoops[2] == before.savedLoops[2])
    p.a = 140000
    p.anchor = 158000
    p.moveSectionStart(id: p.sections[1].id, to: 151000)
    #expect(p.a == 140000 && p.b == 288000 && p.anchor == 158000)
  }

  @Test func splitMergeAndDelete() throws {
    var p = try song()
    let before = p
    let verse = p.sections[1].id
    p.splitSection(id: verse, at: 192000)
    try p.validate()
    #expect(p.sections.count == 4 && p.sections[1].id == verse && p.sections[1].label == "Verse")
    #expect(p.a == 96000 && p.b == 192000)
    let extra = p.sections[2].id
    p.renameSection(id: extra, to: "Pre-chorus")
    p.mergeSection(id: extra, withNext: false)
    try p.validate()
    #expect(p.sections[1].id == extra && p.sections[1].label == "Pre-chorus")
    #expect(p.a == before.a && p.b == before.b)
    p.deleteSection(id: extra)
    try p.validate()
    #expect(p.sections.map(\.label) == ["Intro", "Chorus"])
    #expect(p.a == 0 && p.anchor == 0 && p.b == 288000)
    p.deleteSection(id: p.sections[0].id)
    let last = p
    p.deleteSection(id: p.sections[0].id)
    #expect(p == last)
    #expect(p.sections.count == 1 && p.sections[0].label == "Chorus")
    try p.validate()
  }

  @Test func undoMergedLoopAndPreserveIndependentSelection() throws {
    let original = try song()
    var merged = original
    merged.mergeSection(id: merged.sections[0].id, withNext: true)
    #expect(merged.a == 0 && merged.b == 288000)
    var restored = original
    restored.a = merged.a
    restored.b = merged.b
    restored.anchor = merged.anchor
    restored.followSectionLoop(from: merged, restoring: original)
    #expect(restored == original)
    merged.a = 100
    merged.b = 80000
    restored.a = merged.a
    restored.b = merged.b
    restored.followSectionLoop(from: merged, restoring: original)
    #expect(restored.a == 100 && restored.b == 80000)
  }

  @Test func exactLayoutThroughAnalysisGridAndDisk() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let pcm = fixture(3)
    var p = try await makeProject(dir, pcm)
    p.sections = [SongSection(startFrame: 0, endFrame: p.b, label: "Verse")]
    let encoded = try JSONEncoder().encode(p)
    #expect(!String(decoding: encoded, as: UTF8.self).contains("manualSectionLayout"))
    #expect(try JSONDecoder().decode(Project.self, from: encoded) == p)
    let chart = try await AnalysisActor().analyze(pcm, project: p) { _ in }
    p.splitSection(id: p.sections[0].id, at: 61300)
    p.renameSection(id: p.sections[1].id, to: "Chorus")
    p.moveSectionStart(id: p.sections[1].id, to: 61117)
    let expected = p.sections
    p = try chart.applying(to: p)
    #expect(p.sections == expected && !p.chords.isEmpty)
    try p.useManualTempo(60, barOne: 0)
    try p.setMeter(Meter(3, 4))
    #expect(p.sections == expected)
    let root = dir.appending(path: "Edited.shed")
    try PackageStore.save(p, to: root)
    let read = try PackageStore.read(root)
    #expect(read == p)
    let fresh = try await AnalysisActor().analyze(pcm, project: read) { _ in }
    #expect(try fresh.applying(to: read).sections == expected)
    p.deleteSection(id: p.sections[1].id)
    #expect(try fresh.applying(to: p).sections == p.sections)
  }
}
