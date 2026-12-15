import Foundation
import ShedAudio
import Testing

@testable import ShedApp
@testable import ShedCore

private final class SpyPlayer: Transport {
  var renderFailed = false
  func poll(at time: Double) -> Position? { nil }
  var frame: Int64 = -1
  func send(_ p: Project, audio: StemAudio, tone: Bool, frame: Int64, playing: Int32) -> Bool {
    if frame >= 0 { self.frame = frame }
    return true
  }
}

@Test @MainActor func recoverBeforeDebounce() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appendingPathComponent("test.wav")
  try fixture().write(file)
  let root = dir.appendingPathComponent("Saved.shed")
  let folder = dir.appendingPathComponent("Recovery")
  let original = try await Track.open(file)
  try original.save(original.project, to: root)
  for url in [file, root] {
    let track = try await Track.open(url)
    let session = Session(
      track, url: url, player: SpyPlayer(), recovery: RecoverySnapshot(in: folder))
    session.select(100, 7000)
    for i in 0..<12 {
      session.edit { $0.markers.append(Marker(.beat, "Beat", Int64(i * 300))) }
    }
    let candidates = try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil)
    #expect(try RecoverySnapshot.pending(in: folder).isEmpty)
    #expect(candidates.count == 1)
    if let snapshot = candidates.first {
      let recovered = try await Track.open(snapshot)
      #expect(recovered.project == session.p)
    }
    #expect(try PackageStore.read(root) == original.project)
    session.edit { $0 = session.saved }
    #expect(!session.dirty)
    #expect(candidates.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
  }
}

@Test @MainActor func seekingAndPracticeSettingsStayOutOfUndo() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let url = dir.appendingPathComponent("test.wav")
  try fixture().write(url)
  let player = SpyPlayer()
  let session = Session(
    try await Track.open(url), url: url, player: player, recovery: RecoverySnapshot(in: dir))
  session.undo.groupsByEvent = false
  session.undo.removeAllActions()
  session.history.reset()
  session.undo.beginUndoGrouping()
  session.seek(4500)
  session.perform(.loop)
  session.edit { $0.speedRatio = 0.8 }
  session.edit { $0.semitones = 2 }
  session.undo.endUndoGrouping()
  #expect(session.history.past.isEmpty)
  #expect(session.undo.levelsOfUndo == 0)
  #expect(session.p.anchor == 4500 && session.p.speedRatio == 0.8)
}

@Test @MainActor func undoRestoresTheSongAndKeepsWhereYouAre() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let url = dir.appendingPathComponent("test.wav")
  try fixture().write(url)
  let session = Session(
    try await Track.open(url), url: url, player: SpyPlayer(), recovery: RecoverySnapshot(in: dir))
  session.undo.groupsByEvent = false
  session.undo.beginUndoGrouping()
  session.edit { $0.bpm = 100 }
  session.undo.endUndoGrouping()
  session.seek(4500)
  #expect(session.undo.undoMenuItemTitle == "Undo Tempo")
  #expect(session.history.past == ["Tempo"])
  session.undo.undo()
  #expect(session.p.bpm == Project.defaultBPM)
  #expect(session.p.anchor == 4500)
  #expect(session.history.past.isEmpty && session.history.future == ["Tempo"])
  session.undo.redo()
  #expect(session.p.bpm == 100 && session.history.past == ["Tempo"])
}

@Test @MainActor func dragIsOneUndoStep() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let url = dir.appendingPathComponent("test.wav")
  try fixture().write(url)
  let session = Session(
    try await Track.open(url), url: url, player: SpyPlayer(), recovery: RecoverySnapshot(in: dir))
  var held = false
  session.holding = { held }
  session.undo.groupsByEvent = false
  // One group per pointer event, as the run loop makes in the app.
  func edit(arriving: Bool = false, _ change: (inout Project) -> Void) {
    session.undo.beginUndoGrouping()
    session.edit(arriving: arriving, change)
    session.undo.endUndoGrouping()
  }
  // Each pointer movement arrives in its own run loop turn, as in the app.
  func turn() {
    RunLoop.current.run(until: Date().addingTimeInterval(0.01))
  }
  func drag(_ speeds: [Double]) {
    held = true
    for (index, speed) in speeds.enumerated() {
      // Only the first movement of a drag records, so only it opens a group.
      if index == 0 { edit { $0.bpm = speed } } else { session.edit { $0.bpm = speed } }
      turn()
    }
    held = false
    session.flushCheckpoint()
    turn()
  }
  drag([115, 110, 105])
  drag([100, 95])
  session.undo.undo()
  #expect(session.p.bpm == 105)
  session.undo.undo()
  #expect(session.p.bpm == 120)
  session.undo.redo()
  #expect(session.p.bpm == 105)
  session.undo.redo()
  #expect(session.p.bpm == 95)
}

@Test @MainActor func resultArrivingMidDragKeepsItsOwnUndoStep() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let url = dir.appendingPathComponent("test.wav")
  try fixture().write(url)
  let session = Session(
    try await Track.open(url), url: url, player: SpyPlayer(), recovery: RecoverySnapshot(in: dir))
  var held = false
  session.holding = { held }
  session.undo.groupsByEvent = false
  // One group per pointer event, as the run loop makes in the app.
  func edit(arriving: Bool = false, _ change: (inout Project) -> Void) {
    session.undo.beginUndoGrouping()
    session.edit(arriving: arriving, change)
    session.undo.endUndoGrouping()
  }
  func turn() {
    RunLoop.current.run(until: Date().addingTimeInterval(0.01))
  }
  held = true
  edit { $0.bpm = 90 }
  turn()
  edit(arriving: true) { $0.originalMix = true }
  turn()
  edit { $0.bpm = 80 }
  turn()
  held = false
  session.flushCheckpoint()
  turn()
  session.undo.undo()
  #expect(session.p.bpm == 90 && session.p.originalMix)
  session.undo.undo()
  #expect(session.p.bpm == 90 && !session.p.originalMix)
  session.undo.undo()
  #expect(session.p.bpm == 120 && !session.p.originalMix)
}

@Test @MainActor func recoveredCopyAndCleanup() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let song = fixture()
  let initial = try await makeProject(dir, song)
  let root = dir.appendingPathComponent("Saved.shed")
  let folder = dir.appendingPathComponent("Recovery")
  try PackageStore.save(initial, to: root)
  let track = try await Track.open(root)
  let stem = try StemAsset(song, kind: .bass, generator: "fixture", source: initial.primarySource)
  do {
    let session = Session(
      track, url: root, player: SpyPlayer(), recovery: RecoverySnapshot(in: folder))
    session.assets[stem.track.id] = stem
    session.edit { $0.stems = [stem.track] }
    #expect(try RecoverySnapshot.pending(in: folder).isEmpty)
    // Simulate termination without close or an opportunity for autosave.
    withExtendedLifetime(session) {}
  }
  let before = try #require(try RecoverySnapshot.pending(in: folder).first)
  let copy = try await Track.open(before.url)
  #expect(copy.assets[stem.track.id] != nil)
  let recovered = Session(copy, url: before.url, player: SpyPlayer(), recovery: before)
  #expect(recovered.dirty && recovered.location == nil)
  recovered.edit { $0.bpm = 167 }
  #expect(try PackageStore.read(before.url).bpm == 167)
  #expect(try PackageStore.read(root) == initial)
  recovered.close()
  #expect(!FileManager.default.fileExists(atPath: before.url.path))
  #expect(try RecoverySnapshot.pending(in: folder).isEmpty)

  let editor = Session(
    track, url: root, player: SpyPlayer(), recovery: RecoverySnapshot(in: folder))
  editor.edit { $0.cents = 13 }
  #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1)
  #expect(editor.save())
  #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
  #expect(try PackageStore.read(root).cents == 13)
  #expect(try RecoverySnapshot.pending(in: folder).isEmpty)
}

@Test func snapshotConflict() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let p = try await makeProject(dir, fixture())
  let folder = dir.appendingPathComponent("Recovery")
  var snapshot = RecoverySnapshot(in: folder)
  try snapshot.update(p, assets: [:])
  var newer = p
  newer.bpm += 1
  try PackageStore.save(newer, to: snapshot.url, replacing: p)
  #expect(throws: Error.self) { try snapshot.update(p, assets: [:]) }
  #expect(throws: Error.self) { try snapshot.discard() }
  #expect(try PackageStore.read(snapshot.url) == newer)
}

@Test @MainActor func draggingDefersTheRecoveryWrite() async throws {
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  let url = folder.appending(path: "test.wav")
  try fixture(1).write(url)
  let session = Session(
    try await Track.open(url), url: url, player: SpyPlayer(),
    recovery: RecoverySnapshot(in: folder.appending(path: "Recovery")))
  defer { session.close() }
  var held = true
  session.holding = { held }
  func written() -> Int {
    let files = try? FileManager.default.contentsOfDirectory(
      atPath: folder.appending(path: "Recovery").path)
    return files?.filter { $0.hasSuffix(".shed") }.count ?? 0
  }
  session.edit { $0.semitones = 2 }
  session.flushCheckpoint()
  #expect(written() == 0)
  held = false
  session.flushCheckpoint()
  #expect(written() == 1)
}

@Test @MainActor func saveCopyKeepsIndependentProjectIdentityAfterUndo() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "song.wav")
  try fixture().write(file)
  let first = dir.appending(path: "A.shed")
  let second = dir.appending(path: "B.shed")
  let s = Session(try await Track.open(file), url: file, player: SpyPlayer(),
    recovery: RecoverySnapshot(in: dir.appending(path: "Recovery")))
  defer { s.close() }
  try s.write(to: first, copy: false)
  let originalID = s.p.id
  s.undo.groupsByEvent = false
  s.undo.beginUndoGrouping()
  s.edit { $0.markers.append(Marker(.beat, "Solo", 10)) }
  s.undo.endUndoGrouping()
  try s.write(to: second, copy: true)
  let copyID = try PackageStore.read(second).id
  #expect(copyID != originalID)
  s.undo.undo()
  #expect(s.p.id == copyID && s.p.markers.isEmpty)
  try s.write(to: second, copy: false)
  #expect(try PackageStore.read(first).id == originalID)
  #expect(try PackageStore.read(second).id == copyID)
}

@Test @MainActor func cancelledSwitchKeepsRecoveryOfFailedFinalSave() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "track.wav")
  try fixture().write(file)
  let blocked = dir.appending(path: "Library")
  try Data().write(to: blocked)
  let snapshot = RecoverySnapshot(in: dir.appending(path: "Recovery"))
  let session = Session(try await Track.open(file), url: file, player: SpyPlayer(),
    recovery: snapshot, shelf: Shelf(Library(folder: blocked)))
  defer { session.close() }
  session.edit { $0.markers.append(Marker(.bar, "Test", 10)) }
  session.ask = { _ in .alertThirdButtonReturn }
  #expect(!(await session.release()))
  #expect(try PackageStore.read(snapshot.url) == session.p)
}

@Test @MainActor func closingProjectReleasesUndoManager() {
  weak var released: UndoManager?
  autoreleasepool {
    let manager = UndoManager()
    released = manager
    let log = UndoLog(manager)
    withExtendedLifetime(log) { #expect(released != nil) }
  }
  #expect(released == nil)
}

@Test @MainActor func equalizerScrollIsOneUndoStep() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "song.wav")
  try fixture().write(file)
  let session = Session(try await Track.open(file), url: file, player: SpyPlayer(),
    recovery: RecoverySnapshot(in: dir.appending(path: "Recovery")))
  defer { session.close() }
  let before = session.p.bands
  for time in [0.0, 0.02, 0.03, 1.0] {
    session.scrollWidth(slot: 1, factor: 1.1, at: time)
    // Let the run loop close the event group, as it does between wheel events.
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(session.history.past.count == 2)
  session.undo.undo()
  #expect(session.p.bands != before)
  session.undo.undo()
  #expect(session.p.bands == before)
}

@Test @MainActor func discardDuringSwitchIsFinal() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "track.wav")
  try fixture().write(file)
  let blocked = dir.appending(path: "Library")
  try Data().write(to: blocked)
  let shelf = Shelf(Library(folder: blocked))
  let session = Session(try await Track.open(file), url: file, player: SpyPlayer(),
    recovery: RecoverySnapshot(in: dir.appending(path: "Recovery")), shelf: shelf)
  session.holding = { true }
  session.edit { $0.markers.append(Marker(.bar, "Discarded", 10)) }
  var prompts = 0
  session.ask = { _ in
    prompts += 1
    try? FileManager.default.removeItem(at: blocked)
    return .alertSecondButtonReturn
  }
  #expect(await session.release())
  // A display timer can fire while a new song is still opening.
  session.holding = { false }
  session.flushCheckpoint()
  try await Task.sleep(for: .milliseconds(1200))
  session.close()
  await shelf.settled()
  #expect(prompts == 1)
  #expect(try shelf.library.state(for: session.p.primarySource.sha256) == nil)
}
