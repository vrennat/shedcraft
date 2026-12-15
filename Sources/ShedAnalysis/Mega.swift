import CoreML
import Foundation
import ShedAudio
import ShedCore

public enum MegaSeparator {
  static let heads: [(String, StemKind)] = [
    ("drums", .drums), ("bass", .bass), ("vocal", .vocals), ("guitar", .guitar),
    ("piano", .piano), ("wind", .horns), ("bowed_strings", .strings), ("organ", .organ),
    ("synth", .synth),
  ]

  /// Raw estimates at the recording's sample rate and frame count, before selection or balancing.
  public static func separate(_ pcm: PCM, package: URL, progress: ProgressHandler) async throws
    -> [StemKind: PCM]
  {
    try Task.checkCancellation()
    guard package.isFileURL, pcm.rate.isFinite, (8000...384000).contains(pcm.rate) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let compiled =
      package.pathExtension == "mlmodelc" ? nil : try await MLModel.compileModel(at: package)
    defer {
      if let compiled { try? FileManager.default.removeItem(at: compiled) }
    }
    try Task.checkCancellation()
    let config = MLModelConfiguration()
    config.computeUnits = .cpuAndGPU
    let network = try MLModel(contentsOf: compiled ?? package, configuration: config)
    let transform = try MegaSpectrum()
    let provider = try MLDictionaryFeatureProvider(dictionary: [
      "spec": MLFeatureValue(multiArray: transform.input)
    ])
    let order = heads.map(\.1)
    let raw = try SegmentPipeline.rawStems(
      pcm, order: order, progress: progress, length: MegaSpectrum.length, fade: MegaSpectrum.fade
    ) { block in
      try transform.encode(block)
      try Task.checkCancellation()
      let prediction = try network.prediction(from: provider)
      return try heads.flatMap { name, _ in
        try Task.checkCancellation()
        guard let mask = prediction.featureValue(for: name)?.multiArrayValue else {
          throw CocoaError(.fileReadCorruptFile)
        }
        return try transform.decode(mask)
      }
    }
    progress(1)
    return Dictionary(uniqueKeysWithValues: zip(order, raw))
  }
}

final class MegaSpectrum {
  static let length = 132300
  static let fade = CenteredSTFT.fade(length: length)
  private let transform: CenteredSTFT
  let input: MLMultiArray
  private let mix, mask: MLMultiArray

  init() throws {
    transform = try CenteredSTFT(length: Self.length)
    let shape: [NSNumber] = [1, 259, 4100]
    input = try MLMultiArray(shape: shape, dataType: .float16)
    mix = try MLMultiArray(shape: shape, dataType: .float32)
    mask = try MLMultiArray(shape: shape, dataType: .float32)
  }

  // Each frequency contains [left real, left imaginary, right real, right imaginary].
  // Keep the original float32 spectrum for every head, even though inference is float16.
  func encode(_ block: [Float]) throws {
    try mix.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, strides in
      try transform.forwardFrames(block) { channel, t, real, imag in
        let base = t * strides[1] + channel * 2
        for k in 0...transform.size / 2 {
          guard abs(real[k]) <= 65504, abs(imag[k]) <= 65504 else {
            throw CocoaError(.fileReadCorruptFile)
          }
          buffer[base + k * 4] = real[k]
          buffer[base + k * 4 + 1] = imag[k]
        }
      }
    }
    mix.transfer(to: input)
  }

  func decode(_ output: MLMultiArray) throws -> [[Float]] {
    guard output.dataType == .float16, output.shape == input.shape else {
      throw CocoaError(.fileReadCorruptFile)
    }
    output.transfer(to: mask)
    return try mix.withUnsafeBufferPointer(ofType: Float.self) { z in
      try mask.withUnsafeBufferPointer(ofType: Float.self) { m in
        let width = mix.strides[1].intValue
        guard m.allSatisfy(\.isFinite) else { throw CocoaError(.fileReadCorruptFile) }
        return try (0..<2).map { channel in
          try transform.synthesize { t, real, imag in
            let base = t * width + channel * 2
            // Mega suppresses DC. The Nyquist bin has no imaginary component.
            real[0] = 0
            let nyquist = transform.size / 2
            real[nyquist] = z[base + nyquist * 4] * m[base + nyquist * 4]
            for k in 1..<nyquist {
              let i = base + k * 4
              real[k] = z[i] * m[i] - z[i + 1] * m[i + 1]
              imag[k] = z[i] * m[i + 1] + z[i + 1] * m[i]
            }
          }
        }
      }
    }
  }
}
