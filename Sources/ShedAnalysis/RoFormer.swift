import Accelerate
import CoreML
import Foundation
import ShedAudio
import ShedCore

public struct RoFormer: Sendable {
  private let archive: Data

  public init(model: Model, archive: Data) throws {
    guard model.id == ModelID.roformer.rawValue else { throw CocoaError(.fileReadCorruptFile) }
    try model.verify(archive)
    self.archive = archive
  }

  public func split(_ pcm: PCM, source: AudioSourceRef, progress: ProgressHandler) async throws
    -> [StemAsset]
  {
    let raw = try await rawStems(pcm, source: source, progress: progress)
    return try SegmentPipeline.assets(
      raw, mix: pcm, source: source, model: .detailed, progress: progress)
  }

  func rawStems(_ pcm: PCM, source: AudioSourceRef, progress: ProgressHandler) async throws -> [PCM]
  {
    try Task.checkCancellation()
    let staging = try StagingDirectory()
    defer { withExtendedLifetime(staging) {} }
    let package = try ModelID.roformer.unpack(archive, in: staging.url)
    try Task.checkCancellation()
    let compiled = try await MLModel.compileModel(at: package)
    defer { try? FileManager.default.removeItem(at: compiled) }
    try Task.checkCancellation()
    let config = MLModelConfiguration()
    config.computeUnits = .cpuAndGPU
    let network = try MLModel(contentsOf: compiled, configuration: config)
    let transform = try RoFormerSpectrum()
    let provider = try MLDictionaryFeatureProvider(dictionary: [
      "spectrogram": MLFeatureValue(multiArray: transform.input)
    ])
    return try SegmentPipeline.rawStems(
      pcm, source: source, model: .detailed, progress: progress,
      length: RoFormerSpectrum.length, fade: RoFormerSpectrum.fade
    ) { block in
      try transform.encode(block)
      try Task.checkCancellation()
      let prediction = try network.prediction(from: provider)
      guard let output = prediction.featureValue(for: "stems_spectrogram")?.multiArrayValue
      else { throw CocoaError(.fileReadCorruptFile) }
      return try transform.decode(output)
    }
  }
}

/// BS-RoFormer SW uses an unscaled, centered STFT with both DC and Nyquist.
final class RoFormerSpectrum {
  static let length = 255 * 512
  static let fade = CenteredSTFT.fade(length: length)
  private let transform: CenteredSTFT
  let input: MLMultiArray

  init() throws {
    transform = try CenteredSTFT(length: Self.length)
    input = try MLMultiArray(shape: [1, 4, 1025, 256], dataType: .float32)
  }

  func encode(_ block: [Float]) throws {
    let size = transform.size
    try input.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, stride in
      try transform.forwardFrames(block) { channel, t, real, imag in
        let base = 2 * channel * stride[1] + t * stride[3]
        for k in 0...size / 2 {
          let offset = base + k * stride[2]
          buffer[offset] = real[k]
          buffer[offset + stride[1]] = imag[k]
        }
      }
    }
  }

  func decode(_ output: MLMultiArray) throws -> [[Float]] {
    let size = transform.size
    let frames = transform.frames
    let stems = SeparationModel.detailed.sources.count
    guard output.dataType == .float32,
      output.shape.map(\.intValue) == [1, stems, 4, size / 2 + 1, frames]
    else { throw CocoaError(.fileReadCorruptFile) }
    return try output.withUnsafeBufferPointer(ofType: Float.self) { buffer in
      let stride = output.strides.map(\.intValue)
      return try (0..<(2 * stems)).map { channel in
        let plane = (channel / 2) * stride[1] + 2 * (channel % 2) * stride[2]
        return try transform.synthesize { t, real, imag in
          let base = plane + t * stride[4]
          real[0] = buffer[base]
          real[size / 2] = buffer[base + size / 2 * stride[3]]
          for k in 1..<size / 2 {
            let offset = base + k * stride[3]
            real[k] = buffer[offset]
            imag[k] = buffer[offset + stride[2]]
          }
        }
      }
    }
  }
}

/// Centered, reflect-padded periodic Hann transform shared by the two RoFormer models.
final class CenteredSTFT {
  static func fade(length: Int) -> [Float] {
    let overlap = length / 2
    return (0..<overlap).map {
      Float(0.5 - 0.5 * cos(Double.pi * Double($0) / Double(overlap - 1)))
    }
  }

  let size = 2048, hop = 512
  let length, frames: Int
  private let forward, inverse: vDSP_DFT_Setup
  private let window: [Float]
  private let scale: [Float]

  init(length: Int) throws {
    self.length = length
    frames = 1 + length / hop
    guard let f = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(size), .FORWARD) else {
      throw CocoaError(.featureUnsupported)
    }
    guard let i = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(size), .INVERSE) else {
      vDSP_DFT_DestroySetup(f)
      throw CocoaError(.featureUnsupported)
    }
    forward = f
    inverse = i
    let hann = (0..<size).map { Float(0.5 - 0.5 * cos(Double.pi * Double($0) / 1024)) }
    window = hann
    // Fewer frames overlap at the edges. Include the inverse DFT normalization here.
    var power = [Float](repeating: 0, count: length)
    for t in 0..<frames {
      let start = t * hop - size / 2
      for j in max(0, -start)..<min(size, length - start) {
        power[start + j] += hann[j] * hann[j]
      }
    }
    let n = Float(size)
    scale = power.map { 1 / (n * $0) }
  }

  deinit {
    vDSP_DFT_DestroySetup(forward)
    vDSP_DFT_DestroySetup(inverse)
  }

  func forwardFrames(
    _ block: [Float], consume: (Int, Int, [Float], [Float]) throws -> Void
  ) throws {
    guard block.count == 2 * length, block.allSatisfy(\.isFinite) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let zero = [Float](repeating: 0, count: size)
    var x = zero
    var real = zero
    var imag = zero
    for channel in 0..<2 {
      try Task.checkCancellation()
      for t in 0..<frames {
        let start = t * hop - size / 2
        for j in 0..<size {
          let k = abs(start + j)
          let index = k < length ? k : 2 * length - 2 - k
          x[j] = block[channel * length + index] * window[j]
        }
        vDSP_DFT_Execute(forward, x, zero, &real, &imag)
        try consume(channel, t, real, imag)
      }
    }
  }

  func synthesize(_ fill: (Int, inout [Float], inout [Float]) -> Void) throws -> [Float] {
    var real = [Float](repeating: 0, count: size)
    var imag = real
    var x = real
    var unused = real
    try Task.checkCancellation()
    var samples = [Float](repeating: 0, count: length)
    for t in 0..<frames {
      fill(t, &real, &imag)
      // Conjugate symmetry. DC and Nyquist have zero imaginary parts.
      for k in 1..<size / 2 {
        real[size - k] = real[k]
        imag[size - k] = -imag[k]
      }
      vDSP_DFT_Execute(inverse, real, imag, &x, &unused)
      let start = t * hop - size / 2
      for j in max(0, -start)..<min(size, length - start) {
        samples[start + j] += x[j] * window[j]
      }
    }
    return vDSP.multiply(samples, scale)
  }
}
