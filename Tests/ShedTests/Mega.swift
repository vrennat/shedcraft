import Accelerate
import CoreML
import Foundation
import ShedAudio
import ShedCore
import Testing

@testable import ShedAnalysis

struct MegaTests {
  @Test func stereoMasks() throws {
    let dsp = try MegaSpectrum()
    let n = MegaSpectrum.length
    let left: [Float] = (0..<n).map { $0.isMultiple(of: 2) ? 0.5 : -0.5 }
    let right = (0..<n).map { Float(0.5 * sin(Double($0) * .pi / 16)) }
    try dsp.encode(left + right)
    #expect(dsp.input.dataType == .float16)
    #expect(dsp.input[[0, 2, 4096]].floatValue == 512)
    #expect(dsp.input[[0, 2, 259]].floatValue == -256)

    let mask = try MLMultiArray(shape: [1, 259, 4100], dataType: .float16)
    let values = try MLMultiArray(shape: mask.shape, dataType: .float32)
    values.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in
      buffer.update(repeating: 0)
    }
    values.transfer(to: mask)
    let muted = try dsp.decode(mask)
    #expect(muted.allSatisfy { vDSP.maximumMagnitude($0) == 0 })
    // A second head must still see the original mix. Preserve the left and
    // rotate the right channel by +90 degrees away from the reflected edges.
    values.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in
      for i in stride(from: 0, to: buffer.count, by: 4) {
        buffer[i] = 1
        buffer[i + 3] = 1
      }
    }
    values.transfer(to: mask)
    let channels = try dsp.decode(mask)
    #expect(vDSP.maximumMagnitude(vDSP.subtract(channels[0], left)) < 1e-5)
    #expect(abs(channels[1][4096] - 0.5) < 1e-5)
    #expect(abs(channels[1][4112] + 0.5) < 1e-5)
    mask[[0, 0, 0]] = NSNumber(value: Float.nan)
    #expect(throws: Error.self) { try dsp.decode(mask) }
    let bad = try MLMultiArray(shape: [1, 259, 4], dataType: .float16)
    #expect(throws: Error.self) { try dsp.decode(bad) }
    #expect(throws: Error.self) { try dsp.encode(Array(repeating: .nan, count: 2 * n)) }
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_MEGA_MODEL"] != nil))
  func localModel() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["SHED_MEGA_MODEL"])
    let count = 144017
    let left = (0..<count).map { Float(0.25 * sin(Double($0) * .pi / 60)) }
    let input = PCM(rate: 48000, left: left, right: left.map { $0 * 0.75 })
    let raw = try await MegaSeparator.separate(input, package: URL(fileURLWithPath: path)) { _ in }
    #expect(
      Set(raw.keys) == [.drums, .bass, .vocals, .guitar, .piano, .horns, .strings, .organ, .synth])
    for stem in raw.values {
      #expect(stem.rate == input.rate)
      #expect(stem.left.count == count)
      #expect(stem.left.allSatisfy(\.isFinite) && stem.right.allSatisfy(\.isFinite))
    }
    #expect(raw.values.contains { vDSP.maximumMagnitude($0.left) > 0.001 })
  }

  // x.bin and the eleven PyTorch estimates are planar stereo, 44.1 kHz float32.
  @Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_MEGA_REFERENCE"] != nil))
  func referenceWaveforms() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["SHED_MEGA_MODEL"])
    let reference = try #require(ProcessInfo.processInfo.environment["SHED_MEGA_REFERENCE"])
    let n = MegaSpectrum.length
    func samples(_ name: String) throws -> [Float] {
      let data = try Data(contentsOf: URL(fileURLWithPath: reference).appendingPathComponent(name))
      try #require(data.count == n * 2 * MemoryLayout<Float>.size)
      return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }
    let mix = try samples("x.bin")
    let input = PCM(rate: 44100, left: Array(mix.prefix(n)), right: Array(mix.suffix(n)))
    let url = URL(fileURLWithPath: path)
    let compiled = url.pathExtension == "mlmodelc" ? url : try await MLModel.compileModel(at: url)
    defer {
      if compiled != url { try? FileManager.default.removeItem(at: compiled) }
    }
    let raw = try await MegaSeparator.predict(
      input, package: compiled, progress: { _ in }, rawOutputs: true)
    #expect(FileManager.default.fileExists(atPath: compiled.path))
    try #require(raw.count == MegaSeparator.outputs.count)
    for (name, actual) in zip(MegaSeparator.outputs, raw) {
      let expected = try samples(name + ".f32")
      let delta = vDSP.subtract(actual.left + actual.right, expected)
      let error = sqrt(vDSP.sumOfSquares(delta) / vDSP.sumOfSquares(expected))
      print("Mega \(name) relative waveform error \(error)")
      #expect(error < 0.05)
    }
  }
}
