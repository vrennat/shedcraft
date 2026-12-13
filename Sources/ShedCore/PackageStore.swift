import Foundation

public enum PackageStore {
  public static func check(_ url: URL, directory: Bool, allowMissing: Bool = false) throws {
    guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
    do {
      let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
      guard attrs[.type] as? FileAttributeType == (directory ? .typeDirectory : .typeRegular),
        directory || (attrs[.referenceCount] as? Int) == 1
      else { throw CocoaError(.fileReadCorruptFile) }
    } catch let error as CocoaError
      where allowMissing && [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code)
    {}
  }
  public static func read(_ root: URL) throws -> Project {
    try check(root, directory: true)
    let file = root.appendingPathComponent("project.json")
    try check(file, directory: false)
    let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize
    guard let size, size <= 16 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
    let project = try JSONDecoder().decode(Project.self, from: Data(contentsOf: file))
    try project.validate(readingLegacy: true)
    return project
  }
  public static func save(
    _ project: Project, to root: URL, replacing previous: Project? = nil,
    cacheFiles: (URL) throws -> Void = { _ in }
  )
    throws
  {
    guard root.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
    let parent = open(root.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY)
    guard parent >= 0 else { throw CocoaError(.fileReadNoPermission) }
    defer { _ = close(parent) }
    guard flock(parent, LOCK_EX | LOCK_NB) == 0 else { throw CocoaError(.fileWriteUnknown) }
    defer { _ = flock(parent, LOCK_UN) }
    guard root.pathExtension.lowercased() == "shed" else {
      throw CocoaError(.fileWriteInvalidFileName)
    }
    if previous != nil {
      try write(project, to: root, replacing: previous, cacheFiles: cacheFiles)
    } else {
      let stage = root.deletingLastPathComponent().appendingPathComponent(
        ".\(UUID().uuidString).shed")
      let fm = FileManager.default
      try fm.createDirectory(
        at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      defer { try? fm.removeItem(at: stage) }
      try write(project, to: stage, replacing: nil, cacheFiles: cacheFiles)
      guard
        renameatx_np(
          parent, stage.lastPathComponent, parent, root.lastPathComponent, UInt32(RENAME_EXCL)) == 0
      else { throw CocoaError(.fileWriteFileExists) }
    }
  }
  private static func write(
    _ project: Project, to root: URL, replacing previous: Project?, cacheFiles: (URL) throws -> Void
  ) throws {
    try project.validate()
    let fm = FileManager.default
    let dir = open(root.path, O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC)
    guard dir >= 0 else { throw CocoaError(.fileWriteNoPermission) }
    defer { close(dir) }
    func checkOwner() throws {
      var opened = stat()
      var named = stat()
      guard fstat(dir, &opened) == 0, lstat(root.path, &named) == 0,
        opened.st_dev == named.st_dev, opened.st_ino == named.st_ino
      else { throw CocoaError(.fileWriteFileExists) }
      if let previous {
        guard previous.id == project.id, try read(root) == previous else {
          throw CocoaError(.fileWriteFileExists)
        }
      }
    }
    try checkOwner()
    var cache = root.appendingPathComponent("cache", isDirectory: true)
    try check(cache, directory: true, allowMissing: true)
    if !fm.fileExists(atPath: cache.path) {
      try fm.createDirectory(at: cache, withIntermediateDirectories: false)
    }
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try cache.setResourceValues(values)
    try cacheFiles(cache)
    let data = try JSONEncoder().encode(project)
    guard data.count <= 16 * 1024 * 1024 else { throw CocoaError(.fileWriteOutOfSpace) }
    let tmp = ".\(UUID().uuidString).tmp"
    let file = openat(dir, tmp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
    guard file >= 0 else { throw CocoaError(.fileWriteUnknown) }
    defer { unlinkat(dir, tmp, 0) }
    let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
    try handle.write(contentsOf: data)
    try handle.close()
    try checkOwner()
    guard
      renameatx_np(dir, tmp, dir, "project.json", previous == nil ? UInt32(RENAME_EXCL) : 0) == 0
    else { throw CocoaError(.fileWriteUnknown) }
  }
}
