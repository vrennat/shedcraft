import Foundation

public enum ProjectFormatError: LocalizedError, Equatable {
  case newer(Int), unsupported(Int), invalidVersion, tooLarge

  public var errorDescription: String? {
    switch self {
    case .newer(let version):
      "This project uses format \(version). Update Shedcraft to open it."
    case .unsupported(let version):
      "This project uses an older format (\(version)). Open it with the version of Shedcraft that created it."
    case .invalidVersion:
      "This project has no valid format version. Try opening a backup."
    case .tooLarge:
      "This project’s metadata is too large for this version of Shedcraft."
    }
  }
}

/// Read the version before interpreting any field whose shape may have changed.
/// Migrations must be deterministic. Saves decode the original again to detect conflicts.
private struct ProjectDocument: Decodable {
  let version: Int
  let project: Project

  private enum Header: CodingKey { case schemaVersion }

  init(from decoder: any Decoder) throws {
    let header = try decoder.container(keyedBy: Header.self)
    guard let version = try? header.decode(Int.self, forKey: .schemaVersion), version > 0 else {
      throw ProjectFormatError.invalidVersion
    }
    self.version = version
    switch version {
    case Project.currentSchemaVersion:
      project = try Project(from: decoder)
    case 2, 3:
      // 0.1.0 (2) used fixed layouts. 0.1.1 (3) always had Other in an Auto mix and took every
      // beat for a steady one. The fields added since are optional. Keep any of them already
      // present in pre-release projects.
      var upgraded = try Project(from: decoder)
      upgraded.schemaVersion = Project.currentSchemaVersion
      project = upgraded
    case let newer where newer > Project.currentSchemaVersion:
      throw ProjectFormatError.newer(newer)
    default:
      throw ProjectFormatError.unsupported(version)
    }
    try project.validate()
  }
}

public enum PackageStore {
  private static let metadataLimit = 16 * 1024 * 1024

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
  private static func metadata(_ file: URL) throws -> Data {
    try check(file, directory: false)
    let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize
    guard let size, size <= metadataLimit else { throw ProjectFormatError.tooLarge }
    return try Data(contentsOf: file)
  }

  private static func document(_ root: URL) throws -> (contents: ProjectDocument, data: Data) {
    try check(root, directory: true)
    let data = try metadata(root.appendingPathComponent("project.json"))
    return (try JSONDecoder().decode(ProjectDocument.self, from: data), data)
  }

  public static func read(_ root: URL) throws -> Project {
    try document(root).contents.project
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
    func checkOwner() throws -> (version: Int, data: Data)? {
      var opened = stat()
      var named = stat()
      guard fstat(dir, &opened) == 0, lstat(root.path, &named) == 0,
        opened.st_dev == named.st_dev, opened.st_ino == named.st_ino
      else { throw CocoaError(.fileWriteFileExists) }
      guard let previous else { return nil }
      let saved = try document(root)
      guard previous.id == project.id, saved.contents.project == previous else {
        throw CocoaError(.fileWriteFileExists)
      }
      return (saved.contents.version, saved.data)
    }
    let original = try checkOwner()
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
    guard data.count <= metadataLimit else { throw ProjectFormatError.tooLarge }
    func verifyOwner() throws {
      guard try checkOwner()?.data == original?.data else { throw CocoaError(.fileWriteFileExists) }
    }
    // Cache files have immutable stem IDs. Preserve only the exact pre-upgrade JSON.
    if let original, original.version < Project.currentSchemaVersion {
      let base = "project-v\(original.version)"
      // Most disks ignore case, so a name in other capitals is taken too.
      let backups = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).filter {
        let name = $0.lastPathComponent.lowercased()
        return name == base + ".json" || (name.hasPrefix(base + "-") && name.hasSuffix(".json"))
      }
      // Retry an interrupted save without duplicating its backup. A user who restored
      // and edited an old project can upgrade again without losing either revision.
      if !backups.contains(where: { (try? metadata($0)) == original.data }) {
        let taken = backups.contains { $0.lastPathComponent.lowercased() == base + ".json" }
        let name = taken ? "\(base)-\(UUID().uuidString).json" : base + ".json"
        try publish(original.data, as: name, in: dir, replace: false, beforeCommit: verifyOwner)
      }
    }
    try publish(data, as: "project.json", in: dir, replace: previous != nil, beforeCommit: verifyOwner)
  }

  private static func publish(
    _ data: Data, as name: String, in dir: Int32, replace: Bool, beforeCommit: () throws -> Void
  ) throws {
    let tmp = ".\(UUID().uuidString).tmp"
    let file = openat(dir, tmp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
    guard file >= 0 else { throw CocoaError(.fileWriteUnknown) }
    defer { unlinkat(dir, tmp, 0) }
    let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
    try handle.write(contentsOf: data)
    try handle.close()
    try beforeCommit()
    guard
      renameatx_np(dir, tmp, dir, name, replace ? 0 : UInt32(RENAME_EXCL)) == 0
    else { throw CocoaError(.fileWriteUnknown) }
  }
}
