import Foundation

public enum PackageStore {
  private static func check(_ url: URL, directory: Bool, allowMissing: Bool = false) throws {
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
    try project.validate()
    return project
  }
  public static func save(_ project: Project, to root: URL, replacing previous: Project? = nil)
    throws
  {
    guard root.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
    let parent = open(root.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY)
    guard parent >= 0 else { throw CocoaError(.fileReadNoPermission) }
    defer { _ = close(parent) }
    guard flock(parent, LOCK_EX | LOCK_NB) == 0 else { throw CocoaError(.fileWriteUnknown) }
    defer { _ = flock(parent, LOCK_UN) }
    try write(project, to: root, replacing: previous)
  }
  private static func write(_ project: Project, to root: URL, replacing previous: Project?) throws {
    try project.validate()
    let fm = FileManager.default
    guard root.pathExtension.lowercased() == "shed" else {
      throw CocoaError(.fileWriteInvalidFileName)
    }
    try check(root, directory: true, allowMissing: true)
    if let previous {
      guard previous.id == project.id, try read(root) == previous else {
        throw CocoaError(.fileWriteFileExists)
      }
    } else {
      try fm.createDirectory(at: root, withIntermediateDirectories: false)
    }
    let dest = root.appendingPathComponent("project.json")
    try check(dest, directory: false, allowMissing: true)

    var cache = root.appendingPathComponent("cache", isDirectory: true)
    try check(cache, directory: true, allowMissing: true)
    if !fm.fileExists(atPath: cache.path) {
      try fm.createDirectory(at: cache, withIntermediateDirectories: false)
    }
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try cache.setResourceValues(values)
    let tmp = root.appendingPathComponent(".\(UUID().uuidString).tmp")
    let data = try JSONEncoder().encode(project)
    guard data.count <= 16 * 1024 * 1024 else { throw CocoaError(.fileWriteOutOfSpace) }
    try data.write(to: tmp, options: .withoutOverwriting)
    defer { try? fm.removeItem(at: tmp) }
    if previous != nil {
      _ = try fm.replaceItemAt(dest, withItemAt: tmp)
    } else {
      try fm.moveItem(at: tmp, to: dest)
    }
  }
}
