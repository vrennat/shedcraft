import AVFoundation
import Foundation

public struct PCM: Sendable {
  public let rate: Double
  public let left, right: [Float]
  public init(rate: Double, left: [Float], right: [Float]) {
    precondition(left.count == right.count && !left.isEmpty)
    self.rate = rate
    self.left = left
    self.right = right
  }
  public static func read(_ url: URL) throws -> PCM {
    guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
    let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
    let format = file.processingFormat
    guard let block = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32768),
      let channels = block.floatChannelData
    else { throw CocoaError(.fileReadCorruptFile) }
    var l = [Float]()
    var r = [Float]()
    while true {
      // At end of file, older AVFoundation throws instead of returning no frames.
      do { try file.read(into: block) } catch let error as NSError
        where !l.isEmpty
        && (file.framePosition >= file.length
          || error.domain == NSOSStatusErrorDomain && error.code == -39)
      { break }
      if block.frameLength == 0 { break }
      l.append(contentsOf: UnsafeBufferPointer(start: channels[0], count: Int(block.frameLength)))
      r.append(
        contentsOf: UnsafeBufferPointer(
          start: channels[format.channelCount > 1 ? 1 : 0], count: Int(block.frameLength)))
    }
    guard !l.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
    return PCM(rate: format.sampleRate, left: l, right: r)
  }
  public func write(_ url: URL, pcm24: Bool = false) throws {
    let fm = FileManager.default
    guard url.isFileURL, ["wav", "m4a"].contains(url.pathExtension.lowercased()) else {
      throw CocoaError(.fileWriteInvalidFileName)
    }
    let staging = url.deletingLastPathComponent().appendingPathComponent(
      ".shed-" + UUID().uuidString)
    try fm.createDirectory(
      at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: staging) }
    let tmp = staging.appendingPathComponent("bounce." + url.pathExtension)
    try encode(tmp, pcm24: pcm24)
    guard renamex_np(tmp.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  }
  private func encode(_ url: URL, pcm24: Bool) throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
    var settings = format.settings
    settings[AVLinearPCMIsNonInterleaved] = false
    if pcm24 {
      settings[AVLinearPCMBitDepthKey] = 24
      settings[AVLinearPCMIsFloatKey] = false
    }
    if url.pathExtension.lowercased() == "m4a" {
      settings = [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 2,
        AVSampleRateKey: rate, AVEncoderBitRateKey: 192000,
      ]
    }
    guard !FileManager.default.fileExists(atPath: url.path) else {
      throw CocoaError(.fileWriteFileExists)
    }
    let file = try AVAudioFile(
      forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    let block = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32768)!
    for i in stride(from: 0, to: left.count, by: 32768) {
      let count = min(32768, left.count - i)
      block.frameLength = AVAudioFrameCount(count)
      for (c, samples) in [left, right].enumerated() {
        samples.withUnsafeBufferPointer {
          block.floatChannelData![c].update(from: $0.baseAddress! + i, count: count)
        }
      }
      try file.write(from: block)
    }
  }
}

extension PCM {
  public static func decode(_ url: URL) async throws -> PCM {
    guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
    if !["mp4", "mov", "m4v"].contains(url.pathExtension.lowercased()) {
      do { return try read(url) } catch {
        guard ["mp3", "m4a", "flac"].contains(url.pathExtension.lowercased()) else { throw error }
      }
    }
    let asset = AVURLAsset(
      url: url,
      options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue]
    )
    guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(
      track: track,
      outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true,
        AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false,
        AVLinearPCMIsBigEndianKey: false,
      ])
    guard reader.canAdd(output) else { throw CocoaError(.featureUnsupported) }
    reader.add(output)
    guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
    var left = [Float]()
    var right = [Float]()
    var rate: Double?
    while let sample = output.copyNextSampleBuffer() {
      guard let description = sample.formatDescription,
        let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
        let block = sample.dataBuffer, asbd.mChannelsPerFrame > 0,
        rate == nil || rate == asbd.mSampleRate
      else { throw CocoaError(.fileReadCorruptFile) }
      rate = asbd.mSampleRate
      let channels = Int(asbd.mChannelsPerFrame)
      let size = CMBlockBufferGetDataLength(block)
      guard size > 0, size % (4 * channels) == 0 else { throw CocoaError(.fileReadCorruptFile) }
      var values = [Float](repeating: 0, count: size / 4)
      let status = values.withUnsafeMutableBytes {
        CMBlockBufferCopyDataBytes(
          block, atOffset: 0, dataLength: size, destination: $0.baseAddress!)
      }
      guard status == noErr else { throw CocoaError(.fileReadCorruptFile) }
      for i in stride(from: 0, to: values.count, by: channels) {
        left.append(values[i])
        right.append(values[i + min(1, channels - 1)])
      }
    }
    guard reader.status == .completed, let rate, !left.isEmpty else {
      throw reader.error ?? CocoaError(.fileReadCorruptFile)
    }
    return PCM(rate: rate, left: left, right: right)
  }
}
