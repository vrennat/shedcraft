import Foundation
import ShedCore
import Testing

@testable import ShedApp
@testable import ShedAudio

private struct QuietPlayer: Transport {
  var renderFailed: Bool { false }
  func poll(at time: Double) -> Position? { nil }
  func send(_ p: Project, audio: StemAudio, tone: Bool, frame: Int64, playing: Int32) -> Bool {
    true
  }
}

@MainActor private func practise(
  _ url: URL, in dir: URL, shelf: Shelf, _ change: (Session) -> Void = { _ in }
) async throws -> Session {
  let track = try await Track.open(url, library: shelf.library)
  let session = Session(
    track, url: url, player: QuietPlayer(),
    recovery: RecoverySnapshot(in: dir.appending(path: "Recovery")), shelf: shelf)
  change(session)
  session.close()
  await shelf.settled()
  return session
}

private func same(_ a: URL?, _ b: URL) -> Bool {
  a?.resolvingSymlinksInPath().path == b.resolvingSymlinksInPath().path
}

@Test @MainActor func aRecordingIsRememberedAndRestoredWithoutAsking() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let shelf = Shelf(Library(folder: dir.appending(path: "Library")))
  let file = dir.appending(path: "Night Drive [dQw4w9WgXcQ].wav")
  try fixture(2).write(file)
  var stem: StemAsset?
  let first = try await practise(file, in: dir, shelf: shelf) { session in
    #expect(session.track.diskState == nil)
    let asset = try? StemAsset(
      session.track.pcm, kind: .bass, generator: "fixture", source: session.p.primarySource)
    stem = asset
    if let asset {
      session.assets[asset.track.id] = asset
      session.edit { $0.stems = [asset.track] }
    }
    session.select(12000, 36000)
    session.edit {
      $0.speedRatio = 0.75
      $0.semitones = 2
      $0.savedLoops = [SavedLoop("Verse ending", 12000, 36000)]
    }
    // Nothing to save: the library keeps it.
    #expect(!session.dirty && session.confirmClose())
  }
  #expect(try RecoverySnapshot.pending(in: dir.appending(path: "Recovery")).isEmpty)

  await shelf.reload()
  let entry = try #require(shelf.entries.first)
  #expect(shelf.entries.count == 1 && same(entry.location, file))
  #expect(entry.summary.title == "Night Drive" && entry.summary.origin == .youtube)
  #expect(entry.summary.leftOff == "Verse ending at 75%")
  #expect(entry.summary.loop == 0.125...0.375 && entry.summary.waveform.count == 160)
  #expect(entry.summary.seconds == 2)

  let again = try await Track.open(file, library: shelf.library)
  var restored = again.project
  restored.primarySource.bookmark = first.p.primarySource.bookmark
  #expect(restored == first.p && again.diskState != nil && again.reusedPeaks)
  #expect(again.assets[try #require(stem).track.id] != nil)
  // Without the library the recording opens fresh.
  #expect(try await Track.open(file).diskState == nil)
}

@Test @MainActor func savingAsAProjectMovesTheSongToTheProject() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let shelf = Shelf(Library(folder: dir.appending(path: "Library")))
  let file = dir.appending(path: "Song.wav")
  try fixture(2).write(file)
  let project = dir.appending(path: "Song.shed")
  let session = try await practise(file, in: dir, shelf: shelf) { session in
    session.select(12000, 36000)
    session.flushCheckpoint()
    try? session.write(to: project, copy: false)
    session.edit { $0.speedRatio = 0.9 }
    #expect(session.dirty)
    try? session.write(to: project, copy: false)
  }
  await shelf.reload()
  let entry = try #require(shelf.entries.first)
  #expect(shelf.entries.count == 1 && entry.summary.origin == .project)
  #expect(same(entry.location, project) && entry.summary.leftOff == "Bar 1 at 90%")
  #expect(!FileManager.default.fileExists(atPath: shelf.library.package(
    for: session.p.primarySource.sha256).path))
  // The project keeps its state; the library does not restore the recording.
  #expect(try await Track.open(file, library: shelf.library).diskState == nil)
  #expect(try PackageStore.read(project).speedRatio == 0.9)
}

@Test @MainActor func removingASongLeavesTheUsersFiles() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let shelf = Shelf(Library(folder: dir.appending(path: "Library")))
  let file = dir.appending(path: "Song.wav")
  try fixture(2).write(file)
  let project = dir.appending(path: "Saved.shed")
  let opened = try await Track.open(file)
  try opened.save(opened.project, to: project)
  _ = try await practise(file, in: dir, shelf: shelf)
  _ = try await practise(project, in: dir, shelf: shelf)
  await shelf.reload()
  #expect(Set(shelf.entries.map(\.summary.origin)) == [.file, .project])
  for entry in shelf.entries { shelf.remove(entry) }
  #expect(shelf.entries.isEmpty)
  await shelf.settled()
  await shelf.reload()
  #expect(shelf.entries.isEmpty)
  #expect(!FileManager.default.fileExists(
    atPath: shelf.library.package(for: opened.project.primarySource.sha256).path))
  #expect(FileManager.default.fileExists(atPath: file.path))
  #expect(try PackageStore.read(project) == opened.project)
}

@Test @MainActor func unreadableAndOlderEntriesAreSkippedAndReplaced() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let library = Library(folder: dir.appending(path: "Library"))
  let shelf = Shelf(library)
  let file = dir.appending(path: "Song.wav")
  try fixture(2).write(file)
  let hash = try Track.digest(file)
  let entries = library.folder.appending(path: "Entries")
  let package = library.package(for: hash)
  try FileManager.default.createDirectory(at: entries, withIntermediateDirectories: true)
  try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
  try Data("{\"format\": 1, \"key\": ".utf8).write(to: entries.appending(path: hash + ".json"))
  var old = LibrarySummary(
    title: "Old", origin: .file, opened: Date(), waveform: [], loop: nil, musicalKey: nil,
    bpm: nil, seconds: 1, leftOff: "")
  old.format = 0
  old.key = "p-" + UUID().uuidString
  try JSONEncoder().encode(old).write(to: entries.appending(path: old.key + ".json"))
  // A project from an older format.
  var stale = try await Track.open(file).project
  stale.schemaVersion = 0
  try JSONEncoder().encode(stale).write(to: package.appending(path: "project.json"))

  #expect(library.entries().isEmpty)
  #expect(library.state(for: hash) == nil)
  _ = try await practise(file, in: dir, shelf: shelf) { session in
    #expect(session.track.diskState == nil)
    session.select(12000, 36000)
  }
  await shelf.reload()
  #expect(shelf.entries.count == 1 && shelf.entries.first?.summary.leftOff == "Bar 1")
  #expect(try await Track.open(file, library: library).project.a == 12000)
}

@Test @MainActor func aSongWhoseFileIsGoneIsListedAsUnavailable() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let shelf = Shelf(Library(folder: dir.appending(path: "Library")))
  let file = dir.appending(path: "Song.wav")
  try fixture(2).write(file)
  _ = try await practise(file, in: dir, shelf: shelf)
  try FileManager.default.removeItem(at: file)
  await shelf.reload()
  #expect(shelf.entries.count == 1 && shelf.entries.first?.location == nil)
}

@Test func theLibraryOfTheInstalledAppIsNeverUsedInDevelopment() {
  let support = URL.applicationSupportDirectory.appending(path: "Shedcraft")
  let installed = support.appending(path: "Library")
  let app = URL(fileURLWithPath: "/Applications/Shedcraft.app")
  let build = URL(fileURLWithPath: "/tmp/shedcraft/.build/debug")
  func folder(_ bundle: URL, _ env: [String: String] = [:], debug: Bool, testing: Bool) -> URL {
    Library.folder(environment: env, bundle: bundle, debug: debug, testing: testing)
  }
  #expect(folder(app, debug: false, testing: false) == installed)
  #expect(folder(app, debug: true, testing: false) == support.appending(path: "Library (development)"))
  #expect(folder(build, debug: false, testing: false) != installed)
  #expect(folder(app, ["SHED_LIBRARY": "/tmp/x"], debug: false, testing: false).path == "/tmp/x")
  #expect(!folder(app, ["SHED_LIBRARY": installed.path], debug: false, testing: true).path
    .hasPrefix(support.path))
  // What the app would use if a test reached it.
  #expect(!Library.standard().folder.path.hasPrefix(support.path))
}

@Test func whereYouLeftOff() throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "x.wav")
  try Data().write(to: file)
  let bar: Int64 = 96000
  let source = try AudioSourceRef(
    url: file, hash: String(repeating: "a", count: 64),
    rate: 48000, frames: 40 * bar, tuning: 0)
  var p = Project(source)
  func text() -> String { Memory.leftOff(p, timing: p.resolvedGrid) }
  #expect(text() == "Not looped yet")
  p.anchor = 48000 * 30
  p.speedRatio = 0.8
  #expect(text() == "From 0:30 at 80%")
  p.a = 16 * bar
  p.b = 24 * bar
  p.loop = true
  p.speedRatio = 0.75
  #expect(text() == "Bars 17–24 at 75%")
  p.sections = [SongSection(startFrame: p.a, endFrame: p.b, label: "Chorus")]
  p.speedRatio = 1
  #expect(text() == "Chorus")
}
