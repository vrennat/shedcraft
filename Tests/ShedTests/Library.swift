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

@MainActor private func practice(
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
  let first = try await practice(file, in: dir, shelf: shelf) { session in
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
  #expect(entry.summary.leftOff == "Verse ending · 75% speed")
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
  let session = try await practice(file, in: dir, shelf: shelf) { session in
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
  #expect(same(entry.location, project) && entry.summary.leftOff == "Bar 1 · 90% speed")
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
  _ = try await practice(file, in: dir, shelf: shelf)
  _ = try await practice(project, in: dir, shelf: shelf)
  await shelf.reload()
  #expect(Set(shelf.entries.map(\.summary.origin)) == [.file, .project])
  for entry in shelf.entries { shelf.remove(entry) }
  await shelf.settled()
  #expect(shelf.entries.isEmpty && shelf.removalFailure == nil)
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
  // Truncated JSON is unreadable. Unsupported versions have a separate, protected path.
  try Data("{".utf8).write(to: package.appending(path: "project.json"))

  #expect(library.entries().isEmpty)
  #expect(try library.state(for: hash) == nil)
  _ = try await practice(file, in: dir, shelf: shelf) { session in
    #expect(session.track.diskState == nil)
    session.select(12000, 36000)
  }
  await shelf.reload()
  #expect(shelf.entries.count == 1 && shelf.entries.first?.summary.leftOff == "Bar 1")
  // The unreadable state is kept, not deleted.
  let aside = try FileManager.default.contentsOfDirectory(
    at: library.setAsideFolder, includingPropertiesForKeys: nil)
  #expect(aside.count == 1)
  #expect(aside.allSatisfy {
    FileManager.default.fileExists(atPath: $0.appending(path: "project.json").path)
  })
  #expect(try await Track.open(file, library: library).project.a == 12000)
}

@Test @MainActor func aSongWhoseFileIsGoneIsListedAsUnavailable() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let shelf = Shelf(Library(folder: dir.appending(path: "Library")))
  let file = dir.appending(path: "Song.wav")
  try fixture(2).write(file)
  _ = try await practice(file, in: dir, shelf: shelf)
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
  #expect(text() == "From 0:30 · 80% speed")
  p.a = 16 * bar
  p.b = 24 * bar
  p.loop = true
  p.speedRatio = 0.75
  #expect(text() == "Bars 17–24 · 75% speed")
  p.sections = [SongSection(startFrame: p.a, endFrame: p.b, label: "Chorus")]
  p.speedRatio = 1
  #expect(text() == "Chorus")
}

@Test func entriesWithNumbersOutOfRangeAreSkipped() throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let library = Library(folder: dir.appending(path: "Library"))
  let entries = library.folder.appending(path: "Entries")
  try FileManager.default.createDirectory(at: entries, withIntermediateDirectories: true)
  let file = dir.appending(path: "Song.wav")
  try Data().write(to: file)
  func entry(_ i: Int, _ change: (inout LibrarySummary) -> Void) throws {
    var summary = LibrarySummary(
      title: "Song \(i)", origin: .file, opened: Date(), waveform: [1, 2], loop: 0.1...0.2,
      musicalKey: nil, bpm: 90, seconds: 60, leftOff: "")
    summary.key = String(format: "%064x", i)
    summary.bookmark = try file.bookmarkData(options: .withoutImplicitSecurityScope)
    change(&summary)
    try library.write(summary)
  }
  try entry(1) { _ in }
  try entry(2) { $0.seconds = 1e300 }
  try entry(3) { $0.bpm = 1e300 }
  try entry(4) { $0.seconds = -5 }
  try entry(5) { $0.loop = -3...7 }
  try entry(6) { $0.opened = Date(timeIntervalSinceReferenceDate: 1e300) }
  #expect(library.entries().map(\.summary.title) == ["Song 1"])
}

@Test @MainActor func aFailedLibraryWriteCountsAsUnsavedUntilOneSucceeds() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  // A file where the library's folder should be, as on a full or read-only disk.
  let blocked = dir.appending(path: "Library")
  try Data().write(to: blocked)
  let shelf = Shelf(Library(folder: blocked))
  let file = dir.appending(path: "Song.wav")
  try fixture(2).write(file)
  let recovery = dir.appending(path: "Recovery")
  let session = Session(
    try await Track.open(file, library: shelf.library), url: file, player: QuietPlayer(),
    recovery: RecoverySnapshot(in: recovery), shelf: shelf)
  session.select(12000, 36000)
  await session.rememberNow()
  #expect(session.libraryFailure != nil && session.dirty)
  #expect(session.message.contains("Save it as a project"))
  let copies = try FileManager.default.contentsOfDirectory(at: recovery, includingPropertiesForKeys: nil)
  #expect(copies.count == 1)

  try FileManager.default.removeItem(at: blocked)
  session.edit { $0.speedRatio = 0.8 }
  await session.rememberNow()
  #expect(session.libraryFailure == nil && !session.dirty)
  #expect(copies.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
  #expect(try await Track.open(file, library: shelf.library).project.speedRatio == 0.8)
  session.close()
}

@Test @MainActor func reopeningReadsTheLatestStateOnceSettled() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let shelf = Shelf(Library(folder: dir.appending(path: "Library")))
  let file = dir.appending(path: "Song.wav")
  try fixture(2).write(file)
  let session = Session(
    try await Track.open(file, library: shelf.library), url: file, player: QuietPlayer(),
    recovery: RecoverySnapshot(in: dir.appending(path: "Recovery")), shelf: shelf)
  await session.rememberNow()
  session.edit { $0.speedRatio = 0.7 }
  await session.rememberNow()
  #expect(try await Track.open(file, library: shelf.library).project.speedRatio == 0.7)
  // Closing afterwards writes nothing older over it.
  session.close()
  await shelf.settled()
  #expect(try await Track.open(file, library: shelf.library).project.speedRatio == 0.7)
}

private func clicks(bpm: Double, seconds: Double = 20) -> PCM {
  let rate = 44100.0
  var samples = [Float](repeating: 0, count: Int(rate * seconds))
  var beat = 0
  var time = 0.5
  while time < seconds - 1 {
    let first = Int(time * rate)
    let gain: Float = beat % 4 == 0 ? 0.9 : 0.4
    for k in 0..<2000 {
      samples[first + k] = gain * exp(-Float(k) / 300) * sin(Float(k) * 2 * .pi * 90 / Float(rate))
    }
    beat += 1
    time = 0.5 + Double(beat) * 60 / bpm
  }
  return PCM(rate: rate, left: samples, right: samples)
}

@Test(arguments: [false, true])
@MainActor func markerUndoKeepsTempoEstimatedDuringEditing(undoBeforeEstimate: Bool) async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "Song.wav")
  try clicks(bpm: 97).write(file)
  let session = Session(
    try await Track.open(file), url: file, player: QuietPlayer(),
    recovery: RecoverySnapshot(in: dir.appending(path: "Recovery")))
  session.undo.groupsByEvent = false
  let estimate = session.estimateTempo()
  session.undo.beginUndoGrouping()
  session.edit { $0.markers.append(Marker(.beat, "Beat", 500)) }
  session.undo.endUndoGrouping()
  if undoBeforeEstimate { session.undo.undo() }
  await estimate.value
  if undoBeforeEstimate { session.undo.redo() }
  let estimated = session.p
  #expect(estimated.markers.count == 1)
  #expect(abs(estimated.bpm - 97) < 0.5)
  #expect(estimated.grid > 0)
  session.undo.undo()
  #expect(session.p.markers.isEmpty)
  #expect(session.p.bpm == estimated.bpm)
  #expect(session.p.grid == estimated.grid)
  #expect(!session.undo.canUndo)
  session.undo.redo()
  #expect(session.p == estimated)

  session.undo.beginUndoGrouping()
  session.setTempo(130, barOne: 4410)
  session.undo.endUndoGrouping()
  session.undo.undo()
  #expect(session.p == estimated)
  session.undo.redo()
  #expect(session.p.bpm == 130 && session.p.grid == 4410)
}

@Test @MainActor func finishingACutShortImportKeepsATempoSetByHand() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let shelf = Shelf(Library(folder: dir.appending(path: "Library")))
  let file = dir.appending(path: "Song.wav")
  try clicks(bpm: 97).write(file)
  func reopen() async throws -> Session {
    Session(
      try await Track.open(file, library: shelf.library), url: file, player: QuietPlayer(),
      recovery: RecoverySnapshot(in: dir.appending(path: "Recovery")), shelf: shelf)
  }
  // Untouched timing gets the estimate, as a new import would.
  let first = try await reopen()
  await first.resumeImport().value
  await first.job?.value
  #expect(abs(first.p.bpm - 97) < 0.5)
  first.edit { $0.chartOrigin = nil }
  first.setTempo(130, barOne: 4410)
  first.close()
  await shelf.settled()

  let again = try await reopen()
  #expect(again.p.chartOrigin == nil && again.p.bpm == 130)
  await again.resumeImport().value
  await again.job?.value
  #expect(again.p.bpm == 130 && again.p.grid == 4410)
  again.close()
}

@MainActor private func blockedSession(_ dir: URL) async throws -> (Session, Shelf) {
  // A file where the library's folder should be, so every write fails.
  let blocked = dir.appending(path: "Library")
  try Data().write(to: blocked)
  let shelf = Shelf(Library(folder: blocked))
  let file = dir.appending(path: "Song.wav")
  try fixture(2).write(file)
  let session = Session(
    try await Track.open(file, library: shelf.library), url: file, player: QuietPlayer(),
    recovery: RecoverySnapshot(in: dir.appending(path: "Recovery")), shelf: shelf)
  return (session, shelf)
}

@Test @MainActor func emptyRecoveryDoesNotBlockOpeningALaunchFile() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let document = PracticeDocument(shelf: Shelf(Library(folder: dir)), youtube: YouTubeImport())
  document.window.isReleasedWhenClosed = false
  document.offerRecovery(in: dir)
  // Finder can deliver the URL in the same run-loop turn, before any task runs.
  #expect(!document.loading)
  _ = await document.quit().value
}

@Test @MainActor func songChangesRunOneAtATime() async {
  let changes = SongChanges()
  var log = [String]()
  let first = changes.run {
    log.append("first starts")
    try? await Task.sleep(for: .milliseconds(50))
    log.append("first ends")
    return true
  }
  let second = changes.run {
    log.append("second")
    return false
  }
  #expect(changes.busy)
  let results = (await first.value, await second.value)
  #expect(results == (true, false))
  #expect(log == ["first starts", "first ends", "second"] && !changes.busy)
}

@Test @MainActor func closingThenQuittingAsksOnce() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let (session, shelf) = try await blockedSession(dir)
  let document = PracticeDocument(shelf: shelf, youtube: YouTubeImport())
  // The app sets this when it makes the window; the window is never shown here.
  document.window.isReleasedWhenClosed = false
  document.session = session
  var prompts = 0
  session.ask = { _ in
    prompts += 1
    return prompts == 1 ? .alertThirdButtonReturn : .alertSecondButtonReturn
  }
  // Cancel keeps the song open and playable.
  #expect(!(await document.quit().value))
  #expect(document.session === session && !session.suspended && prompts == 1)
  // Discard on close; the quit queued behind it finds nothing left to ask about.
  let close = document.closeWindow()
  let quit = document.quit()
  let closed = await close.value
  let quitted = await quit.value
  #expect(closed && quitted)
  #expect(prompts == 2 && document.session == nil && !document.loading)
}

@Test @MainActor func aFailedWriteWhileSwitchingAsksBeforeLeaving() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let (session, _) = try await blockedSession(dir)
  var prompts = 0
  session.ask = { _ in
    prompts += 1
    return .alertThirdButtonReturn
  }
  #expect(session.libraryFailure == nil)
  #expect(!(await session.release()))
  #expect(prompts == 1 && session.libraryFailure != nil && !session.suspended)
}

@Test @MainActor func editsDuringTheSaveWaitAreWrittenBeforeTheSwitch() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let shelf = Shelf(Library(folder: dir.appending(path: "Library")))
  let file = dir.appending(path: "Song.wav")
  try fixture(2).write(file)
  let session = Session(
    try await Track.open(file, library: shelf.library), url: file, player: QuietPlayer(),
    recovery: RecoverySnapshot(in: dir.appending(path: "Recovery")), shelf: shelf)
  session.edit { $0.speedRatio = 0.7 }
  await session.rememberNow()
  // Another edit after an earlier autosave, before the switch.
  session.edit { $0.speedRatio = 0.6 }
  #expect(await session.release())
  #expect(try await Track.open(file, library: shelf.library).project.speedRatio == 0.6)
  session.close()
}

@Test @MainActor func practicingAPartFramesItInTheWaveform() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "Song.wav")
  try fixture(40).write(file)
  let shelf = Shelf(Library(folder: dir.appending(path: "Library")))
  let session = Session(
    try await Track.open(file, library: shelf.library), url: file, player: QuietPlayer(),
    recovery: RecoverySnapshot(in: dir.appending(path: "Recovery")), shelf: shelf)
  let second = Int64(session.rate)
  #expect(session.timeline.visible.end < 30 * second)
  session.practice(20 * second, 30 * second)
  let page = session.timeline.visible
  #expect(page.start == 20 * second - second / 2 && page.end == 30 * second + second / 2)
  #expect(session.loopBounds == 20 * second...30 * second && !session.timeline.paused)
  session.close()
}

@Test(arguments: [false, true]) @MainActor
func anotherInstanceCannotOverwriteANewerLibrarySave(remembered: Bool) async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "Song.wav")
  try fixture(2).write(file)
  let library = Library(folder: dir.appending(path: "Library"))
  if remembered { _ = try await practice(file, in: dir, shelf: Shelf(library)) }

  // Two running apps have separate write queues and a common on-disk library.
  func open() async throws -> Session {
    Session(
      try await Track.open(file, library: library), url: file, player: QuietPlayer(),
      recovery: RecoverySnapshot(in: dir.appending(path: "Recovery")), shelf: Shelf(library))
  }
  let first = try await open()
  let second = try await open()
  #expect((first.p.id == second.p.id) == remembered)
  first.perform(.section)
  await first.rememberNow()
  #expect(first.libraryFailure == nil)
  second.edit { $0.speedRatio = 0.8 }
  await second.rememberNow()

  let hash = first.p.primarySource.sha256
  #expect(try library.state(for: hash) == first.p)
  #expect(second.libraryFailure != nil && second.dirty)
  second.ask = { _ in .alertThirdButtonReturn }
  #expect(!(await second.release()))

  // Saving the unsaved edits as a project must leave the other session's edits intact.
  let rescued = dir.appending(path: "Recovered.shed")
  try second.write(to: rescued, copy: false)
  await second.rememberNow()
  #expect(try PackageStore.read(rescued) == second.p)
  #expect(try library.state(for: hash) == first.p)
  #expect(Set(library.entries().map(\.summary.origin)) == [.file, .project])
  first.close()
  second.close()
}

@Test @MainActor func queuedLibraryWritesBuildOnTheirOwnLastSave() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "Song.wav")
  try fixture(2).write(file)
  let library = Library(folder: dir.appending(path: "Library"))
  let track = try await Track.open(file, library: library)
  let memory = Memory(shelf: Shelf(library), track: track, project: nil)
  var state = track.project
  for speed in [0.8, 0.9] {
    state.speedRatio = speed
    memory.note(state, timing: state.resolvedGrid, assets: [:], project: nil)
    memory.flush()
  }
  await memory.settled()
  #expect(memory.failure == nil)
  #expect(try library.state(for: state.primarySource.sha256) == state)
  let reopened = try await Track.open(file, library: library)
  #expect(reopened.diskState == state)

  // A new editor starts from the saved package and persists the next edit
  // through its normal timer, without a manual flush or closing the song.
  let session = Session(
    reopened, url: file, player: QuietPlayer(),
    recovery: RecoverySnapshot(in: dir.appending(path: "Recovery")), shelf: Shelf(library))
  defer { session.close() }
  session.perform(.section)
  let deadline = ContinuousClock.now + .seconds(5)
  while try library.state(for: state.primarySource.sha256) != session.p, .now < deadline {
    try await Task.sleep(for: .milliseconds(100))
  }
  #expect(try await Track.open(file, library: library).diskState == session.p)
}

@Test @MainActor func libraryRetriesAfterOnlyTheSummaryFailed() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "Song.wav")
  try fixture(2).write(file)
  let library = Library(folder: dir.appending(path: "Library"))
  try FileManager.default.createDirectory(at: library.folder, withIntermediateDirectories: true)
  try Data().write(to: library.summaries)
  let session = Session(
    try await Track.open(file, library: library), url: file, player: QuietPlayer(),
    recovery: RecoverySnapshot(in: dir.appending(path: "Recovery")), shelf: Shelf(library))
  defer { session.close() }
  await session.rememberNow()
  #expect(session.libraryFailure != nil)
  #expect(try library.state(for: session.p.primarySource.sha256) == session.p)
  try FileManager.default.removeItem(at: library.summaries)
  session.perform(.section)
  await session.rememberNow()
  #expect(session.libraryFailure == nil)
  #expect(try await Track.open(file, library: library).diskState == session.p)
}

@Test(arguments: [false, true]) @MainActor
func staleLibraryRowCannotDeleteNewerEdits(changedPackage: Bool) async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let library = Library(folder: dir.appending(path: "Library"))
  let shelf = Shelf(library)
  let file = dir.appending(path: "Song.wav")
  try fixture(2).write(file)
  _ = try await practice(file, in: dir, shelf: shelf)
  await shelf.reload()
  let entry = try #require(shelf.entries.first)
  let original = try #require(try library.state(for: entry.id))
  var current = original
  var row = entry.summary
  if changedPackage {
    // A marker can change without any visible change to the row.
    current.markers.append(Marker(.section, "Coda", 48000))
    try PackageStore.save(current, to: library.package(for: entry.id), replacing: original)
  } else {
    row.title = "Renamed"
    try library.write(row)
  }
  shelf.remove(entry)
  #expect(shelf.entries.count == 1)
  await shelf.settled()
  #expect(try library.state(for: entry.id) == current)
  #expect(shelf.entries.first?.summary == row)
  #expect(shelf.removalFailure != nil)
  shelf.remove(try #require(shelf.entries.first))
  await shelf.settled()
  #expect(shelf.entries.isEmpty && shelf.removalFailure == nil)
}

@Test @MainActor func undoWhileASaveIsQueuedPersistsTheRevertedState() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "Song.wav")
  try fixture(2).write(file)
  let library = Library(folder: dir.appending(path: "Library"))
  let track = try await Track.open(file, library: library)
  let memory = Memory(shelf: Shelf(library), track: track, project: nil)
  func enqueue(_ state: Project) {
    memory.note(state, timing: state.resolvedGrid, assets: [:], project: nil)
    memory.flush()
  }
  let original = track.project
  enqueue(original)
  await memory.settled()
  var edited = original
  edited.speedRatio = 0.9
  enqueue(edited)
  enqueue(original)
  await memory.settled()
  #expect(memory.failure == nil)
  #expect(try library.state(for: original.primarySource.sha256) == original)
}

/// Marking a beat or bar moves bar one too. The estimate then supplies only the tempo.
@Test(arguments: [Action.beat, .bar])
@MainActor func markedBarOneKeepsTempoEstimate(_ action: Action) async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "Song.wav")
  try clicks(bpm: 97).write(file)
  let recovery = dir.appending(path: "Recovery")
  let session = Session(
    try await Track.open(file), url: file, player: QuietPlayer(),
    recovery: RecoverySnapshot(in: recovery))
  session.undo.groupsByEvent = false
  let estimate = session.estimateTempo()
  session.frame = 500
  session.undo.beginUndoGrouping()
  session.perform(action)
  session.undo.endUndoGrouping()
  #expect(session.p.bpm == 120 && session.p.grid == 500)
  await estimate.value
  let marked = session.p
  #expect(abs(marked.bpm - 97) < 0.5 && marked.grid == 500 && marked.markers.count == 1)
  // A crash now has to bring back the tempo as well.
  let copy = try #require(
    FileManager.default.contentsOfDirectory(at: recovery, includingPropertiesForKeys: nil).first)
  #expect(try PackageStore.read(copy).bpm == marked.bpm)
  session.undo.undo()
  #expect(session.p.markers.isEmpty && session.p.bpm == marked.bpm && session.p.grid > 500)
  session.undo.redo()
  #expect(session.p == marked)
}

@Test @MainActor func tempoSetWhileEstimatingStays() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "Song.wav")
  try clicks(bpm: 97).write(file)
  let session = Session(
    try await Track.open(file), url: file, player: QuietPlayer(),
    recovery: RecoverySnapshot(in: dir.appending(path: "Recovery")))
  session.undo.groupsByEvent = false
  let estimate = session.estimateTempo()
  session.undo.beginUndoGrouping()
  session.setTempo(130, barOne: 4410)
  session.undo.endUndoGrouping()
  let chosen = session.p
  await estimate.value
  #expect(session.p == chosen)
  session.undo.undo()
  #expect(abs(session.p.bpm - 97) < 0.5 && session.p.grid > 0 && !session.dirty)
}

/// Other timing edits made while the tempo is estimated keep what they set, and take the rest from
/// the estimate when it arrives, as do undo and redo.
@Test(arguments: [
  "meter", "lock", "first bar", "bar at the start", "tempo", "tap", "double", "double and halve",
])
@MainActor func editsWhileEstimatingKeepTheEstimate(_ edit: String) async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "Song.wav")
  try clicks(bpm: 97).write(file)
  for undone in [false, true] {
    let session = Session(
      try await Track.open(file), url: file, player: QuietPlayer(),
      recovery: RecoverySnapshot(in: dir.appending(path: "Recovery")))
    session.undo.groupsByEvent = false
    let estimate = session.estimateTempo()
    session.undo.beginUndoGrouping()
    switch edit {
    case "meter": session.setMeter(Meter(3, 4))
    case "lock": session.lockBar(2, at: 90000)
    case "first bar": session.lockBar(1, at: 500)
    case "tempo": session.setTempo(121)
    case "tap": session.setTempo(121, barOne: 0)
    case "double": session.scaleBeats(doubling: true)
    case "double and halve":
      session.scaleBeats(doubling: true)
      session.scaleBeats(doubling: false)
    default:
      session.frame = 0
      session.perform(.bar)
    }
    session.undo.endUndoGrouping()
    #expect(session.undo.canUndo)
    if undone { session.undo.undo() }
    await estimate.value
    if undone { session.undo.redo() }
    func check() {
      let p = session.p
      switch edit {
      case "meter": #expect(abs(p.bpm - 97) < 0.5 && p.grid > 0 && p.resolvedGrid.meter == Meter(3, 4))
      case "lock":
        #expect(abs(p.bpm - 97) < 0.5 && p.grid > 0)
        #expect(p.resolvedGrid.beats.filter(\.isUserLocked).map(\.sourceFrame) == [90000])
      case "first bar":
        #expect(abs(p.bpm - 97) < 0.5 && p.grid == 500)
        #expect(p.resolvedGrid.beats.first { $0.barNumber == 1 }?.sourceFrame == 500)
      case "tempo": #expect(p.bpm == 121 && p.grid > 0)
      case "tap": #expect(p.bpm == 121 && p.grid == 0)
      // The player has heard the click and wants it twice as fast.
      case "double": #expect(p.bpm == 240 && p.grid > 0)
      case "double and halve": #expect(abs(p.bpm - 97) < 0.5 && p.grid > 0)
      default: #expect(abs(p.bpm - 97) < 0.5 && p.grid == 0 && p.markers.count == 1)
      }
    }
    check()
    session.undo.undo()
    #expect(abs(session.p.bpm - 97) < 0.5 && session.p.grid > 0 && !session.dirty)
    session.undo.redo()
    check()
  }
}

/// Doubling and halving cancel out, and then the estimate counts, whenever it arrives.
@Test(arguments: [[true, false], [false, true], [true, false, false, true]], [nil, Meter(3, 4)])
@MainActor func estimateArrivesWhileScaling(_ steps: [Bool], meter: Meter?) async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "Song.wav")
  try clicks(bpm: 97).write(file)
  let estimate = TempoEstimate.Result(bpm: 97, barOne: 24000)
  for arrival in 0...steps.count {
    let session = Session(
      try await Track.open(file), url: file, player: QuietPlayer(),
      recovery: RecoverySnapshot(in: dir.appending(path: "Recovery")))
    session.undo.groupsByEvent = false
    func grouped(_ change: () -> Void) {
      session.undo.beginUndoGrouping()
      change()
      session.undo.endUndoGrouping()
    }
    let start = session.p
    if let meter { grouped { session.setMeter(meter) } }
    var states = [Project]()
    for (i, doubling) in steps.enumerated() {
      if i == arrival { session.applyEstimate(estimate, startedWith: start) }
      states.append(session.p)
      grouped { session.scaleBeats(doubling: doubling) }
    }
    if arrival == steps.count { session.applyEstimate(estimate, startedWith: start) }
    let end = session.p
    #expect(end.bpm == 97 && end.grid == 24000 && end.resolvedGrid.meter == meter ?? .common)
    #expect(session.chosen.isEmpty && session.dirty == (meter != nil), "\(steps), \(arrival)")
    // The last step still has its own undo.
    session.undo.undo()
    if arrival < steps.count { #expect(session.p == states.last) }
    session.undo.redo()
    #expect(session.p == end && session.chosen.isEmpty)
  }
}

/// Analysis can place sections on the doubled beats before they are halved again.
@Test(arguments: [nil, Meter(3, 4)])
@MainActor func scalingBackKeepsSections(meter: Meter?) async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "Song.wav")
  try clicks(bpm: 97).write(file)
  let session = Session(
    try await Track.open(file), url: file, player: QuietPlayer(),
    recovery: RecoverySnapshot(in: dir.appending(path: "Recovery")))
  let start = session.p
  if let meter { session.setMeter(meter) }
  session.scaleBeats(doubling: true)
  session.applyEstimate(.init(bpm: 97, barOne: 24000), startedWith: start)
  #expect(session.p.bpm == 240)
  let bars = session.p.resolvedGrid.beats.filter(\.isDownbeat).map(\.sourceFrame)
  let end = session.p.primarySource.frameCount
  let cut = try #require(bars.first { $0 > end / 3 })
  session.edit {
    $0.sections = [
      SongSection(startFrame: 0, endFrame: cut, label: "A"),
      SongSection(startFrame: cut, endFrame: end, label: "B"),
    ]
    $0.a = 0
    $0.b = cut
    $0.loop = true
    $0.savedLoops = [SavedLoop("A", 0, cut)]
  }
  let before = session.p
  try #require(before.sections.count == 2 && before.savedLoops.count == 1)
  session.scaleBeats(doubling: false)
  #expect(session.p.bpm == 97 && session.p.grid == 24000)
  #expect(session.p.sections == before.sections && session.p.savedLoops == before.savedLoops)
  #expect(session.p.a == before.a && session.p.b == before.b)
  // The song can still be scaled either way.
  for doubling in [true, false, false, true] {
    #expect(session.p.canScaleBeats(doubling: doubling))
    session.scaleBeats(doubling: doubling)
    #expect(session.p.sections == before.sections && session.p.savedLoops == before.savedLoops)
  }
  #expect(session.p.bpm == 97 && session.p.grid == 24000)
}

/// Saving while the tempo is estimated doesn't make the provisional tempo final.
@Test @MainActor func savingWhileEstimatingKeepsTheEstimate() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "Song.wav")
  try clicks(bpm: 97).write(file)
  for meter in [nil, Meter(3, 4)] {
    let session = Session(
      try await Track.open(file), url: file, player: QuietPlayer(),
      recovery: RecoverySnapshot(in: dir.appending(path: "Recovery")))
    let start = session.p
    if let meter { session.setMeter(meter) }
    let saved = dir.appending(path: "\(UUID()).shed")
    try session.write(to: saved, copy: false)
    #expect(!session.dirty)
    session.applyEstimate(.init(bpm: 97, barOne: 24000), startedWith: start)
    #expect(session.p.bpm == 97 && session.p.grid == 24000 && session.dirty)
    #expect(session.p.resolvedGrid.meter == meter ?? .common)
    // Saved again without another edit.
    for _ in 0..<60 where session.dirty { try await Task.sleep(for: .milliseconds(100)) }
    #expect(!session.dirty)
    #expect(try PackageStore.read(saved) == session.p)
  }
}

/// A tempo that the list can't show doesn't hide the song.
@Test func summaryLeavesOutAnImpossibleTempo() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "Song.wav")
  try clicks(bpm: 97).write(file)
  var p = try await Track.open(file).project
  for (gap, bpm) in [(Int64(24000), 120.0), (4800, nil)] {
    p.beatGrid = try BeatGrid.detected(
      (0..<8).map { $0 * gap }, downbeats: [0], generator: "test", source: p.primarySource)
    let summary = Memory.summary(
      p, timing: p.resolvedGrid, waveform: [], opened: Date(), project: nil)
    #expect(summary.bpm == bpm.map { $0 * p.primarySource.sampleRate / 48000 })
  }
}

/// What the library and the recovery copy hold follows the estimate without another edit.
@Test @MainActor func estimateReachesTheLibraryAndRecoveryCopy() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "Song.wav")
  try clicks(bpm: 97).write(file)
  let library = Library(folder: dir.appending(path: "Library"))
  let shelf = Shelf(library)
  let kept = Session(
    try await Track.open(file, library: library), url: file, player: QuietPlayer(),
    recovery: RecoverySnapshot(in: dir.appending(path: "Kept")), shelf: shelf)
  let start = kept.p
  kept.frame = 500
  kept.perform(.bar)
  kept.applyEstimate(.init(bpm: 97, barOne: 24000), startedWith: start)
  #expect(kept.p.bpm == 97 && kept.p.grid == 500)
  // The write waits a second for edits to stop.
  for _ in 0..<50 where try library.state(for: start.primarySource.sha256) != kept.p {
    try await Task.sleep(for: .milliseconds(100))
    await shelf.settled()
  }
  #expect(try library.state(for: start.primarySource.sha256) == kept.p)

  let recovery = dir.appending(path: "Recovery")
  let session = Session(
    try await Track.open(file), url: file, player: QuietPlayer(),
    recovery: RecoverySnapshot(in: recovery))
  let first = session.p
  session.frame = 24000
  session.perform(.bar)
  session.edit { $0.markers = [] }
  #expect(session.dirty)
  session.applyEstimate(.init(bpm: 97, barOne: 24000), startedWith: first)
  #expect(!session.dirty)
  let left = (try? FileManager.default.contentsOfDirectory(atPath: recovery.path)) ?? []
  #expect(left.isEmpty)
}
