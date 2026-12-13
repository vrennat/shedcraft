import AVFoundation
import CryptoKit
import Foundation
import ShedCore
import ShedDSP

public struct Track: Sendable {
  public let pcm: PCM
  public let project: Project
  public let peaks: [Float]
  public static func digest(_ url: URL) throws -> String {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    var hash = SHA256()
    while let data = try file.read(upToCount: 1 << 20), !data.isEmpty { hash.update(data: data) }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
  }
  public static func open(_ url: URL) throws -> Track {
    if url.pathExtension.lowercased() == "shed" {
      let project = try PackageStore.read(url)
      return try project.primarySource.withSource { try load($0, project) }
    }
    return try load(url, nil)
  }
  static func load(_ url: URL, _ saved: Project?) throws -> Track {
    guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
    else { throw CocoaError(.fileReadCorruptFile) }
    let fm = FileManager.default
    let before = try fm.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)
    let hash = try digest(url)
    if let saved, saved.primarySource.sha256 != hash { throw CocoaError(.fileReadCorruptFile) }
    let pcm = try PCM.read(url)
    let n = pcm.left.count
    let project =
      try saved
      ?? Project(
        AudioSourceRef(
          url: url, hash: hash, rate: pcm.rate, frames: Int64(n),
          tuning: shedTuning(pcm.left, Int64(n), pcm.rate)))
    let after = try fm.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)
    for key: FileAttributeKey in [.systemNumber, .systemFileNumber, .size, .modificationDate] {
      guard let a = before[key] as? NSObject, a.isEqual(after[key]) else {
        throw CocoaError(.fileReadCorruptFile)
      }
    }
    try project.validate()
    guard project.primarySource.frameCount == Int64(n), project.primarySource.sampleRate == pcm.rate
    else { throw CocoaError(.fileReadCorruptFile) }
    var peaks = [Float]()
    for start in stride(from: 0, to: n, by: 128) {
      var peak: Float = 0
      for i in start..<min(n, start + 128) { peak = max(peak, abs(pcm.left[i]), abs(pcm.right[i])) }
      peaks.append(peak)
    }
    return Track(pcm: pcm, project: project, peaks: peaks)
  }
}
