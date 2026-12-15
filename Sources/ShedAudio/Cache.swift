import CryptoKit
import Foundation
import os
import ShedCore

enum PeakCache {
  static func generate(_ pcm: PCM) -> [Float] {
    let n = pcm.left.count
    var peaks = [Float]()
    for start in stride(from: 0, to: n, by: 128) {
      var peak: Float = 0
      for i in start..<min(n, start + 128) { peak = max(peak, abs(pcm.left[i]), abs(pcm.right[i])) }
      peaks.append(peak)
    }
    return peaks
  }
  static func header(_ source: AudioSourceRef) -> Data {
    Data("peak128-v1/\(source.sha256)/\(source.frameCount)/\(source.sampleRate)\n".utf8)
  }
  static func read(_ cache: URL, source: AudioSourceRef) throws -> [Float] {
    try PackageStore.check(cache, directory: true)
    let url = cache.appendingPathComponent("peaks.bin")
    try PackageStore.check(url, directory: false)
    let prefix = header(source)
    let size = prefix.count + Int((source.frameCount + 127) / 128) * 4 + 32
    guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == size else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let data = try Data(contentsOf: url)
    guard data.count == size, data.starts(with: prefix),
      data.suffix(32).elementsEqual(SHA256.hash(data: data.dropLast(32)))
    else { throw CocoaError(.fileReadCorruptFile) }
    var peaks = [Float](repeating: 0, count: (size - prefix.count - 32) / 4)
    _ = peaks.withUnsafeMutableBytes { data.copyBytes(to: $0, from: prefix.count..<(size - 32)) }
    guard peaks.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return peaks
  }
  static func restore(_ peaks: [Float], _ cache: URL, source: AudioSourceRef) throws {
    let fm = FileManager.default
    try PackageStore.check(cache.deletingLastPathComponent(), directory: true)
    if !fm.fileExists(atPath: cache.path) {
      try fm.createDirectory(at: cache, withIntermediateDirectories: false)
      var dir = cache
      var flags = URLResourceValues()
      flags.isExcludedFromBackup = true
      try dir.setResourceValues(flags)
    }
    try write(peaks, cache, source: source)
  }
  static func write(_ peaks: [Float], _ cache: URL, source: AudioSourceRef) throws {
    try PackageStore.check(cache, directory: true)
    let url = cache.appendingPathComponent("peaks.bin")
    try PackageStore.check(url, directory: false, allowMissing: true)
    guard !FileManager.default.fileExists(atPath: url.path) else { return }
    var data = header(source)
    peaks.withUnsafeBytes { data.append(contentsOf: $0) }
    data.append(contentsOf: SHA256.hash(data: data))
    try data.write(to: url, options: .withoutOverwriting)
  }
}

// Each result has a unique immutable filename, so a failed save or undo
// cannot replace the stem referenced by the last published project.json.
public final class StagingDirectory: Sendable {
  public let url: URL
  public init() throws {
    url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tmp")
    try FileManager.default.createDirectory(
      at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  }
  deinit { try? FileManager.default.removeItem(at: url) }
}

public struct StemAsset: Sendable {
  public let track: StemTrack
  public let pcm: PCM
  private let file: URL
  private let staging: StagingDirectory?

  public init(
    _ pcm: PCM, kind: StemKind, generator: String, source: AudioSourceRef,
    external: AudioSourceRef? = nil
  ) throws {
    guard pcm.left.count == source.frameCount, pcm.rate == source.sampleRate else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let directory = try StagingDirectory()
    staging = directory
    file = directory.url.appendingPathComponent(kind.rawValue + ".wav")
    try Self.writeStem(pcm, to: file)
    track = StemTrack(
      kind: kind, generator: generator, source: source.sha256,
      hash: try Track.digest(file), external: external)
    self.pcm = try PCM.read(file)
    guard self.pcm.rate == pcm.rate, self.pcm.left.count == pcm.left.count else {
      throw CocoaError(.fileReadCorruptFile)
    }
  }
  // A part can exceed full scale even when the sum does not. Keep those
  // peaks in float WAVs and use compact 24-bit PCM for in-range parts.
  private static func writeStem(_ pcm: PCM, to url: URL) throws {
    let fits = [pcm.left, pcm.right].allSatisfy { samples in
      samples.allSatisfy { $0 >= -1 && $0 <= 1 - 1.0 / 8_388_608 }
    }
    try pcm.write(url, pcm24: fits)
  }

  private init(track: StemTrack, pcm: PCM, file: URL) {
    self.track = track
    self.pcm = pcm
    self.file = file
    staging = nil
  }
  static func load(_ stem: StemTrack, cache: URL, source: AudioSourceRef) throws -> StemAsset {
    let folder = cache.appendingPathComponent("stems")
    try PackageStore.check(cache, directory: true)
    try PackageStore.check(folder, directory: true)
    let url = folder.appendingPathComponent(stem.filename)
    try PackageStore.check(url, directory: false)
    guard try Track.digest(url) == stem.wavSHA256 else { throw CocoaError(.fileReadCorruptFile) }
    let pcm = try PCM.read(url)
    guard pcm.left.count == source.frameCount, pcm.rate == source.sampleRate else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return StemAsset(track: stem, pcm: pcm, file: url)
  }
  private static let verified = OSAllocatedUnfairLock(initialState: [String: String]())
  /// Changes if the file is replaced or written to, whatever it is named.
  private static func stamp(_ url: URL, _ hash: String) throws -> String {
    var info = Darwin.stat()
    guard lstat(url.path, &info) == 0 else { throw CocoaError(.fileReadUnknown) }
    return "\(info.st_ino) \(info.st_size) \(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec) "
      + "\(info.st_ctimespec.tv_sec).\(info.st_ctimespec.tv_nsec) \(hash)"
  }
  func store(in cache: URL) throws {
    let folder = cache.appendingPathComponent("stems")
    let fm = FileManager.default
    try PackageStore.check(folder, directory: true, allowMissing: true)
    if !fm.fileExists(atPath: folder.path) {
      try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    }
    let dest = folder.appendingPathComponent(track.filename)
    try PackageStore.check(dest, directory: false, allowMissing: true)
    if fm.fileExists(atPath: dest.path) {
      // Saves and recovery copies come here after every pause. Hashing hundreds of
      // megabytes each time stalls the window, so hash again only if the file changed.
      let stamp = try Self.stamp(dest, track.wavSHA256)
      if Self.verified.withLock({ $0[dest.path] }) == stamp { return }
      if try Track.digest(dest) != track.wavSHA256 { throw CocoaError(.fileWriteFileExists) }
      Self.verified.withLock { $0[dest.path] = stamp }
      return
    }
    let stage = folder.appendingPathComponent(UUID().uuidString + ".tmp")
    try fm.createDirectory(
      at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: stage) }
    let tmp = stage.appendingPathComponent("stem.wav")
    if staging == nil {
      // Recreate the same WAV even after the original cache was purged.
      try Self.writeStem(pcm, to: tmp)
    } else {
      try PackageStore.check(file, directory: false)
      try fm.copyItem(at: file, to: tmp)
    }
    try PackageStore.check(tmp, directory: false)
    guard try Track.digest(tmp) == track.wavSHA256 else { throw CocoaError(.fileReadCorruptFile) }
    try fm.moveItem(at: tmp, to: dest)
  }
}
