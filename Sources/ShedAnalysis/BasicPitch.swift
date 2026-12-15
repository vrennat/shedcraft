import Accelerate
import CoreML
import ShedAudio
import ShedCore

public struct PitchNote: Sendable {
  public let key: Int
  public let start, end: Int64
  // One signed third of a semitone per contour bin.
  public let bends: [Int8]
  public let strength: Float

  public func clipped(to range: Range<Int64>) -> PitchNote? {
    let a = max(start, range.lowerBound)
    let b = min(end, range.upperBound)
    guard a < b else { return nil }
    if a == start && b == end { return self }
    let first = Int((a - start) * Int64(bends.count) / (end - start))
    let last = Int(((b - start) * Int64(bends.count) + end - start - 1) / (end - start))
    return PitchNote(
      key: key, start: a, end: b, bends: Array(bends[first..<last]), strength: strength)
  }
}

public enum BasicPitch {
  public static func notes(
    _ pcm: PCM, offset: Int64, bass: Bool, model: Model, archive: Data,
    progress: ProgressHandler
  ) async throws -> [PitchNote] {
    let result = try await measured(
      pcm.delayed(by: offset), range: 0..<Int64(pcm.left.count),
      model: model, archive: archive, progress: progress)
    return bass ? bassLine(result.notes) : result.notes
  }

  /// Basic Pitch returns notes in onset order. Keep octave jumps, but discard
  /// weaker simultaneous harmonics that mostly sit inside a lower note.
  static func bassLine(_ notes: [PitchNote]) -> [PitchNote] {
    let candidates = notes.filter { (23...67).contains($0.key) }
    var sounding = [Int]()
    var ghosts = Set<Int>()
    for (i, note) in candidates.enumerated() {
      sounding.removeAll { candidates[$0].end <= note.start }
      for j in sounding {
        let other = candidates[j]
        let distance = abs(note.key - other.key)
        guard distance == 12 || distance == 24 else { continue }
        let (high, low) = note.key > other.key ? (i, j) : (j, i)
        let upper = candidates[high]
        let overlap = min(note.end, other.end) - note.start
        if upper.strength <= candidates[low].strength
          && overlap * 4 >= (upper.end - upper.start) * 3
        {
          ghosts.insert(high)
        }
      }
      sounding.append(i)
    }
    let result = candidates.indices.compactMap { ghosts.contains($0) ? nil : candidates[$0] }
    return result
  }

  static func measured(
    _ pcm: PCM, range: Range<Int64>, model: Model, archive: Data,
    progress: ProgressHandler
  ) async throws -> (notes: [PitchNote], prediction: Double) {
    guard model.id == ModelID.pitch.rawValue, range.lowerBound >= 0,
      range.upperBound <= pcm.left.count, !range.isEmpty, (8000...384000).contains(pcm.rate)
    else { throw CocoaError(.fileReadCorruptFile) }
    try model.verify(archive)
    try Task.checkCancellation()
    let staging = try StagingDirectory()
    defer { withExtendedLifetime(staging) {} }
    let package = try ModelID.pitch.unpack(archive, in: staging.url)
    let compiled = try await MLModel.compileModel(at: package)
    defer { try? FileManager.default.removeItem(at: compiled) }
    let configuration = MLModelConfiguration()
    configuration.computeUnits = .cpuOnly
    let network = try MLModel(contentsOf: compiled, configuration: configuration)
    let slice = Int(range.lowerBound)..<Int(range.upperBound)
    let mono = vDSP.multiply(0.5, vDSP.add(Array(pcm.left[slice]), Array(pcm.right[slice])))
    let samples = try BeatMel.resample(mono, from: pcm.rate)
    var prediction = 0.0
    var decoder = NoteDecoder()
    // Keep 142 central frames per window. Use exact hop multiples so
    // overlap removal never accumulates a timing error on long stems.
    let hop = 256
    for base in stride(from: 0, to: samples.count, by: 142 * hop) {
      try Task.checkCancellation()
      try autoreleasepool {
        var block = [Float](repeating: 0, count: 43844)
        let start = base - 15 * hop
        let src = max(0, start)..<min(samples.count, start + block.count)
        block.replaceSubrange(
          (src.lowerBound - start)..<(src.upperBound - start), with: samples[src])
        let tensor = MLShapedArray<Float>(scalars: block, shape: [1, 43844, 1])
        let input = try MLDictionaryFeatureProvider(dictionary: ["input_2": MLMultiArray(tensor)])
        let begin = ProcessInfo.processInfo.systemUptime
        let output = try network.prediction(from: input)
        prediction += ProcessInfo.processInfo.systemUptime - begin
        func read(_ name: String, _ width: Int) throws -> [Float] {
          guard let array = output.featureValue(for: name)?.multiArrayValue,
            array.shape.map({ $0.intValue }) == [1, 172, width], array.dataType == .float32
          else { throw CocoaError(.fileReadCorruptFile) }
          return MLShapedArray<Float>(array).scalars
        }
        let notes = try read("Identity_1", 88)
        let attacks = try read("Identity_2", 88)
        let contour = try read("Identity", 264)
        for row in 15..<157 {
          let sample = base + (row - 15) * hop
          if sample >= samples.count { break }
          let time = Int64((Double(sample) * pcm.rate / 22050).rounded()) + range.lowerBound
          decoder.consume(time, row: row, notes: notes, attacks: attacks, contour: contour)
        }
      }
      progress(min(1, Double(base + 142 * hop) / Double(samples.count)))
    }
    return (decoder.finish(range.upperBound), prediction)
  }
}

struct NoteDecoder {
  private var strengths = [Float](repeating: 0, count: 88)
  private var starts = [Int64](repeating: 0, count: 88)
  private var bends = [[Int8]](repeating: [], count: 88)
  private var attacking = [Bool](repeating: false, count: 88)
  private var result = [PitchNote]()

  mutating func consume(
    _ frame: Int64, row: Int, notes: [Float], attacks: [Float], contour: [Float]
  ) {
    for i in 0..<88 {
      let slot = row * 88 + i
      let attack = attacks[slot] >= 0.5
      let active = notes[slot] >= (bends[i].isEmpty ? 0.4 : 0.25)
      if !active || (attack && !attacking[i] && bends[i].count >= 6) { close(i, frame) }
      attacking[i] = attack
      guard active else { continue }
      if bends[i].isEmpty { starts[i] = frame }
      strengths[i] += notes[slot]
      let center = i * 3
      var best = center
      for j in max(0, center - 3)...min(263, center + 3) {
        if contour[row * 264 + j] > contour[row * 264 + best] { best = j }
      }
      bends[i].append(Int8(best - center))
    }
  }
  private mutating func close(_ i: Int, _ frame: Int64) {
    // Seven 256-sample hops at 22.05 kHz are about 81 ms. A brief
    // threshold crossing sustained only by decoder hysteresis is usually bleed.
    let mean = strengths[i] / Float(max(1, bends[i].count))
    if bends[i].count >= 7 && mean >= 0.42 && frame > starts[i] {
      result.append(
        PitchNote(key: i + 21, start: starts[i], end: frame, bends: bends[i], strength: mean))
    }
    strengths[i] = 0
    bends[i] = []
  }
  mutating func finish(_ end: Int64) -> [PitchNote] {
    for i in 0..<88 { close(i, end) }
    return result.sorted { $0.start < $1.start }
  }
}
