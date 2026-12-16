import Accelerate
import CoreML
import Foundation
import ShedAudio
import ShedCore
import Testing

@testable import ShedAnalysis

struct RoFormerTests {
  @Test func reflectedEdges() throws {
    let transform = try RoFormerSpectrum()
    let n = RoFormerSpectrum.length
    var block = [Float](repeating: 0, count: 2 * n)
    block[1] = 1
    block[2 * n - 2] = 1
    try transform.encode(block)
    // The first frame sees the impulse at ±1. The final frame is centered
    // one sample past the last sample, so it sees the impulse at -2 and 0.
    let input = transform.input
    let first = 1 + cos(Double.pi / 1024)
    let last = 1.5 + 0.5 * cos(Double.pi / 512)
    #expect(abs(input[[0, 0, 0, 0]].doubleValue - first) < 1e-6)
    #expect(abs(input[[0, 2, 0, 255]].doubleValue - last) < 1e-6)
  }

  @Test func stereoRoundTrip() throws {
    let transform = try RoFormerSpectrum()
    let n = RoFormerSpectrum.length
    let left: [Float] = (0..<n).map { $0.isMultiple(of: 2) ? 0.5 : -0.5 }
    let right = (0..<n).map { Float(0.25 + 0.5 * sin(Double($0) * .pi / 16)) }
    try transform.encode(left + right)
    let input = transform.input
    #expect(abs(input[[0, 0, 1024, 0]].floatValue - 512) < 0.001)
    #expect(abs(input[[0, 2, 0, 2]].floatValue - 256) < 0.001)
    #expect(abs(input[[0, 3, 64, 2]].floatValue + 256) < 0.001)
    let result = try MLMultiArray(shape: [1, 6, 4, 1025, 256], dataType: .float32)
    result.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, stride in
      buffer.update(repeating: 0)
      input.withUnsafeBufferPointer(ofType: Float.self) { source in
        buffer.baseAddress!.advanced(by: 5 * stride[1]).update(
          from: source.baseAddress!, count: source.count)
      }
    }
    let channels = try transform.decode(result)
    #expect(vDSP.maximumMagnitude(channels[0]) == 0)
    #expect(vDSP.maximumMagnitude(vDSP.subtract(channels[10], left)) < 1e-5)
    #expect(vDSP.maximumMagnitude(vDSP.subtract(channels[11], right)) < 1e-5)
    #expect(throws: Error.self) { try transform.decode(input) }
    var bad = left + right
    bad[n] = .nan
    #expect(throws: Error.self) { try transform.encode(bad) }
  }

  @Test(arguments: [37, RoFormerSpectrum.length + 17])
  func overlapAndPadding(count: Int) async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let left = (0..<count).map { Float($0 + 1) / Float(count) }
    let song = PCM(rate: 44100, left: left, right: left.map { -$0 })
    let source = try await makeProject(dir, song).primarySource
    let n = RoFormerSpectrum.length
    var calls = 0
    let raw = try SegmentPipeline.rawStems(
      song, source: source, model: .detailed, progress: { _ in },
      length: n, fade: RoFormerSpectrum.fade
    ) { block in
      calls += 1
      let level = [Float](repeating: Float(calls), count: n)
      return [Array(block.prefix(n)), Array(block.suffix(n))] + Array(repeating: level, count: 10)
    }
    #expect(SeparationModel.detailed.sources == [.bass, .drums, .other, .vocals, .guitar, .piano])
    #expect(vDSP.maximumMagnitude(vDSP.subtract(raw[0].left, song.left)) < 1e-6)
    #expect(vDSP.maximumMagnitude(vDSP.subtract(raw[0].right, song.right)) < 1e-6)
    #expect(calls == (count > n ? 2 : 1))
    #expect(raw[5].left.first == 1)
    #expect(raw[5].left.last == Float(calls))
    if count > n {
      #expect(abs(raw[5].left[n * 5 / 8] - 1.14645) < 0.0001)
      #expect(raw[5].left[n - 1] == 2)
    }
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_ROFORMER_ARCHIVE"] != nil))
  func localArchive() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["SHED_ROFORMER_ARCHIVE"])
    let registry = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
        "Models/registry.json")
    let model = try Model.read(registry, id: .roformer)
    let archive = try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
    let separator = try RoFormer(model: model, archive: archive)
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let song = fixture(0.5)
    let source = try await makeProject(dir, song).primarySource
    let raw = try await separator.rawStems(song, source: source) { _ in }
    #expect(raw.count == 6)
    #expect(raw.allSatisfy { $0.rate == song.rate && $0.left.count == song.left.count })
    #expect(raw.contains { vDSP.maximumMagnitude($0.left) > 0.01 })
  }
}
