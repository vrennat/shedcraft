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
      do { try file.read(into: block) } catch let error as NSError
        where error.domain == NSOSStatusErrorDomain && error.code == -39 && !l.isEmpty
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
  public func write(_ url: URL) throws {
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
    try encode(tmp)
    guard renamex_np(tmp.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  }
  private func encode(_ url: URL) throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
    var settings = format.settings
    settings[AVLinearPCMIsNonInterleaved] = false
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
