import CryptoKit
import Foundation

public struct Model: Decodable, Sendable {
  public let id, displayName, sha256, codeLicense, weightsLicenseSummary: String
  public let url, upstreamURL: URL
  public let sizeBytes: Int

  public static func read(_ registry: URL) throws -> Model {
    struct Registry: Decodable { let registryVersion: Int, models: [Model] }
    guard registry.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
    let list = try JSONDecoder().decode(Registry.self, from: Data(contentsOf: registry))
    guard list.registryVersion == 1, list.models.count == 1, let model = list.models.first,
      model.id == "htdemucs_v4_4stem",
      model.url.scheme == "https", model.url.host == "huggingface.co",
      model.url.user == nil, model.url.password == nil, model.url.port == nil,
      model.sha256.utf8.count == 64, model.sha256.allSatisfy(\.isHexDigit),
      (1...200_000_000).contains(model.sizeBytes)
    else { throw CocoaError(.fileReadCorruptFile) }
    return model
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
    return host == "huggingface.co" || host.hasSuffix(".huggingface.co") || host.hasSuffix(".hf.co")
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
    guard support.isFileURL, id == "htdemucs_v4_4stem" else {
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
  public init(registry: URL) throws {
    self.init(
      try Model.read(registry), support: URL.applicationSupportDirectory, block: 4 << 20,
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

  // Only call after the user accepts the license sheet. Preserve completed
  // ranges on transport failure. Explicit cancellation discards the partial.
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
      if Task.isCancelled || error is CancellationError || error is DownloadError {
        unlinkat(dir.fd, partial, 0)
      } else if !data.isEmpty && data.count < model.sizeBytes {
        try dir.publish(data, as: partial)
      }
      throw error
    }
  }
}
