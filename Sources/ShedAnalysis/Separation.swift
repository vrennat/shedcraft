import AVFoundation
import Accelerate
import ShedAudio
import ShedCore

public typealias ProgressHandler = @Sendable (Double) -> Void

// Sample-rate conversion uses the system bandlimited converter. Fit only at
// the final boundary to absorb rounding and pad or trim external recordings.
extension PCM {
  func converted(to hz: Double, frames: Int? = nil) throws -> PCM {
    let count = frames ?? max(1, Int((Double(left.count) * hz / rate).rounded()))
    func fit(_ samples: [Float]) -> [Float] {
      if samples.count == count { return samples }
      return Array(samples.prefix(count))
        + Array(repeating: 0, count: max(0, count - samples.count))
    }
    if rate == hz { return PCM(rate: hz, left: fit(left), right: fit(right)) }
    guard let from = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2),
      let to = AVAudioFormat(standardFormatWithSampleRate: hz, channels: 2),
      let converter = AVAudioConverter(from: from, to: to),
      let input = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: 32768),
      let output = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: 32768)
    else { throw CocoaError(.featureUnsupported) }
    converter.sampleRateConverterQuality = AVAudioQuality.high.rawValue
    var l = [Float]()
    var r = [Float]()
    // The pull block is called synchronously during convert.
    nonisolated(unsafe) var cursor = 0
    while l.count < count {
      try Task.checkCancellation()
      var error: NSError?
      let status = converter.convert(to: output, error: &error) { requested, flag in
        let n = min(32768, Int(requested), left.count - cursor)
        if n == 0 {
          flag.pointee = .endOfStream
          return nil
        }
        input.frameLength = AVAudioFrameCount(n)
        for (c, channel) in [left, right].enumerated() {
          channel.withUnsafeBufferPointer {
            input.floatChannelData![c].update(from: $0.baseAddress! + cursor, count: n)
          }
        }
        cursor += n
        flag.pointee = .haveData
        return input
      }
      if let error { throw error }
      if status == .error { throw CocoaError(.fileReadCorruptFile) }
      l.append(
        contentsOf: UnsafeBufferPointer(
          start: output.floatChannelData![0], count: Int(output.frameLength)))
      r.append(
        contentsOf: UnsafeBufferPointer(
          start: output.floatChannelData![1], count: Int(output.frameLength)))
      if status == .endOfStream || output.frameLength == 0 { break }
    }
    guard !l.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
    return PCM(rate: hz, left: fit(l), right: fit(r))
  }
}

public enum ExternalStem {
  public static func load(_ url: URL, kind: StemKind, source: AudioSourceRef) async throws
    -> StemAsset
  {
    guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
    else { throw CocoaError(.fileReadUnsupportedScheme) }
    let hash = try Track.digest(url)
    let input = try await PCM.decode(url)
    guard try Track.digest(url) == hash else { throw CocoaError(.fileReadCorruptFile) }
    let ref = try AudioSourceRef(
      url: url, hash: hash, rate: input.rate, frames: Int64(input.left.count), tuning: 0)
    let aligned = try input.converted(to: source.sampleRate, frames: Int(source.frameCount))
    return try StemAsset(aligned, kind: kind, generator: "external", source: source, external: ref)
  }

  // Find the strongest correlation within ±2 seconds, including inverted
  // polarity. Positive offset delays the stem. Use the loudest stem window.
  public static func offset(mix: PCM, stem: PCM) throws -> Int64 {
    guard mix.rate == stem.rate, mix.left.count == stem.left.count else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let count = mix.left.count
    let width = min(count, Int(stem.rate * 6))
    let limit = min(count - 1, Int(stem.rate * 2))
    var best: Float = 0
    var start = 0
    for i in stride(from: 0, to: count, by: width) {
      let end = min(i + width, count)
      let power = vDSP.sumOfSquares(stem.left[i..<end]) + vDSP.sumOfSquares(stem.right[i..<end])
      if power > best {
        best = power
        start = i
      }
    }
    guard best > 0 else { return 0 }
    let first = max(0, start - limit)
    let last = min(count, start + width + limit)
    var n = 2
    while n < last - first + width { n *= 2 }
    guard let forward = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(n), .FORWARD),
      let inverse = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(n), .INVERSE)
    else { throw CocoaError(.featureUnsupported) }
    defer {
      vDSP_DFT_DestroySetup(forward)
      vDSP_DFT_DestroySetup(inverse)
    }
    let zero = [Float](repeating: 0, count: n)
    var real = zero
    var imag = zero
    for (a, b) in [(mix.left, stem.left), (mix.right, stem.right)] {
      try Task.checkCancellation()
      var x = zero
      var y = zero
      var xr = zero
      var xi = zero
      var yr = zero
      var yi = zero
      x.replaceSubrange(0..<last - first, with: a[first..<last])
      let len = min(width, count - start)
      y.replaceSubrange(0..<len, with: b[start..<start + len])
      vDSP_DFT_Execute(forward, x, zero, &xr, &xi)
      vDSP_DFT_Execute(forward, y, zero, &yr, &yi)
      for i in 0..<n {
        real[i] += xr[i] * yr[i] + xi[i] * yi[i]
        imag[i] += xi[i] * yr[i] - xr[i] * yi[i]
      }
    }
    var correlation = zero
    var unused = zero
    vDSP_DFT_Execute(inverse, real, imag, &correlation, &unused)
    var at = 0
    for lag in -limit...limit {
      if abs(correlation[(start - first + lag + n) % n])
        > abs(correlation[(start - first + at + n) % n])
      {
        at = lag
      }
    }
    return Int64(at)
  }
}

public protocol StemSeparator: Sendable {
  func split(_ pcm: PCM, source: AudioSourceRef, progress: ProgressHandler) async throws -> [StemAsset]
}

extension Demucs: StemSeparator {}
extension RoFormer: StemSeparator {}

extension Model {
  public func separator(archive: Data) throws -> any StemSeparator {
    switch SeparationModel(rawValue: id) {
    case .four, .six: try Demucs(model: self, archive: archive)
    case .detailed: try RoFormer(model: self, archive: archive)
    case nil: throw CocoaError(.fileReadCorruptFile)
    }
  }
}

enum SegmentPipeline {
  static let length = 343980

  /// The model's stems don't add up to the recording. Whatever it lost goes into "other",
  /// so that playing all stems at unity is the recording again.
  static func balanced(_ stems: [PCM], against mix: PCM, order: [StemKind]) -> [PCM] {
    guard let other = order.firstIndex(of: .other) else { return stems }
    var left = mix.left
    var right = mix.right
    for (i, stem) in stems.enumerated() where i != other {
      for j in left.indices {
        left[j] -= stem.left[j]
        right[j] -= stem.right[j]
      }
    }
    var result = stems
    result[other] = PCM(rate: mix.rate, left: left, right: right)
    return result
  }

  static func rawStems(
    _ pcm: PCM, source: AudioSourceRef, model: SeparationModel,
    progress: ProgressHandler, length: Int = SegmentPipeline.length, fade: [Float]? = nil,
    predict: ([Float]) throws -> [[Float]]
  ) throws -> [PCM] {
    try Task.checkCancellation()
    guard pcm.rate == source.sampleRate, pcm.left.count == source.frameCount else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return try rawStems(
      pcm, order: model.sources, progress: progress, length: length, fade: fade, predict: predict)
  }

  static func rawStems(
    _ pcm: PCM, order: [StemKind], progress: ProgressHandler, length: Int, fade: [Float]?,
    predict: ([Float]) throws -> [[Float]]
  ) throws -> [PCM] {
    let input = try pcm.converted(to: 44100)
    let n = input.left.count
    let overlap = fade?.count ?? length / 4
    guard length > 0, overlap < length else { throw CocoaError(.fileReadCorruptFile) }
    var planes = Array(repeating: Array(repeating: Float.zero, count: n), count: order.count * 2)
    var start = 0
    while true {
      try Task.checkCancellation()
      let size = min(n - start, length)
      var block = [Float](repeating: 0, count: length * 2)
      block.replaceSubrange(0..<size, with: input.left[start..<start + size])
      block.replaceSubrange(length..<length + size, with: input.right[start..<start + size])
      let result = try autoreleasepool { try predict(block) }
      guard result.count == planes.count, result.allSatisfy({ $0.count == length }) else {
        throw CocoaError(.fileReadCorruptFile)
      }
      for c in planes.indices {
        try Task.checkCancellation()
        let blend = start == 0 ? 0 : min(size, overlap)
        for j in 0..<blend {
          let x = fade?[j] ?? Float(j) / Float(overlap)
          planes[c][start + j] = planes[c][start + j] * (1 - x) + result[c][j] * x
        }
        planes[c].replaceSubrange(start + blend..<start + size, with: result[c][blend..<size])
      }
      progress(0.8 * Double(start + size) / Double(n))
      if start + size == n { break }
      start += length - overlap
    }
    var audio = [PCM]()
    for i in order.indices {
      try Task.checkCancellation()
      let raw = PCM(rate: 44100, left: planes[2 * i], right: planes[2 * i + 1])
      planes[2 * i] = []
      planes[2 * i + 1] = []
      guard raw.left.allSatisfy(\.isFinite), raw.right.allSatisfy(\.isFinite) else {
        throw CocoaError(.fileReadCorruptFile)
      }
      let aligned = try raw.converted(to: pcm.rate, frames: pcm.left.count)
      if pcm.rate != 44100 {
        guard aligned.left.allSatisfy(\.isFinite), aligned.right.allSatisfy(\.isFinite) else {
          throw CocoaError(.fileReadCorruptFile)
        }
      }
      audio.append(aligned)
      progress(0.8 + 0.16 * Double(i + 1) / Double(order.count))
    }
    try Task.checkCancellation()
    return audio
  }

  static func assets(
    _ raw: [PCM], mix: PCM, source: AudioSourceRef, model: SeparationModel, progress: ProgressHandler
  ) throws -> [StemAsset] {
    let order = model.sources
    guard raw.count == order.count else { throw CocoaError(.fileReadCorruptFile) }
    let audio = balanced(raw, against: mix, order: order)
    var assets = [StemAsset]()
    for (i, kind) in order.enumerated() {
      try Task.checkCancellation()
      assets.append(try StemAsset(audio[i], kind: kind, generator: model.rawValue, source: source))
      progress(0.96 + 0.04 * Double(i + 1) / Double(order.count))
    }
    try Task.checkCancellation()
    return assets
  }
}
