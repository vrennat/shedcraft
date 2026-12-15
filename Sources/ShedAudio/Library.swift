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
  /// The loop being practised, as fractions of the song.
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
    return (0...(24 * 3600)).contains(seconds) && seconds.isFinite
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

public struct LibraryEntry: Sendable, Identifiable {
  public let summary: LibrarySummary
  /// The file to open, or nil when it can no longer be found.
  public let location: URL?
  public var id: String { summary.key }
}

public struct Library: Sendable {
  public let folder: URL
  public init(folder: URL) { self.folder = folder }

  /// Tests and development builds never touch the installed app's library.
  public static func standard() -> Library {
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

  /// The state a recording was left in, if it is remembered and still readable.
  public func state(for hash: String) -> Project? {
    guard Self.valid(hash), let project = try? PackageStore.read(package(for: hash)),
      project.primarySource.sha256 == hash
    else { return nil }
    return project
  }

  /// Keeps a recording's state, with its peaks and stems, and lists it.
  public func remember(
    _ state: Project, track: Track, assets: [UUID: StemAsset], summary: LibrarySummary
  ) throws {
    try prepare()
    let hash = state.primarySource.sha256
    let root = package(for: hash)
    var previous: Project?
    if FileManager.default.fileExists(atPath: root.path) {
      previous = try? PackageStore.read(root)
      // Unreadable, from an older format, or another session's state. Its stems and
      // state are kept aside rather than overwritten.
      if previous?.id != state.id {
        try setAside(root)
        previous = nil
      }
    }
    if previous != state { try track.save(state, to: root, replacing: previous, assets: assets) }
    var summary = summary
    summary.key = hash
    summary.bookmark = state.primarySource.bookmark
    summary.securityScoped = state.primarySource.securityScoped
    try write(summary)
  }

  /// Lists a saved project. Its state stays in the project.
  public func remember(project url: URL, id: UUID, summary: LibrarySummary) throws {
    try prepare()
    var summary = summary
    summary.key = "p-" + id.uuidString
    summary.bookmark = try url.bookmarkData(options: .withoutImplicitSecurityScope)
    summary.securityScoped = false
    try write(summary)
  }

  /// Removes a song from the list and the library's copy of its state. The
  /// recording and any saved project are left alone.
  public func forget(_ key: String) throws {
    guard Self.valid(key) else { throw CocoaError(.fileWriteInvalidFileName) }
    let fm = FileManager.default
    for url in [summaries.appending(path: key + ".json"), package(for: key)]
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
      guard url.pathExtension == "json",
        let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 1 << 20,
        let data = try? Data(contentsOf: url),
        let summary = try? JSONDecoder().decode(LibrarySummary.self, from: data),
        summary.format == LibrarySummary.currentFormat, summary.isValid,
        summary.key == url.deletingPathExtension().lastPathComponent
      else { return nil }
      return LibraryEntry(summary: summary, location: Self.resolve(summary))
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
