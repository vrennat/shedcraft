import Accelerate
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

  static let outputs = heads.map(\.0) + ["double_bass", "woodwind"]
  private static let resolved = heads.map(\.0) + ["woodwind"]

  /// Instrument estimates at the recording's sample rate and frame count, before selection or balancing.
  public static func separate(
    _ pcm: PCM, package: URL, isolating target: StemKind? = nil, progress: ProgressHandler
  ) async throws
    -> [StemKind: PCM]
  {
    let parts = try await predict(pcm, package: package, progress: progress, rawOutputs: false)
    // A manual request for Horns should still be able to audition the
    // wind estimate when Auto would have folded it into Strings.
    if target == .horns { return Dictionary(uniqueKeysWithValues: zip(heads.map(\.1), parts)) }
    return try instruments(parts, mix: pcm)
  }

  static func instruments(_ parts: [PCM], mix: PCM) throws -> [StemKind: PCM] {
    guard parts.count == resolved.count, let woodwinds = parts.last else {
      throw CocoaError(.fileReadCorruptFile)
    }
    var result = Dictionary(uniqueKeysWithValues: zip(heads.map(\.1), parts))
    try InstrumentOverlap.resolveWinds(&result, woodwinds: woodwinds, mix: mix)
    return result
  }

  static func predict(
    _ pcm: PCM, package: URL, progress: ProgressHandler, rawOutputs: Bool
  ) async throws -> [PCM] {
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
    let order = rawOutputs ? outputs : resolved
    let raw = try SegmentPipeline.rawStems(
      pcm, count: order.count, progress: progress, length: MegaSpectrum.length, fade: MegaSpectrum.fade
    ) { block in
      try transform.encode(block)
      try Task.checkCancellation()
      let prediction = try network.prediction(from: provider)
      var estimates = [String: PCM]()
      for name in outputs {
        try Task.checkCancellation()
        guard let mask = prediction.featureValue(for: name)?.multiArrayValue else {
          throw CocoaError(.fileReadCorruptFile)
        }
        let channels = try transform.decode(mask)
        estimates[name] = PCM(rate: 44100, left: channels[0], right: channels[1])
      }
      let parts = rawOutputs ? estimates : try resolveBowedBass(estimates)
      return try order.flatMap { name -> [[Float]] in
        guard let part = parts[name] else { throw CocoaError(.fileReadCorruptFile) }
        return [part.left, part.right]
      }
    }
    progress(1)
    return raw
  }

  /// Double bass belongs to two overlapping families in Mega. Resolve each
  /// window before overlap-add, so a later violin solo stays independent.
  static func resolveBowedBass(_ parts: [String: PCM]) throws -> [String: PCM] {
    guard let bass = parts["bass"], let strings = parts["bowed_strings"],
      let doubleBass = parts["double_bass"],
      bass.rate.isFinite, (8000...384000).contains(bass.rate),
      bass.rate == strings.rate, bass.rate == doubleBass.rate,
      bass.left.count == strings.left.count, bass.left.count == doubleBass.left.count
    else { throw CocoaError(.fileReadCorruptFile) }
    func dot(_ a: PCM, _ b: PCM) -> Double {
      Double(vDSP.dot(a.left, b.left)) + Double(vDSP.dot(a.right, b.right))
    }
    let power = dot(doubleBass, doubleBass), family = dot(strings, strings)
    let shared = dot(doubleBass, strings)
    let low = dot(bass, bass)
    // Look for the specialist at roughly unity gain in the family. Global
    // correlation alone drops the bass when the cello is louder. Leave a
    // distinct electric bass estimate alone.
    guard power > 0.04 * family, shared > 0.6 * power, shared < 2 * power,
      power > 0.5 * low, power > 10 * low || dot(bass, doubleBass) > 0.5 * sqrt(power * low)
    else { return parts }

    var result = parts
    let remainder = PCM(
      rate: strings.rate, left: vDSP.subtract(strings.left, doubleBass.left),
      right: vDSP.subtract(strings.right, doubleBass.right))
    let duplicate = shared > 0.95 * sqrt(power * family)
      && isBassLeakage(remainder, bass: doubleBass)
    if power > 1.5 * low {
      result["bass"] = duplicate
        ? PCM(rate: bass.rate,
              left: vDSP.linearInterpolate(strings.left, doubleBass.left, using: 0.5),
              right: vDSP.linearInterpolate(strings.right, doubleBass.right, using: 0.5))
        : doubleBass
    }
    if duplicate {
      let silence = [Float](repeating: 0, count: strings.left.count)
      result["bowed_strings"] = PCM(rate: strings.rate, left: silence, right: silence)
    } else {
      result["bowed_strings"] = remainder
    }
    return result
  }

  // A quieter second player can coexist with very high correlation. Look
  // for independent sound after subtraction. Measure bleed in 50 ms slices
  // so alternating over- and underestimates of a note don't cancel.
  private static func isBassLeakage(_ remainder: PCM, bass: PCM) -> Bool {
    let energy = Double(vDSP.sumOfSquares(remainder.left) + vDSP.sumOfSquares(remainder.right))
    let width = max(1, Int(bass.rate / 20))
    var overlap = 0.0
    for i in stride(from: 0, to: bass.left.count, by: width) {
      let span = i..<min(i + width, bass.left.count)
      overlap += abs(Double(vDSP.dot(bass.left[span], remainder.left[span]))
        + Double(vDSP.dot(bass.right[span], remainder.right[span])))
    }
    return overlap >= 0.5 * energy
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
