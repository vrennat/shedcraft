import CoreML
import Foundation
import ShedAudio
import ShedCore

public struct Demucs: StemSeparator {
  private let model: Model
  private let archive: Data
  public init(model: Model, archive: Data) throws {
    try model.verify(archive)
    self.model = model
    self.archive = archive
  }

  // The only input is the verified archive snapshot. Stream individual
  // members to fixed names, never extract archive-supplied paths or links.
  static func unpack(_ data: Data, in directory: URL) throws -> URL {
    let zip = directory.appendingPathComponent("source.zip")
    try data.write(to: zip, options: .withoutOverwriting)
    func unzip(_ arguments: [String], limit: Int) throws -> Data {
      let process = Process()
      let pipe = Pipe()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
      process.arguments = arguments
      process.environment = ["LC_ALL": "C"]
      process.standardOutput = pipe
      process.standardError = FileHandle.nullDevice
      try process.run()
      defer { if process.isRunning { process.terminate() } }
      var result = Data()
      while let block = try pipe.fileHandleForReading.read(upToCount: 1 << 20), !block.isEmpty {
        try Task.checkCancellation()
        guard result.count + block.count <= limit else { throw CocoaError(.fileReadTooLarge) }
        result.append(block)
      }
      process.waitUntilExit()
      guard process.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
      return result
    }
    let names = String(decoding: try unzip(["-Z1", zip.path], limit: 65536), as: UTF8.self)
      .split(separator: "\n").map(String.init)
    let manifests = names.filter {
      $0.hasSuffix(".mlpackage/Manifest.json") && !$0.hasPrefix("__MACOSX/")
    }
    guard manifests.count == 1, let manifest = manifests.first,
      manifest.wholeMatch(of: /[a-zA-Z0-9_-]+\.mlpackage\/Manifest\.json/) != nil
    else { throw CocoaError(.fileReadCorruptFile) }
    let prefix = String(manifest.dropLast("Manifest.json".count))
    let package = directory.appendingPathComponent("HTDemucs.mlpackage")
    for member in [
      "Manifest.json", "Data/com.apple.CoreML/model.mlmodel",
      "Data/com.apple.CoreML/weights/weight.bin",
    ] {
      guard names.filter({ $0 == prefix + member }).count == 1 else {
        throw CocoaError(.fileReadCorruptFile)
      }
      let dest = package.appendingPathComponent(member)
      try FileManager.default.createDirectory(
        at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
      let bytes = try unzip(["-p", zip.path, prefix + member], limit: 256 << 20)
      try bytes.write(to: dest, options: .withoutOverwriting)
    }
    return package
  }

  public func split(_ pcm: PCM, source: AudioSourceRef, progress: ProgressHandler) async throws
    -> [StemAsset]
  {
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
    let provider = try MLDictionaryFeatureProvider(dictionary: [
      "mix": MLFeatureValue(multiArray: input)
    ])
    return try SegmentPipeline.split(pcm, source: source, generator: model.id, progress: progress) {
      block in
      input.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, strides in
        for c in 0..<2 {
          for i in 0..<n { buffer[c * strides[1] + i * strides[2]] = block[c * n + i] }
        }
      }
      let prediction = try network.prediction(from: provider)
      guard let output = prediction.featureValue(for: "sources")?.multiArrayValue,
        output.dataType == .float32,
        [[1, 8, n], [1, 4, 2, n]].contains(output.shape.map(\.intValue))
      else { throw CocoaError(.fileReadCorruptFile) }
      return output.withUnsafeBufferPointer(ofType: Float.self) { buffer in
        let strides = output.strides.map(\.intValue)
        return (0..<8).map { c in
          let start = strides.count == 3 ? c * strides[1] : c / 2 * strides[1] + c % 2 * strides[2]
          return (0..<n).map { buffer[start + $0 * strides.last!] }
        }
      }
    }
  }
}
