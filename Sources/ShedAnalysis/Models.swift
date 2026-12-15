import CryptoKit
import Foundation
import ShedCore

public enum ModelID: String, CaseIterable, Sendable {
  case demucs = "htdemucs_v4_4stem"
  case demucs6 = "htdemucs_v4_6stem"
  case roformer = "bs_roformer_sw_6stem"
  case pitch = "basic_pitch_0_4_0"
  case beats = "beat_this_final0"
}

extension SeparationModel {
  public var modelID: ModelID {
    switch self {
    case .four: .demucs
    case .six: .demucs6
    case .detailed: .roformer
    }
  }
}

public struct Model: Decodable, Sendable {
  public let id, displayName, sha256: String
  public let url: URL
  public let sizeBytes: Int

  public static func read(_ registry: URL, id: ModelID) throws -> Model {
    struct Registry: Decodable { let registryVersion: Int, models: [Model] }
    guard registry.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
    let list = try JSONDecoder().decode(Registry.self, from: Data(contentsOf: registry))
    guard list.registryVersion == 1, list.models.count == ModelID.allCases.count,
      Set(list.models.map(\.id)) == Set(ModelID.allCases.map(\.rawValue)),
      list.models.allSatisfy({ model in
        model.url.scheme == "https"
          && model.matchesSource
          && model.url.user == nil && model.url.password == nil && model.url.port == nil
          && model.sha256.utf8.count == 64 && model.sha256.allSatisfy(\.isHexDigit)
      }), let model = list.models.first(where: { $0.id == id.rawValue })
    else { throw CocoaError(.fileReadCorruptFile) }
    return model
  }

  private var matchesSource: Bool {
    guard let model = ModelID(rawValue: id),
      model == .roformer || (1...200_000_000).contains(sizeBytes)
    else { return false }
    return switch model {
    case .roformer:
      sizeBytes == 327_642_134
        && sha256 == "eb420c4fc20175fbfe9a7f32b8fef3ab1dd3a814915ae5db4b4ca29238519794"
        && url.absoluteString
          == "https://github.com/jonkubis/BS-ROFO-SW-Fixed-CoreML/releases/download/v0.1.0/BS-ROFO-SW-Fixed-CoreML-v0.1.0.zip"
    case .demucs6:
      url.host == "github.com"
        && url.path(percentEncoded: true).wholeMatch(
          of:
            #//vrennat/shedcraft/releases/download/[A-Za-z0-9_-][A-Za-z0-9._-]*/HTDemucs6\.mlpackage\.zip/#
        ) != nil
    case .pitch: url.host == "files.pythonhosted.org"
    case .beats, .demucs: url.host == "huggingface.co"
    }
  }

  func verify(_ data: Data) throws {
    guard data.count == sizeBytes,
      SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == sha256
    else { throw DownloadError.checksum }
  }
}

enum DownloadError: LocalizedError {
  case checksum, response
  var errorDescription: String? {
    switch self {
    case .checksum: "Model checksum failed. Download a fresh copy."
    case .response: "The model server returned unexpected data."
    }
  }
}

final class HTTPS: NSObject, URLSessionTaskDelegate {
  static func allowed(_ url: URL?) -> Bool {
    guard let url, url.scheme == "https", url.user == nil, url.password == nil,
      url.port == nil || url.port == 443, let host = url.host?.lowercased()
    else { return false }
    return host == "files.pythonhosted.org" || host == "huggingface.co"
      || host == "github.com" || host == "release-assets.githubusercontent.com"
      || host.hasSuffix(".huggingface.co") || host.hasSuffix(".hf.co")
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(Self.allowed(request.url) ? request : nil)
  }

  static func fetch(_ model: Model, _ range: Range<Int>) async throws -> Data {
    var request = URLRequest(url: model.url)
    request.setValue("bytes=\(range.lowerBound)-\(range.upperBound-1)", forHTTPHeaderField: "Range")
    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    let session = URLSession(configuration: .ephemeral, delegate: HTTPS(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let (stream, response) = try await session.bytes(for: request)
    guard let http = response as? HTTPURLResponse, allowed(http.url) else {
      throw DownloadError.response
    }
    let limit: Int
    if http.statusCode == 200 {
      limit = model.sizeBytes
    } else {
      let expected = "bytes \(range.lowerBound)-\(range.upperBound-1)/\(model.sizeBytes)"
      guard http.statusCode == 206, http.value(forHTTPHeaderField: "Content-Range") == expected
      else { throw DownloadError.response }
      limit = range.count
    }
    var bytes = Data()
    bytes.reserveCapacity(limit)
    for try await byte in stream {
      guard bytes.count < limit else { throw DownloadError.response }
      bytes.append(byte)
    }
    guard bytes.count == limit else { throw DownloadError.response }
    return bytes
  }
}

// Resolve every app-owned component relative to an open directory descriptor.
// Never append to a file supplied by the filesystem, even on resume.
private final class ModelDirectory {
  let fd: Int32
  init(_ support: URL, id: String) throws {
    guard support.isFileURL, ModelID(rawValue: id) != nil else {
      throw CocoaError(.fileWriteInvalidFileName)
    }
    var parent = open(support.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard parent >= 0 else { throw CocoaError(.fileReadNoPermission) }
    for part in ["Shedcraft", "Models", id] {
      _ = mkdirat(parent, part, 0o700)
      let next = openat(parent, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      close(parent)
      guard next >= 0 else { throw CocoaError(.fileWriteNoPermission) }
      parent = next
    }
    fd = parent
  }
  deinit { close(fd) }

  func read(_ name: String, max: Int) throws -> Data? {
    let file = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    if file < 0 && errno == ENOENT { return nil }
    guard file >= 0 else { throw CocoaError(.fileReadNoPermission) }
    let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
    var info = stat()
    guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
      info.st_nlink == 1
    else { throw CocoaError(.fileReadCorruptFile) }
    if info.st_size > max {
      if name.hasSuffix(".partial") { return nil }
      throw DownloadError.checksum
    }
    return try handle.read(upToCount: max + 1) ?? Data()
  }

  func publish(_ data: Data, as name: String) throws {
    let tmp = UUID().uuidString + ".tmp"
    let file = openat(fd, tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard file >= 0 else { throw CocoaError(.fileWriteNoPermission) }
    defer { unlinkat(fd, tmp, 0) }
    let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
    try handle.write(contentsOf: data)
    try handle.close()
    try Task.checkCancellation()
    guard renameat(fd, tmp, fd, name) == 0 else { throw CocoaError(.fileWriteUnknown) }
  }
}

public struct ModelDownloadManager: Sendable {
  public let model: Model
  let support: URL
  let fetch: @Sendable (Model, Range<Int>) async throws -> Data
  let block: Int
  public init(registry: URL, id: ModelID) throws {
    self.init(
      try Model.read(registry, id: id), support: URL.applicationSupportDirectory, block: 4 << 20,
      fetch: HTTPS.fetch)
  }
  init(
    _ model: Model, support: URL, block: Int,
    fetch: @escaping @Sendable (Model, Range<Int>) async throws -> Data
  ) {
    self.model = model
    self.support = support
    self.block = block
    self.fetch = fetch
  }

  private var name: String { model.sha256 + ".zip" }
  public func installed() throws -> Data? {
    let dir = try ModelDirectory(support, id: model.id)
    guard let data = try dir.read(name, max: model.sizeBytes) else { return nil }
    try model.verify(data)
    return data
  }

  // An interrupted response leaves earlier complete ranges available for a retry.
  public func download(progress: @Sendable (Double) -> Void) async throws -> Data {
    let dir = try ModelDirectory(support, id: model.id)
    let partial = name + ".partial"
    var data = try dir.read(partial, max: model.sizeBytes) ?? Data()
    do {
      while data.count < model.sizeBytes {
        try Task.checkCancellation()
        let range = data.count..<min(model.sizeBytes, data.count + block)
        let chunk = try await fetch(model, range)
        if chunk.count == model.sizeBytes {
          data = chunk
        } else if chunk.count == range.count {
          data.append(chunk)
        } else {
          throw DownloadError.response
        }
        progress(Double(data.count) / Double(model.sizeBytes))
      }
      try Task.checkCancellation()
      try model.verify(data)
      try dir.publish(data, as: name)
      unlinkat(dir.fd, partial, 0)
      return data
    } catch {
      if Task.isCancelled || error is CancellationError || (error as? DownloadError) == .checksum {
        unlinkat(dir.fd, partial, 0)
      } else if !data.isEmpty && data.count < model.sizeBytes {
        try dir.publish(data, as: partial)
      }
      throw error
    }
  }
}

extension ModelID {
  // The only input is the verified archive snapshot. Stream individual
  // members to fixed names, never extract archive-supplied paths or links.
  func unpack(_ data: Data, in directory: URL) throws -> URL {
    try Task.checkCancellation()
    let zip = directory.appendingPathComponent("source.zip")
    try data.write(to: zip, options: .withoutOverwriting)
    func unzip(_ arguments: [String], limit: Int, consume: (Data) throws -> Void) throws {
      let process = Process()
      let pipe = Pipe()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
      process.arguments = arguments
      process.environment = ["LC_ALL": "C"]
      process.standardOutput = pipe
      process.standardError = FileHandle.nullDevice
      try process.run()
      defer { if process.isRunning { process.terminate() } }
      var count = 0
      while let block = try pipe.fileHandleForReading.read(upToCount: 1 << 20), !block.isEmpty {
        try Task.checkCancellation()
        count += block.count
        guard count <= limit else { throw CocoaError(.fileReadTooLarge) }
        try consume(block)
      }
      process.waitUntilExit()
      guard process.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
    }
    var listing = Data()
    try unzip(["-Z1", zip.path], limit: 65536) { listing.append($0) }
    let names = String(decoding: listing, as: UTF8.self)
      .split(separator: "\n").map(String.init)
    let prefix: String
    let package: URL
    let members: [String]
    let coreMLMembers = [
      "Manifest.json", "Data/com.apple.CoreML/model.mlmodel",
      "Data/com.apple.CoreML/weights/weight.bin",
    ]
    switch self {
    case .roformer:
      prefix = "bs_roformer_6stem.mlpackage/"
      package = directory.appendingPathComponent("bs_roformer_6stem.mlpackage")
      members = coreMLMembers
    case .demucs, .demucs6:
      let manifests = names.filter {
        $0.hasSuffix(".mlpackage/Manifest.json") && !$0.hasPrefix("__MACOSX/")
      }
      guard manifests.count == 1, let manifest = manifests.first,
        manifest.wholeMatch(of: /[a-zA-Z0-9_-]+\.mlpackage\/Manifest\.json/) != nil
      else { throw CocoaError(.fileReadCorruptFile) }
      prefix = String(manifest.dropLast("Manifest.json".count))
      package = directory.appendingPathComponent("HTDemucs.mlpackage")
      members = coreMLMembers
    case .pitch:
      prefix = "basic_pitch/saved_models/icassp_2022/nmp.mlpackage/"
      package = directory.appendingPathComponent("BasicPitch.mlpackage")
      members = coreMLMembers
    case .beats:
      prefix = "BeatThis.mlmodelc/"
      package = directory.appendingPathComponent("BeatThis.mlmodelc")
      members = [
        "weights/weight.bin", "metadata.json", "model.mil", "coremldata.bin",
        "analytics/coremldata.bin",
      ]
    }
    for member in members {
      guard names.filter({ $0 == prefix + member }).count == 1 else {
        throw CocoaError(.fileReadCorruptFile)
      }
      let dest = package.appendingPathComponent(member)
      try FileManager.default.createDirectory(
        at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
      // Stream large weights directly to a new file in the private staging directory.
      let limit =
        self == .roformer && member == "Data/com.apple.CoreML/weights/weight.bin"
        ? 349_522_704 : 256 << 20
      let fd = open(dest.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
      guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
      let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      try unzip(["-p", zip.path, prefix + member], limit: limit) { try file.write(contentsOf: $0) }
      try file.close()
    }
    return package
  }
}
