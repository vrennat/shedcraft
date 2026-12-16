import Foundation
import ShedCore

/// What the opening screen shows for one song. Recordings keep their analysis and
/// practice state in a package of the project format; saved projects keep theirs
/// in the project and are only listed here.
public struct LibrarySummary: Codable, Equatable, Sendable {
  public static let currentFormat = 1
  public enum Origin: String, Codable, Sendable { case file, youtube, project }
  public var format = Self.currentFormat
  /// The recording's SHA-256, or `p-` and the project ID. Names the entry's files.
  public internal(set) var key = ""
  public var title: String
  public var origin: Origin
  /// Opens the recording, or the project for a project entry.
  public internal(set) var bookmark = Data()
  public internal(set) var securityScoped = false
  public var opened: Date
  /// The whole song's peaks, 0–255.
  public var waveform: [UInt8]
  /// The loop being practiced, as fractions of the song.
  public var loop: ClosedRange<Double>?
  public var musicalKey: String?
  public var bpm: Double?
  public var seconds: Double
  public var leftOff: String

  public init(
    title: String, origin: Origin, opened: Date, waveform: [UInt8], loop: ClosedRange<Double>?,
    musicalKey: String?, bpm: Double?, seconds: Double, leftOff: String
  ) {
    self.title = title
    self.origin = origin
    self.opened = opened
    self.waveform = waveform
    self.loop = loop
    self.musicalKey = musicalKey
    self.bpm = bpm
    self.seconds = seconds
    self.leftOff = leftOff
  }
}

extension LibrarySummary {
  /// Everything the opening screen shows is in a range it can draw. Entries come
  /// from disk, so anything else is skipped rather than trusted.
  var isValid: Bool {
    let year = 365.25 * 86400
    return (origin == .project) == key.hasPrefix("p-")
      && (0...(24 * 3600)).contains(seconds) && seconds.isFinite
      && bpm.map { $0.isFinite && (20...400).contains($0) } ?? true
      && loop.map {
        $0.lowerBound.isFinite && $0.upperBound.isFinite && $0.lowerBound >= 0
          && $0.upperBound <= 1
      } ?? true
      && opened.timeIntervalSinceReferenceDate.isFinite
      && (-year...(500 * year)).contains(opened.timeIntervalSinceReferenceDate)
      && waveform.count <= 4096 && title.count <= 1000 && leftOff.count <= 1000
  }
}

/// A list refresh needs only file metadata, even for songs with large scores.
/// Atomic replacement changes the inode, an in-place edit changes the timestamps.
private enum LibraryVersion: Equatable, Sendable {
  case missing
  case present(dev_t, ino_t, off_t, time_t, Int, time_t, Int)

  init?(_ url: URL) {
    var info = Darwin.stat()
    guard lstat(url.path, &info) == 0 else {
      guard errno == ENOENT else { return nil }
      self = .missing
      return
    }
    self = .present(
      info.st_dev, info.st_ino, info.st_size, info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec,
      info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec)
  }
}

public struct LibraryEntry: Sendable, Identifiable {
  public let summary: LibrarySummary
  /// The file to open, or nil when it can no longer be found.
  public let location: URL?
  public var id: String { summary.key }
  fileprivate let summaryVersion: LibraryVersion
  fileprivate let projectVersion: LibraryVersion
}

public struct Library: Sendable {
  public let folder: URL
  public init(folder: URL) { self.folder = folder }

  /// Tests and development builds never touch the installed app's library.
  public static func standard() -> Library {
    #if SHED_PREVIEW
    return Library(folder: URL.applicationSupportDirectory.appending(path: "Shedcraft/Library (Auto preview)"))
    #else
    #if DEBUG
      let debug = true
    #else
      let debug = false
    #endif
    let process = ProcessInfo.processInfo
    let testing =
      process.environment["XCTestConfigurationFilePath"] != nil
      || (process.arguments + Bundle.allBundles.map(\.bundlePath)).contains { $0.contains(".xctest") }
    return Library(
      folder: folder(
        environment: ProcessInfo.processInfo.environment, bundle: Bundle.main.bundleURL,
        debug: debug, testing: testing))
    #endif
  }

  static func folder(environment: [String: String], bundle: URL, debug: Bool, testing: Bool)
    -> URL
  {
    if testing {
      return FileManager.default.temporaryDirectory.appending(
        path: "Shedcraft tests \(ProcessInfo.processInfo.processIdentifier)/Library")
    }
    if let path = environment["SHED_LIBRARY"], path.hasPrefix("/") {
      return URL(fileURLWithPath: path, isDirectory: true)
    }
    let support = URL.applicationSupportDirectory.appending(path: "Shedcraft")
    let installed = !debug && bundle.pathExtension == "app"
    return support.appending(path: installed ? "Library" : "Library (development)")
  }

  var songs: URL { folder.appending(path: "Songs", directoryHint: .isDirectory) }
  var summaries: URL { folder.appending(path: "Entries", directoryHint: .isDirectory) }

  public func package(for hash: String) -> URL { songs.appending(path: hash + ".shed") }

  /// Incompatible packages must never take the fresh-import or set-aside path.
  public func state(for hash: String) throws -> Project? {
    guard Self.valid(hash) else { return nil }
    do {
      let project = try PackageStore.read(package(for: hash))
      return project.primarySource.sha256 == hash ? project : nil
    } catch let error as ProjectFormatError {
      throw error
    } catch {
      return nil
    }
  }

  /// Replace only what this session opened or last saved. The package may
  /// succeed even if writing its summary fails, so advance the version first.
  public func remember(
    _ state: Project, replacing previous: inout Project?, track: Track, assets: [UUID: StemAsset],
    summary: LibrarySummary
  ) throws {
    try prepare()
    let hash = state.primarySource.sha256
    let root = package(for: hash)
    if previous == nil && FileManager.default.fileExists(atPath: root.path) {
      try withSongsLocked {
        // Preserve unreadable old entries. A readable song appeared after open
        // in another instance and must stay where that instance saved it.
        guard try self.state(for: hash) == nil else { throw CocoaError(.fileWriteFileExists) }
        try setAside(root)
      }
    }
    if previous != state {
      try track.save(state, to: root, replacing: previous, assets: assets)
      previous = state
    }
    var summary = summary
    summary.key = hash
    summary.bookmark = state.primarySource.bookmark
    summary.securityScoped = state.primarySource.securityScoped
    // Another instance can save or remove the package between publishing
    // project.json and listing it. Never publish a stale row over its work.
    try withSongsLocked {
      guard try PackageStore.read(root) == state else { throw CocoaError(.fileWriteFileExists) }
      try write(summary)
    }
  }

  /// Lists a saved project. Its state stays in the project.
  public func remember(project url: URL, id: UUID, summary: LibrarySummary) throws {
    try prepare()
    var summary = summary
    summary.key = "p-" + id.uuidString
    summary.bookmark = try url.bookmarkData(options: .withoutImplicitSecurityScope)
    summary.securityScoped = false
    try withSongsLocked { try write(summary) }
  }

  /// Saving a recording as a project retires its library copy only when the
  /// copy still belongs to this editor. A conflicting editor may need it.
  public func forgetIfUnchanged(_ previous: Project?) throws {
    guard let previous else { return }
    let hash = previous.primarySource.sha256
    try withSongsLocked {
      if try state(for: hash) == previous { try forget(hash) }
    }
  }

  /// Use the same directory lock as PackageStore.save for publication and removal.
  private func withSongsLocked(_ body: () throws -> Void) throws {
    let fd = open(songs.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
    defer { close(fd) }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw CocoaError(.fileWriteUnknown) }
    try body()
  }

  /// Only forget the version the user saw when choosing to remove this row.
  public func forget(_ entry: LibraryEntry) throws {
    try withSongsLocked {
      let summary = summaries.appending(path: entry.id + ".json")
      let project = package(for: entry.id).appending(path: "project.json")
      guard LibraryVersion(summary) == entry.summaryVersion,
        LibraryVersion(project) == entry.projectVersion
      else {
        throw CocoaError(.fileWriteFileExists, userInfo: [
          NSLocalizedDescriptionKey: "This song changed. Review its updated entry before removing it."
        ])
      }
      // A project row owns only the bookmark, never a package.
      if entry.id.hasPrefix("p-") {
        try FileManager.default.removeItem(at: summary)
      } else {
        _ = try state(for: entry.id)
        try forget(entry.id)
      }
    }
  }

  /// The recording and any saved project are left alone.
  private func forget(_ key: String) throws {
    guard Self.valid(key), !key.hasPrefix("p-") else { throw CocoaError(.fileWriteInvalidFileName) }
    let fm = FileManager.default
    for url in [package(for: key), summaries.appending(path: key + ".json")]
    where fm.fileExists(atPath: url.path) {
      try fm.removeItem(at: url)
    }
  }

  /// Every readable entry, most recently opened first. Anything else is skipped.
  public func entries() -> [LibraryEntry] {
    guard
      let files = try? FileManager.default.contentsOfDirectory(
        at: summaries, includingPropertiesForKeys: [.fileSizeKey])
    else { return [] }
    return files.compactMap { url -> LibraryEntry? in
      let key = url.deletingPathExtension().lastPathComponent
      guard url.pathExtension == "json", Self.valid(key),
        let version = LibraryVersion(url), version != .missing,
        let project = LibraryVersion(package(for: key).appending(path: "project.json")),
        let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 1 << 20,
        let data = try? Data(contentsOf: url),
        let summary = try? JSONDecoder().decode(LibrarySummary.self, from: data),
        summary.format == LibrarySummary.currentFormat, summary.isValid,
        summary.key == key, LibraryVersion(url) == version
      else { return nil }
      return LibraryEntry(
        summary: summary, location: Self.resolve(summary), summaryVersion: version,
        projectVersion: project)
    }.sorted { $0.summary.opened > $1.summary.opened }
  }

  func write(_ summary: LibrarySummary) throws {
    guard Self.valid(summary.key) else { throw CocoaError(.fileWriteInvalidFileName) }
    let data = try JSONEncoder().encode(summary)
    try data.write(to: summaries.appending(path: summary.key + ".json"), options: .atomic)
  }

  var setAsideFolder: URL { folder.appending(path: "Set aside", directoryHint: .isDirectory) }

  private func setAside(_ package: URL) throws {
    let fm = FileManager.default
    if !fm.fileExists(atPath: setAsideFolder.path) {
      try fm.createDirectory(
        at: setAsideFolder, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
    }
    let name = package.deletingPathExtension().lastPathComponent + " " + UUID().uuidString
    try fm.moveItem(at: package, to: setAsideFolder.appending(path: name + ".shed"))
  }

  private func prepare() throws {
    for url in [folder, songs, summaries] where !FileManager.default.fileExists(atPath: url.path) {
      try FileManager.default.createDirectory(
        at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
  }

  private static func valid(_ key: String) -> Bool {
    key.wholeMatch(of: /[0-9a-f]{64}/) != nil
      || (key.hasPrefix("p-") && UUID(uuidString: String(key.dropFirst(2))) != nil)
  }

  private static func resolve(_ summary: LibrarySummary) -> URL? {
    var stale = false
    let options: URL.BookmarkResolutionOptions =
      summary.securityScoped
      ? [.withSecurityScope, .withoutUI, .withoutMounting]
      : [.withoutImplicitStartAccessing, .withoutUI, .withoutMounting]
    guard
      let url = try? URL(
        resolvingBookmarkData: summary.bookmark, options: options, relativeTo: nil,
        bookmarkDataIsStale: &stale), url.isFileURL
    else { return nil }
    let accessed = summary.securityScoped && url.startAccessingSecurityScopedResource()
    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
    var directory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory),
      directory.boolValue == (summary.origin == .project)
    else { return nil }
    return url
  }
}
