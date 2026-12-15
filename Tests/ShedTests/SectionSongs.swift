import AppKit
import Accelerate
import Foundation
import ShedAnalysis
import ShedCore
import ShedDSP
import Testing

@testable import ShedApp
@testable import ShedAudio

/// Local-only. Supply copies of analyzed .shed projects with cached stems.
/// Print measurements without identifying the recordings.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_SECTION_PROJECTS"] != nil))
@MainActor func practiceOnSongs() async throws {
  let path = try #require(ProcessInfo.processInfo.environment["SHED_SECTION_PROJECTS"])
  let projects = try FileManager.default.contentsOfDirectory(
    at: URL(fileURLWithPath: path), includingPropertiesForKeys: nil
  ).filter { $0.pathExtension == "shed" }
  try #require(!projects.isEmpty)
  for (i, url) in projects.enumerated() {
    try await checkSong(url, index: i)
  }
}

@MainActor private func checkSong(_ url: URL, index: Int) async throws {
  // A development test runner may not share the installed app's bookmarks.
  // Explicit reselection checks the complete recording hash and format.
  let saved = try PackageStore.read(url)
  let recording = ProcessInfo.processInfo.environment["SHED_SECTION_AUDIO"].map {
    URL(fileURLWithPath: $0).appending(path: (saved.primarySource.name as NSString).lastPathComponent)
  }
  let source = try await Track.open(url, reselecting: recording)
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  // Session autosave cannot point back at the input project.
  let s = Session(source, url: dir.appending(path: "input.wav"), player: SilentTransport(),
                  recovery: RecoverySnapshot(in: dir))
  defer { s.close() }
  try #require(s.hasStems && s.p.sections.count >= 3)
  let n = s.p.sections.count
  let part = try #require(s.p.sections.dropFirst().max { a, b in
    a.endFrame - a.startFrame < b.endFrame - b.startFrame
  })
  s.undo.groupsByEvent = false
  func step(_ change: (inout Project) -> Void) {
    s.undo.beginUndoGrouping()
    s.edit(change)
    s.undo.endUndoGrouping()
  }
  s.practice(part.startFrame, part.endFrame)
  step { $0.savedLoops.append(SavedLoop("Section", part.startFrame, part.endFrame)) }
  let downbeat = try #require(s.timing.beats.first {
    $0.isDownbeat && $0.sourceFrame > part.startFrame && $0.sourceFrame < part.endFrame
  })
  let snapped = try #require(s.p.sectionCut(
    id: part.id, near: downbeat.sourceFrame - 1000, splitting: false, snap: true))
  try #require(snapped == downbeat.sourceFrame)
  step { $0.moveSectionStart(id: part.id, to: snapped) }
  let free = snapped - 1151
  step { $0.moveSectionStart(id: part.id, to: free) }
  try #require(s.p.a == free && s.p.savedLoops.last?.a == free)
  step { $0.renameSection(id: part.id, to: "Refrain") }
  let split = (free + part.endFrame) / 2
  step { $0.splitSection(id: part.id, at: split) }
  try #require(s.p.sections.count == n + 1 && s.p.b == split)
  let id = try #require(s.p.sections.first { $0.startFrame == split }?.id)
  step { $0.deleteSection(id: id) }
  try #require(s.p.sections.count == n)
  s.undo.undo()
  try #require(s.p.b == split)
  step { $0.mergeSection(id: part.id, withNext: true) }
  s.undo.undo()
  s.undo.redo()
  try #require(s.p.sections.count == n && s.p.b == part.endFrame)
  let changed = s.p
  let analysis = try await AnalysisActor().analyze(
    source.pcm, project: changed, stems: Array(source.assets.values), progress: { _ in })
  let analyzed = try analysis.applying(to: changed)
  try #require(analyzed.sections == changed.sections && analyzed.savedLoops == changed.savedLoops)
  let copy = dir.appending(path: "roundtrip.shed")
  try source.save(analyzed, to: copy)
  let reopened = try await Track.open(copy)
  try #require(reopened.project == analyzed && reopened.assets.count == source.assets.count)
  try #require(s.chart.project.sections == changed.sections)
  var practice = analyzed
  practice.originalMix = false
  practice.countIn = 0
  practice.metronome = false
  practice.trainer = false
  practice.speedRatio = [1.0, 0.8, 0.65][index % 3]
  let target: StemKind = [.bass, .vocals, .other][index % 3]
  for slot in practice.stems.indices { practice.stems[slot].gainDB = 0 }
  try verifyPasses(reopened, practice, target)
  print("Checked", index + 1, "seconds", Int(s.length) / Int(s.rate), "rate", Int(s.rate),
        "stems", s.p.stems.count, "sections", n, "speed", practice.speedRatio, "part", target.rawValue)
}

private func verifyPasses(_ track: Track, _ p: Project, _ target: StemKind) throws {
  let pcm = track.pcm
  let g = try #require(shedCreate(pcm.rate, pcm.left, pcm.right, Int64(pcm.left.count)))
  defer { shedDestroy(g) }
  for stem in p.stems {
    let clip = try #require(track.assets[stem.id]?.pcm)
    try #require(shedStage(g, Int32(stem.kind.slot), clip.left, clip.right, Int64(clip.left.count)))
  }
  let settings = p.settings(alternating: target)
  try #require(settings.alternatingStem != 0 && shedSend(g, settings, p.a, 1))
  let frames = Double(p.b - p.a) / p.speedRatio
  var total = 0
  for i in 1...3 {
    let end = Int(ceil(Double(i) * frames))
    var left = [Float](repeating: 0, count: end - total)
    var right = left
    shedRender(g, &left, &right, Int32(end - total))
    var status = ShedStatus()
    try #require(shedPoll(g, &status) && !shedFailed(g))
    #expect(status.wraps == UInt64(i) && status.backingPass == !i.isMultiple(of: 2))
    let peak = max(vDSP.maximumMagnitude(left), vDSP.maximumMagnitude(right))
    #expect(peak > 0.001 && peak.isFinite && peak <= 1.001)
    print("Pass", i, "peak", peak)
    total = end
  }
}
