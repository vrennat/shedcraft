import Foundation
import ShedCore

// A private package per session. Never use the user's original project as
// a recovery destination, even if it still exists when the app relaunches.
public struct RecoverySnapshot: Sendable {
  #if SHED_PREVIEW
  public static let folder = URL.applicationSupportDirectory.appending(path: "Shedcraft/Recovery (Auto preview)")
  #else
  public static let folder = URL.applicationSupportDirectory.appending(path: "Shedcraft/Recovery")
  #endif
  public let url: URL
  public private(set) var state: Project?

  // Lock the package directory, whose identity survives atomic JSON swaps.
  // The kernel releases it on crash. A second instance skips live editors.
  private final class Lease: Sendable {
    let fd: Int32
    init?(_ url: URL) {
      let file = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      guard file >= 0 else { return nil }
      guard flock(file, LOCK_EX | LOCK_NB) == 0 else {
        close(file)
        return nil
      }
      fd = file
    }
    func owns(_ url: URL) -> Bool {
      var opened = stat()
      var named = stat()
      return fstat(fd, &opened) == 0 && lstat(url.path, &named) == 0
        && opened.st_ino == named.st_ino && opened.st_dev == named.st_dev
    }
    deinit { close(fd) }
  }
  private var lease: Lease?

  public init(in directory: URL = folder) {
    url = directory.appendingPathComponent(UUID().uuidString + ".shed")
  }

  private init(url: URL, state: Project, lease: Lease) {
    self.lease = lease
    self.url = url
    self.state = state
  }

  public static func pending(
    in folder: URL = folder, incompatible: (ProjectFormatError) -> Void = { _ in }
  ) throws -> [Self] {
    let fm = FileManager.default
    guard fm.fileExists(atPath: folder.path) else { return [] }
    try PackageStore.check(folder.deletingLastPathComponent(), directory: true)
    try PackageStore.check(folder, directory: true)
    let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    return files.compactMap { url in
      guard url.pathExtension == "shed",
        UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
        let lease = Lease(url)
      else { return nil }
      do {
        let project = try PackageStore.read(url)
        guard lease.owns(url) else { return nil }
        return Self(url: url, state: project, lease: lease)
      } catch let error as ProjectFormatError {
        incompatible(error)
      } catch {}
      return nil
    }
  }

  public mutating func update(_ project: Project, assets: [UUID: StemAsset]) throws {
    let folder = url.deletingLastPathComponent()
    let parent = folder.deletingLastPathComponent()
    let fm = FileManager.default
    for path in [parent, folder] {
      try PackageStore.check(path, directory: true, allowMissing: true)
      if !fm.fileExists(atPath: path.path) {
        try fm.createDirectory(
          at: path, withIntermediateDirectories: false,
          attributes: [.posixPermissions: 0o700])
      }
    }
    let last = state
    var owner = lease
    try PackageStore.save(project, to: url, replacing: last) { cache in
      let package = cache.deletingLastPathComponent()
      if last == nil { owner = Lease(package) }
      guard owner?.owns(package) == true else { throw CocoaError(.fileWriteFileExists) }
      // Only new immutable stem files need staging on an edit. Peaks
      // regenerate on open. Slider movements write just the project JSON.
      for stem in project.stems where last?.stems.contains(where: { $0.id == stem.id }) != true {
        if let asset = assets[stem.id] {
          guard asset.track.id == stem.id, asset.track.wavSHA256 == stem.wavSHA256
          else { throw CocoaError(.fileReadCorruptFile) }
          try asset.store(in: cache)
        }
      }
    }
    lease = owner
    state = project
  }

  public mutating func discard() throws {
    guard let state else { return }
    let folder = url.deletingLastPathComponent()
    try PackageStore.check(folder.deletingLastPathComponent(), directory: true)
    try PackageStore.check(folder, directory: true)
    guard lease?.owns(url) == true, try PackageStore.read(url) == state else {
      throw CocoaError(.fileWriteFileExists)
    }
    try FileManager.default.removeItem(at: url)
    self.state = nil
    lease = nil
  }
}
