import Accelerate
import CoreML
import Foundation
import ShedAudio
import ShedCore

public struct Demucs: Sendable {
  private let variant: SeparationModel
  private let archive: Data
  public init(model: Model, archive: Data) throws {
    try model.verify(archive)
    guard let variant = SeparationModel(rawValue: model.id) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    self.variant = variant
    self.archive = archive
  }

  static func unpack(_ data: Data, in directory: URL) throws -> URL {
    try ModelID.demucs.unpack(data, in: directory)
  }

  public func split(_ pcm: PCM, source: AudioSourceRef, progress: ProgressHandler) async throws
    -> [StemAsset]
  {
    try await split(pcm, source: source, progress: progress, predictionTime: { _ in })
  }

  func split(
    _ pcm: PCM, source: AudioSourceRef, progress: ProgressHandler, predictionTime: (Double) -> Void
  ) async throws -> [StemAsset] {
    let raw = try await rawStems(
      pcm, source: source, progress: progress, predictionTime: predictionTime)
    return try SegmentPipeline.assets(
      raw, mix: pcm, source: source, model: variant, progress: progress)
  }

  /// Source-rate predictions in model order, before residual correction or WAV staging.
  func rawStems(
    _ pcm: PCM, source: AudioSourceRef, progress: ProgressHandler, predictionTime: (Double) -> Void
  ) async throws -> [PCM] {
    try Task.checkCancellation()
    let staging = try StagingDirectory()
    defer { withExtendedLifetime(staging) {} }
    let package = try Self.unpack(archive, in: staging.url)
    let compiled = try await MLModel.compileModel(at: package)
    defer { try? FileManager.default.removeItem(at: compiled) }
    try Task.checkCancellation()
    let config = MLModelConfiguration()
    config.computeUnits = .cpuOnly
    let network = try MLModel(contentsOf: compiled, configuration: config)
    let n = SegmentPipeline.length
    let input = try MLMultiArray(shape: [1, 2, NSNumber(value: n)], dataType: .float32)
    let transform = try DemucsSpectrum()
    let spectrum = try MLMultiArray(shape: [1, 4, 2048, 336], dataType: .float32)
    func modelInput(_ name: String, _ array: MLMultiArray) throws -> MLMultiArray {
      guard
        let constraint = network.modelDescription.inputDescriptionsByName[name]?
          .multiArrayConstraint,
        constraint.shape == array.shape, [.float16, .float32].contains(constraint.dataType)
      else { throw CocoaError(.fileReadCorruptFile) }
      if constraint.dataType == .float32 { return array }
      return try MLMultiArray(shape: array.shape, dataType: .float16)
    }
    let audioInput = try modelInput("audio_waveform", input)
    let freqInput = try modelInput("spectral_magnitude", spectrum)
    let provider = try MLDictionaryFeatureProvider(dictionary: [
      "audio_waveform": MLFeatureValue(multiArray: audioInput),
      "spectral_magnitude": MLFeatureValue(multiArray: freqInput),
    ])
    return try SegmentPipeline.rawStems(pcm, source: source, model: variant, progress: progress) {
      block in
      input.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, strides in
        for c in 0..<2 {
          for i in 0..<n { buffer[c * strides[1] + i * strides[2]] = block[c * n + i] }
        }
      }
      try transform.encode(block, into: spectrum)
      if input !== audioInput { input.transfer(to: audioInput) }
      if spectrum !== freqInput { spectrum.transfer(to: freqInput) }
      let start = ProcessInfo.processInfo.systemUptime
      let prediction = try network.prediction(from: provider)
      predictionTime(ProcessInfo.processInfo.systemUptime - start)
      func output(_ name: String, _ shape: [Int]) throws -> MLMultiArray {
        guard let array = prediction.featureValue(for: name)?.multiArrayValue,
          [.float16, .float32].contains(array.dataType), array.shape.map(\.intValue) == shape
        else { throw CocoaError(.fileReadCorruptFile) }
        if array.dataType == .float32 { return array }
        let floats = try MLMultiArray(shape: array.shape, dataType: .float32)
        array.transfer(to: floats)
        return floats
      }
      let wave = try output("time_output", [1, variant.sources.count * 2, n])
      let freq = try output("freq_output", [1, variant.sources.count * 4, 2048, 336])
      return try transform.decode(freq, adding: wave)
    }
  }
}

// HTDemucs._spec / _ispec in complex-as-channels mode. The pinned graph
// standardizes each input and restores each branch's scale before returning it.
final class DemucsSpectrum {
  private let forward, inverse: vDSP_DFT_Setup
  private let size = 4096, hop = 1024, frames = 336, pad = 1536
  private let length = SegmentPipeline.length
  // Periodic Hann, unitary DFT in both directions.
  private let window = (0..<4096).map { Float((1 - cos(Double($0) * .pi / 2048)) / 128) }

  init() throws {
    guard let f = vDSP_DFT_zop_CreateSetup(nil, 4096, .FORWARD) else {
      throw CocoaError(.featureUnsupported)
    }
    guard let i = vDSP_DFT_zop_CreateSetup(nil, 4096, .INVERSE) else {
      vDSP_DFT_DestroySetup(f)
      throw CocoaError(.featureUnsupported)
    }
    forward = f
    inverse = i
  }

  deinit {
    vDSP_DFT_DestroySetup(forward)
    vDSP_DFT_DestroySetup(inverse)
  }

  func encode(_ block: [Float], into spectrum: MLMultiArray) throws {
    var x = [Float](repeating: 0, count: size)
    let zero = x
    var real = x
    var imag = x
    try spectrum.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, stride in
      for c in 0..<2 {
        try Task.checkCancellation()
        for t in 0..<frames {
          // Centering and dropping two frames cancel. Reflect without repeating endpoints.
          let start = t * hop - pad
          for j in 0..<size {
            let k = abs(start + j)
            x[j] = block[c * length + (k < length ? k : 2 * length - 2 - k)] * window[j]
          }
          vDSP_DFT_Execute(forward, x, zero, &real, &imag)
          let base = 2 * c * stride[1] + t * stride[3]
          for k in 0..<size / 2 {
            let offset = base + k * stride[2]
            buffer[offset] = real[k]
            buffer[offset + stride[1]] = imag[k]
          }
        }
      }
    }
  }

  func decode(_ spectrum: MLMultiArray, adding wave: MLMultiArray) throws -> [[Float]] {
    var real = [Float](repeating: 0, count: size)
    var imag = real
    var x = real
    var unused = real
    return try spectrum.withUnsafeBufferPointer(ofType: Float.self) { buffer in
      let stride = spectrum.strides.map(\.intValue)
      return try wave.withUnsafeBufferPointer(ofType: Float.self) { samples in
        let step = wave.strides.map(\.intValue)
        return try (0..<wave.shape[1].intValue).map { c in
          try Task.checkCancellation()
          var output = (0..<length).map { samples[c * step[1] + $0 * step[2]] }
          for t in 0..<frames {
            let base = 2 * c * stride[1] + t * stride[3]
            real[0] = buffer[base]
            // DC imaginary and the omitted Nyquist bin stay zero.
            for k in 1..<size / 2 {
              let offset = base + k * stride[2]
              real[k] = buffer[offset]
              imag[k] = buffer[offset + stride[1]]
              real[size - k] = real[k]
              imag[size - k] = -imag[k]
            }
            vDSP_DFT_Execute(inverse, real, imag, &x, &unused)
            let start = t * hop - pad
            // Two zero frames restored at each end still contribute to the
            // window envelope. Four squared Hann windows sum to 3/2.
            for j in max(0, -start)..<min(size, length - start) {
              output[start + j] += x[j] * window[j] / 1.5
            }
          }
          return output
        }
      }
    }
  }
}
