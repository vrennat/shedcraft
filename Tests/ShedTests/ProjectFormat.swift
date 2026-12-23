import Foundation
import ShedAudio
import ShedCore
import Testing

@testable import ShedApp

struct ProjectFormatTests {
  private let future = Data(#"{"schemaVersion":42,"stems":"changed format"}"#.utf8)

  private func package(_ dir: URL, _ data: Data, name: String = "Song") throws -> URL {
    let root = dir.appending(path: name + ".shed")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try data.write(to: root.appending(path: "project.json"))
    return root
  }

  // Written with the ShedCore of v0.1.0 (2) and v0.1.1 (3), a synthetic source and a three-byte
  // bookmark.
  private func original(_ version: Int = 2) throws -> Data {
    try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().appending(path: "Fixtures/project-v\(version).json"))
  }

  private func version(_ data: Data) throws -> Int? {
    (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["schemaVersion"] as? Int
  }

  @Test func upgradeFormatThreeOnSave() throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let data = try original(3)
    let root = try package(dir, data)
    let json = root.appending(path: "project.json")
    let p = try PackageStore.read(root)
    #expect(p.schemaVersion == 4)
    #expect(p.automaticParts == [.bass, .other, .horns] && p.stems[2].gainDB == -4)
    #expect(p.sections.map(\.startFrame) == [0, 24000, 48000] && p.savedLoops.count == 2)
    let grid = try #require(p.beatGrid)
    #expect(grid.beats.count == 8 && grid.beats.allSatisfy(\.isSteady))
    #expect(try Data(contentsOf: json) == data)
    var edited = p
    try edited.scaleBeats(doubling: false)
    try PackageStore.save(edited, to: root, replacing: p)
    #expect(try PackageStore.read(root) == edited)
    #expect(try Data(contentsOf: root.appending(path: "project-v3.json")) == data)
  }

  // 0.1.1 takes both for damage, sets the song aside and starts a new mix. Format 4 makes it
  // ask for an update instead.
  @Test func whatVersion011CannotReadIsFormatFour() throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    var p = try PackageStore.read(package(dir, original(3)))
    p.stems.removeAll { $0.kind == .other }
    p.automaticParts = p.stems.map(\.kind)
    let source = p.primarySource
    let frames = (0..<8).map { Int64($0) * 12000 }
    p.beatGrid = try BeatGrid.detected(
      frames, downbeats: [0, 48000], unsteady: [12000], generator: "test", source: source)
    let root = dir.appending(path: "New.shed")
    try PackageStore.save(p, to: root)
    let data = try Data(contentsOf: root.appending(path: "project.json"))
    #expect(try version(data) == 4)
    #expect(try PackageStore.read(root) == p)
    // Builds between 0.1.1 and this one saved the same content as format 3.
    var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    object["schemaVersion"] = 3
    let interim = try package(
      dir, JSONSerialization.data(withJSONObject: object), name: "Interim")
    #expect(try PackageStore.read(interim) == p)
  }

  @Test func upgradeOnSave() throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let data = try original()
    let root = try package(dir, data)
    let json = root.appending(path: "project.json")
    let backup = root.appending(path: "project-v2.json")
    let p = try PackageStore.read(root)
    #expect(p.schemaVersion == 4)
    #expect(p.separationModel == .four && p.stems.count == 4)
    #expect(p.stems[1].gainDB == -3 && p.practice?.target == .bass)
    #expect(p.noteParts[.bass]?.first?.key == 33 && p.sections.first?.isUserEdited == true)
    #expect(p.savedLoops.first?.name == "Riff" && p.loop)
    #expect(try Data(contentsOf: json) == data)
    #expect(!FileManager.default.fileExists(atPath: backup.path))
    var edited = p
    edited.speedRatio = 0.7
    try PackageStore.save(edited, to: root, replacing: p)
    #expect(try PackageStore.read(root) == edited)
    #expect(try JSONDecoder().decode(Project.self, from: Data(contentsOf: json)).schemaVersion == 4)
    try PackageStore.save(p, to: root, replacing: edited)
    #expect(try PackageStore.read(root) == p)
    #expect(try Data(contentsOf: backup) == data)
  }

  @Test func keepsPreviewAutoAndSectionEdits() throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let legacy = try package(dir, original())
    var p = try PackageStore.read(legacy)
    p.splitAtPlayhead(24000)
    let hash = p.primarySource.sha256
    p.stems = [
      StemTrack(kind: .bass, generator: StemTrack.megaID, source: hash, hash: hash),
      StemTrack(kind: .other, generator: StemTrack.residualID, source: hash, hash: hash),
      StemTrack(kind: .horns, generator: StemTrack.megaID, source: hash, hash: hash),
    ]
    p.automaticParts = p.stems.map(\.kind)
    p.fixedLoopRange = true
    p.savedLoops.append(SavedLoop("Solo", 24000, 48000, fixedRange: true))
    let data = try formatTwo(p)
    let preview = try package(dir, data, name: "Preview")
    let migrated = try PackageStore.read(preview)
    #expect(migrated == p && migrated.manualSectionLayout == true)
    let copy = dir.appending(path: "New.shed")
    try PackageStore.save(migrated, to: copy)
    #expect(try PackageStore.read(copy) == p)
    #expect(try Data(contentsOf: preview.appending(path: "project.json")) == data)
    #expect(!FileManager.default.fileExists(atPath: copy.appending(path: "project-v2.json").path))
  }

  @Test @MainActor func newerLibraryCannotBecomeANewSong() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let library = Library(folder: dir.appending(path: "Library"))
    let song = dir.appending(path: "Song.wav")
    try fixture().write(song)
    let track = try await Track.open(song, library: library)
    let p = track.project
    let root = library.package(for: p.primarySource.sha256)
    let json = root.appending(path: "project.json")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try future.write(to: json)
    await #expect(throws: ProjectFormatError.newer(42)) { try await Track.open(song, library: library) }
    let summary = Memory.summary(p, timing: p.resolvedGrid, waveform: [], opened: Date(), project: nil)
    var previous: Project?
    #expect(throws: ProjectFormatError.newer(42)) {
      try library.remember(p, replacing: &previous, track: track, assets: [:], summary: summary)
    }
    #expect(previous == nil && library.entries().isEmpty)
    #expect(try Data(contentsOf: json) == future)
  }

  @Test func checkFormatBeforeDecodingFields() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let cases: [(Data, ProjectFormatError)] = [
      (future, .newer(42)), (Data(#"{"schemaVersion":1}"#.utf8), .unsupported(1)),
      (Data("{}".utf8), .invalidVersion), (Data(#"{"schemaVersion":0}"#.utf8), .invalidVersion),
      (Data(#"{"schemaVersion":"3"}"#.utf8), .invalidVersion),
      (Data(#"{"schemaVersion":3.5}"#.utf8), .invalidVersion),
    ]
    for (index, item) in cases.enumerated() {
      let (data, error) = item
      let root = try package(dir, data, name: String(index))
      await #expect(throws: error) { try await Track.open(root) }
      #expect(try Data(contentsOf: root.appending(path: "project.json")) == data)
      #expect(!FileManager.default.fileExists(atPath: root.appending(path: "cache").path))
    }
    #expect(ProjectFormatError.newer(42).localizedDescription.contains("Update Shedcraft"))
  }

  @Test func interruptedUpgradeAndBackupCollision() throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let data = try original()
    let root = try package(dir, data)
    let json = root.appending(path: "project.json")
    let backup = root.appending(path: "project-v2.json")
    let p = try PackageStore.read(root)
    try future.write(to: backup)
    try PackageStore.save(p, to: root, replacing: p)
    #expect(try Data(contentsOf: backup) == future)
    let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
    let second = try #require(files.first { $0.lastPathComponent.hasPrefix("project-v2-") })
    #expect(try Data(contentsOf: second) == data)
    // Interrupted after that backup, and tried again.
    try data.write(to: json)
    try PackageStore.save(p, to: root, replacing: p)
    let again = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
    #expect(again.count == files.count)
    // A retry may see the backup already published, but the old project still live.
    try data.write(to: json)
    try data.write(to: backup)
    try PackageStore.save(p, to: root, replacing: p)
    #expect(try Data(contentsOf: backup) == data)
    #expect(try Data(contentsOf: json) != data)
  }

  /// Most disks treat these as the same name.
  @Test func backupNameInOtherCapitals() throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let data = try original()
    let root = try package(dir, data)
    let p = try PackageStore.read(root)
    let taken = root.appending(path: "Project-v2.JSON")
    try future.write(to: taken)
    try PackageStore.save(p, to: root, replacing: p)
    #expect(try Data(contentsOf: taken) == future)
    let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
    #expect(files.contains { (try? Data(contentsOf: $0)) == data })
    #expect(try PackageStore.read(root) == p)
  }

  @Test func concurrentUpgradeStopsSave() throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let root = try package(dir, original())
    let json = root.appending(path: "project.json")
    let p = try PackageStore.read(root)
    #expect(throws: ProjectFormatError.newer(42)) {
      try PackageStore.save(p, to: root, replacing: p) { _ in
        try future.write(to: json, options: .atomic)
      }
    }
    #expect(try Data(contentsOf: json) == future)
    #expect(!FileManager.default.fileExists(atPath: root.appending(path: "project-v2.json").path))
    #expect(throws: ProjectFormatError.newer(42)) {
      try PackageStore.save(p, to: root, replacing: p) { _ in Issue.record("Touched the cache") }
    }
  }

  @Test func mixedRecoveryVersions() throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let newer = try package(dir, future, name: UUID().uuidString)
    let supported = try package(dir, original(), name: UUID().uuidString)
    var warnings = [ProjectFormatError]()
    let pending = try RecoverySnapshot.pending(in: dir) { warnings.append($0) }
    #expect(warnings == [.newer(42)])
    #expect(pending.count == 1)
    var recovered = try #require(pending.first)
    #expect(recovered.url.lastPathComponent == supported.lastPathComponent)
    var p = try #require(recovered.state)
    #expect(p.schemaVersion == 4 && p.loop)
    p.speedRatio = 0.8
    try recovered.update(p, assets: [:])
    #expect(try PackageStore.read(supported) == p)
    try recovered.discard()
    #expect(try Data(contentsOf: newer.appending(path: "project.json")) == future)
  }

  @Test @MainActor func libraryUpgradeAndFutureRemoval() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let library = Library(folder: dir.appending(path: "Library"))
    let song = dir.appending(path: "Song.wav")
    try fixture().write(song)
    let track = try await Track.open(song)
    var p = track.project
    p.savedLoops = [SavedLoop("Chorus", 100, 8800)]
    let root = library.package(for: p.primarySource.sha256)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let json = root.appending(path: "project.json")
    let data = try formatTwo(p)
    try data.write(to: json)
    let opened = try await Track.open(song, library: library)
    #expect(opened.diskState == p)
    var previous = opened.diskState
    p.speedRatio = 0.75
    let summary = Memory.summary(p, timing: p.resolvedGrid, waveform: [], opened: Date(), project: nil)
    try library.remember(p, replacing: &previous, track: opened, assets: [:], summary: summary)
    #expect(try Data(contentsOf: root.appending(path: "project-v2.json")) == data)
    #expect(try library.state(for: p.primarySource.sha256) == p)
    try future.write(to: json)
    let entry = try #require(library.entries().first)
    #expect(throws: ProjectFormatError.newer(42)) { try library.forget(entry) }
    #expect(try Data(contentsOf: json) == future)
    #expect(library.entries().count == 1)
  }

  private func formatTwo(_ project: Project) throws -> Data {
    var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(project))
      as? [String: Any])
    object["schemaVersion"] = 2
    return try JSONSerialization.data(withJSONObject: object)
  }

  #if !SHED_PREVIEW
  @Test @MainActor func uneditedOpenAndRealAutosave() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let song = dir.appending(path: "Song.wav")
    try fixture().write(song)
    let p = try await Track.open(song).project
    let data = try formatTwo(p)
    let root = try package(dir, data)
    let json = root.appending(path: "project.json")
    let s = Session(try await Track.open(root), url: root, player: SilentTransport(),
      recovery: RecoverySnapshot(in: dir.appending(path: "Recovery")))
    defer { s.close() }
    #expect(!s.dirty && s.p == p)
    #expect(try Data(contentsOf: json) == data)
    s.edit { $0.splitAtPlayhead(24000) }
    let deadline = ContinuousClock.now + .seconds(6)
    while s.dirty, .now < deadline { try await Task.sleep(for: .milliseconds(100)) }
    #expect(!s.dirty && s.p.manualSectionLayout == true)
    #expect(try Data(contentsOf: root.appending(path: "project-v2.json")) == data)
    #expect(try await Track.open(root).project == s.p)
  }
  #endif

  @Test @MainActor func recentsCannotConfuseARecordingWithAProject() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let library = Library(folder: dir.appending(path: "Library"))
    let song = dir.appending(path: "Song.wav")
    try fixture().write(song)
    let track = try await Track.open(song)
    let p = track.project
    var previous: Project?
    let summary = Memory.summary(p, timing: p.resolvedGrid, waveform: [], opened: Date(), project: nil)
    try library.remember(p, replacing: &previous, track: track, assets: [:], summary: summary)
    var row = try #require(library.entries().first?.summary)
    row.origin = .project
    let file = library.folder.appending(path: "Entries/\(row.key).json")
    try JSONEncoder().encode(row).write(to: file)
    #expect(library.entries().isEmpty)
    let bookmark = try package(dir, future)
    let project = Memory.summary(p, timing: p.resolvedGrid, waveform: [], opened: Date(), project: bookmark)
    try library.remember(project: bookmark, id: p.id, summary: project)
    let root = library.package(for: "p-" + p.id.uuidString)
    try FileManager.default.copyItem(at: bookmark, to: root)
    let entry = try #require(library.entries().first(where: { $0.id.hasPrefix("p-") }))
    try library.forget(entry)
    #expect(try Data(contentsOf: root.appending(path: "project.json")) == future)
  }

  @Test func oversizedDocumentsStayInPlace() throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let library = Library(folder: dir.appending(path: "Library"))
    let hash = String(repeating: "a", count: 64)
    let root = library.package(for: hash)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appending(path: "project.json")
    try future.write(to: file)
    let handle = try FileHandle(forWritingTo: file)
    try handle.truncate(atOffset: 16 * 1024 * 1024 + 1)
    try handle.close()
    #expect(throws: ProjectFormatError.tooLarge) { try library.state(for: hash) }
  }

  @Test @MainActor func incompatibleRecoveryDoesNotBlockFinder() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    _ = try package(dir, future, name: UUID().uuidString)
    let shelf = Shelf(Library(folder: dir))
    let document = PracticeDocument(shelf: shelf, youtube: YouTubeImport())
    document.window.isReleasedWhenClosed = false
    document.offerRecovery(in: dir)
    #expect(!document.loading)
    #expect(shelf.recoveryNotice?.errors == [.newer(42)])
    _ = try package(dir, future, name: UUID().uuidString)
    document.offerRecovery(in: dir)
    #expect(!document.loading && shelf.recoveryNotice?.errors.count == 2)
    _ = await document.quit().value
  }
}
