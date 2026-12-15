import AVFoundation
import CryptoKit
import Foundation
import ShedCore
import ShedDSP

public struct Track: Sendable {
  public let pcm: PCM
  public let project: Project
  public let diskState: Project?
  public let peaks: [Float]
  public let assets: [UUID: StemAsset]
  public let reusedPeaks: Bool
  public static func digest(_ url: URL) throws -> String {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    var hash = SHA256()
    while let data = try file.read(upToCount: 1 << 20), !data.isEmpty { hash.update(data: data) }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
  }
  /// A recording the library remembers opens with the state it was left in.
  public static func open(_ url: URL, reselecting source: URL? = nil, library: Library? = nil,
    expectedRecordingHash: String? = nil)
    async throws -> Track
  {
    if url.pathExtension.lowercased() == "shed" {
      let project = try PackageStore.read(url)
      if let source {
        // load verifies the recording hash and format before adopting the new bookmark.
        return try await load(source, project, refresh: true, root: url)
      }
      do {
        return try await project.primarySource.withSource {
          try await load($0, project, refresh: $1, root: url)
        }
      } catch let error as CocoaError
        where [.fileReadNoPermission, .fileReadNoSuchFile, .fileNoSuchFile].contains(error.code)
      {
        throw SourceAccessError.reselect
      }
    }
    return try await load(url, nil, refresh: false, library: library, expectedRecordingHash: expectedRecordingHash)
  }
  static func load(
    _ url: URL, _ saved: Project?, refresh: Bool, root: URL? = nil, library: Library? = nil,
    expectedRecordingHash: String? = nil
  ) async throws -> Track {
    guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
    else { throw CocoaError(.fileReadCorruptFile) }
    let fm = FileManager.default
    let before = try fm.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)
    let hash = try digest(url)
    if let expected = saved?.primarySource.sha256 ?? expectedRecordingHash, expected != hash {
      throw SourceAccessError.reselect
    }
    let pcm = try await PCM.decode(url)
    let n = pcm.left.count
    var saved = saved
    var refresh = refresh
    var root = root
    if saved == nil, let library, let state = try library.state(for: hash),
      state.primarySource.frameCount == Int64(n), state.primarySource.sampleRate == pcm.rate
    {
      // The recording may have moved since, so it gets a new bookmark.
      saved = state
      refresh = true
      root = library.package(for: hash)
    }
    var project =
      try saved
      ?? Project(
        AudioSourceRef(
          url: url, hash: hash, rate: pcm.rate, frames: Int64(n),
          tuning: shedTuning(pcm.left, pcm.right, Int64(n), pcm.rate)))
    if refresh {
      let updated = try AudioSourceRef(
        url: url, hash: hash, rate: pcm.rate, frames: Int64(n),
        tuning: project.primarySource.detectedTuningCents)
      project.primarySource.bookmark = updated.bookmark
      project.primarySource.securityScoped = updated.securityScoped
    }
    let after = try fm.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)
    for key: FileAttributeKey in [.systemNumber, .systemFileNumber, .size, .modificationDate] {
      guard let a = before[key] as? NSObject, a.isEqual(after[key]) else {
        throw CocoaError(.fileReadCorruptFile)
      }
    }
    try project.validate()
    guard project.primarySource.frameCount == Int64(n), project.primarySource.sampleRate == pcm.rate
    else { throw CocoaError(.fileReadCorruptFile) }
    let cache = root?.appendingPathComponent("cache")
    let existing = cache.flatMap { try? PeakCache.read($0, source: project.primarySource) }
    let peaks = existing ?? PeakCache.generate(pcm)
    if let cache, existing == nil {
      // A purged or read-only cache must never prevent opening the recording.
      try? PeakCache.restore(peaks, cache, source: project.primarySource)
    }
    var assets = [UUID: StemAsset]()
    if let cache {
      for stem in project.stems {
        assets[stem.id] = try? StemAsset.load(stem, cache: cache, source: project.primarySource)
      }
    }
    return Track(
      pcm: pcm, project: project, diskState: saved, peaks: peaks,
      assets: assets, reusedPeaks: existing != nil)
  }

  public func save(
    _ state: Project, to root: URL, replacing previous: Project? = nil,
    assets: [UUID: StemAsset] = [:]
  ) throws {
    try PackageStore.save(state, to: root, replacing: previous) { cache in
      try PeakCache.write(peaks, cache, source: state.primarySource)
      for stem in state.stems {
        if let asset = assets[stem.id] ?? self.assets[stem.id] {
          guard asset.track.id == stem.id, asset.track.wavSHA256 == stem.wavSHA256 else {
            throw CocoaError(.fileReadCorruptFile)
          }
          try asset.store(in: cache)
        } else if !project.stems.contains(where: {
          $0.id == stem.id && $0.wavSHA256 == stem.wavSHA256
        }) {
          throw CocoaError(.fileNoSuchFile)
        }
      }
    }
  }
}
