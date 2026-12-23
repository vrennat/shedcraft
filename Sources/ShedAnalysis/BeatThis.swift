import Accelerate
import CoreML
import ShedAudio
import ShedCore

public struct BeatPrediction: Sendable {
  public let beats, downbeats: [SourceFrame]
  /// Beats in passages with no pulse steady enough to click along to.
  public let unsteady: Set<SourceFrame>

  init(beats: [SourceFrame], downbeats: [SourceFrame], unsteady: Set<SourceFrame> = []) {
    self.beats = beats
    self.downbeats = downbeats
    self.unsteady = unsteady
  }
}

// CPJKU/beat_this preprocessing.py. Slaney frequency scale, without area
// normalization. Each triangle only touches a small range of FFT bins.
enum BeatMel {
  static let filters: [(Int, [Float])] = {
    let step = log(6.4) / 27
    let low = 30.0 * 3 / 200
    let high = 15 + log(11.0) / step
    let edges: [Float] = (0...129).map { i in
      let m = low + (high - low) * Double(i) / 129
      return Float(m < 15 ? m * 200 / 3 : 1000 * exp(step * (m - 15)))
    }
    return (0..<128).map { i in
      let a = edges[i]
      let b = edges[i + 1]
      let c = edges[i + 2]
      let hz: Float = 22050 / 1024
      let first = Int(ceil(a / hz))
      let weights = (first...Int(c / hz)).map { k in
        let x = Float(k) * hz
        return min((x - a) / (b - a), (c - x) / (c - b))
      }
      return (first, weights)
    }
  }()

  // Approximate the upstream soxr HQ linear-phase low pass at 22.05 kHz.
  // Polyphase windowed sinc, with zeros beyond the ends of the recording.
  static func resample(_ mono: [Float], from rate: Double) throws -> [Float] {
    if rate == 22050 { return mono }
    let ratio = rate / 22050
    let cutoff = 0.95687 / max(1, ratio)
    let radius = Int(ceil(92 * max(1, ratio)))
    let width = 2 * radius + 1
    let input = [Float](repeating: 0, count: radius) + mono + [Float](repeating: 0, count: radius)
    var output = [Float](repeating: 0, count: max(1, Int((Double(mono.count) / ratio).rounded())))
    var filters = [Int: [Float]]()
    let phases = 4096
    try input.withUnsafeBufferPointer { samples in
      for i in output.indices {
        if i % 16384 == 0 { try Task.checkCancellation() }
        let position = Double(i) * ratio
        let start = Int(position)
        let phase = Int(((position - Double(start)) * Double(phases)).rounded())
        if filters[phase] == nil {
          filters[phase] = (-radius...radius).map { j in
            let x = Double(j) - Double(phase) / Double(phases)
            let w = Double.pi * x / Double(radius)
            let window = 0.35875 + 0.48829 * cos(w) + 0.14128 * cos(2 * w) + 0.01168 * cos(3 * w)
            return Float(x == 0 ? cutoff : window * sin(.pi * x * cutoff) / (.pi * x))
          }
        }
        vDSP_dotpr(
          samples.baseAddress! + start, 1, filters[phase]!, 1, &output[i], vDSP_Length(width))
      }
    }
    return output
  }

  static func encode(_ pcm: PCM) throws -> [Float] {
    try Task.checkCancellation()
    guard (8000...384000).contains(pcm.rate) else { throw CocoaError(.fileReadCorruptFile) }
    let mono = vDSP.multiply(0.5, vDSP.add(pcm.left, pcm.right))
    let samples = try resample(mono, from: pcm.rate)
    guard let fft = vDSP_DFT_zop_CreateSetup(nil, 1024, .FORWARD) else {
      throw CocoaError(.featureUnsupported)
    }
    defer { vDSP_DFT_DestroySetup(fft) }
    let window = (0..<1024).map { 0.5 - 0.5 * cos(2 * Float.pi * Float($0) / 1024) }
    let zero = [Float](repeating: 0, count: 1024)
    var input = zero
    var real = zero
    var imag = zero
    var mel = [Float]()
    mel.reserveCapacity((1 + samples.count / 441) * 128)
    for center in stride(from: 0, through: samples.count, by: 441) {
      if mel.count % (128 * 64) == 0 { try Task.checkCancellation() }
      for j in 0..<1024 {
        // Centered, reflect padding (repeat reflections for very short clips).
        let t = abs(center + j - 512)
        let period = max(1, 2 * (samples.count - 1))
        let k = t < samples.count ? t : min(t % period, period - t % period)
        input[j] = samples[k] * window[j]
      }
      vDSP_DFT_Execute(fft, input, zero, &real, &imag)
      for i in 0...512 { real[i] = sqrt(real[i] * real[i] + imag[i] * imag[i]) / 32 }
      for (first, weights) in filters {
        var sum: Float = 0
        for j in weights.indices { sum += weights[j] * real[first + j] }
        mel.append(log1p(1000 * sum))
      }
    }
    return mel
  }
}

public struct BeatThis: Sendable {
  private let archive: Data
  public init(model: Model, archive: Data) throws {
    guard model.id == ModelID.beats.rawValue else { throw CocoaError(.fileReadCorruptFile) }
    try model.verify(archive)
    self.archive = archive
  }

  public func track(_ pcm: PCM, progress: ProgressHandler) async throws -> BeatPrediction {
    let logits = try logits(pcm, progress: progress)
    return try Self.pick(logits, rate: pcm.rate, length: Int64(pcm.left.count))
  }

  /// The network's beat and downbeat evidence, 50 values a second. Upstream
  /// makes one pass. A second, shifted pass is averaged in unless `once`.
  func logits(_ pcm: PCM, once: Bool = false, progress: ProgressHandler) throws -> Logits {
    try Task.checkCancellation()
    let staging = try StagingDirectory()
    defer { withExtendedLifetime(staging) {} }
    let url = try ModelID.beats.unpack(archive, in: staging.url)
    let config = MLModelConfiguration()
    config.computeUnits = .cpuOnly
    let mel = try BeatMel.encode(pcm)
    if mel.count / 128 < 1488 {
      try Self.maskPadding(in: url, length: mel.count / 128 + 12)
    }
    try Task.checkCancellation()
    let model = try MLModel(contentsOf: url, configuration: config)
    let input = try MLMultiArray(shape: [1, 1500, 128], dataType: .float32)
    let provider = try MLDictionaryFeatureProvider(dictionary: [
      "spect": MLFeatureValue(multiArray: input)
    ])
    let passes = once ? Self.aggregate : Self.ensemble
    let logits = try passes(mel, progress) { chunk in
      try autoreleasepool {
        try input.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, strides in
          guard strides[1] == 128, strides[2] == 1 else { throw CocoaError(.featureUnsupported) }
          _ = buffer.update(from: chunk)
        }
        let result = try model.prediction(from: provider)
        func read(_ name: String) throws -> [Float] {
          guard let a = result.featureValue(for: name)?.multiArrayValue,
            a.dataType == .float32, a.shape == [1, 1500]
          else { throw CocoaError(.fileReadCorruptFile) }
          return a.withUnsafeBufferPointer(ofType: Float.self) { buffer in
            let stride = a.strides[1].intValue
            return (0..<1500).map { buffer[$0 * stride] }
          }
        }
        return try (read("beat"), read("downbeat"))
      }
    }
    try Task.checkCancellation()
    return logits
  }

  typealias Logits = ([Float], [Float])

  // This Core ML export goes weak on some 30 s windows of real songs: doubled
  // beats and near-zero confidence that vanish when the window moves. Average
  // a second pass whose windows are shifted by half. Leading zeros are silence.
  static func ensemble(
    _ mel: [Float], progress: ProgressHandler,
    predict: ([Float]) throws -> Logits
  ) throws -> Logits {
    let shift = 744
    // A single window has nothing to move against (and is masked to length).
    guard mel.count / 128 > 2 * shift else {
      return try aggregate(mel, progress: progress, predict: predict)
    }
    let first = try aggregate(mel, progress: { progress($0 / 2) }, predict: predict)
    let second = try aggregate(
      [Float](repeating: 0, count: shift * 128) + mel,
      progress: { progress(0.5 + $0 / 2) }, predict: predict)
    func mean(_ a: [Float], _ b: [Float]) -> [Float] {
      a.indices.map { (a[$0] + b[shift + $0]) / 2 }
    }
    return (mean(first.0, second.0), mean(first.1, second.1))
  }

  // The network often marks the half bar as a downbeat too. Choose barlines
  // that keep one meter for the song, leaving it only on sustained evidence.
  // `strength` is the downbeat logit at each beat. Returns beat indices.
  static func barlines(_ strength: [Float], meter: Int) -> [Int] {
    guard meter > 1, !strength.isEmpty else { return Array(strength.indices) }
    let penalty: Float = 20
    let states = 2 * meter
    // state = beats since the last barline; a pickup may start at any of them.
    var score = (0..<states).map { $0 == 0 ? strength[0] : $0 < meter ? 0 : -.infinity }
    var back = [[Int]]()
    for value in strength.dropFirst() {
      var next = [Float](repeating: -.infinity, count: states)
      var from = [Int](repeating: 0, count: states)
      for p in 0..<states {
        // A long bar already paid when it passed the meter.
        let start = score[p] + value - (p >= meter - 1 ? 0 : penalty)
        if start > next[0] { (next[0], from[0]) = (start, p) }
        guard p + 1 < states else { continue }
        let stay = score[p] - (p + 1 == meter ? penalty : 0)
        if stay > next[p + 1] { (next[p + 1], from[p + 1]) = (stay, p) }
      }
      score = next
      back.append(from)
    }
    var p = score.indices.max { score[$0] < score[$1] }!
    var result = [Int]()
    for i in strength.indices.reversed() {
      if p == 0 { result.append(i) }
      if i > 0 { p = back[i - 1][p] }
    }
    return result.reversed()
  }

  // The usual number of beats between picked downbeats. Half bars can outvote
  // whole bars, so four wins over two when it appears often enough.
  static func meter(_ positions: [Int]) -> Int {
    let widths = zip(positions, positions.dropFirst()).map { $1 - $0 }
      .filter { (2...12).contains($0) }
    let counts = Dictionary(grouping: widths, by: { $0 }).mapValues(\.count)
    let usual = counts.keys.sorted().max { counts[$0]! < counts[$1]! } ?? 4
    return usual == 2 && 4 * counts[4, default: 0] >= counts[2, default: 0] ? 4 : usual
  }

  // split_piece + aggregate_prediction(keep_first). Slide the last window
  // left, overwrite overlaps in reverse order and discard six frames per edge.
  static func aggregate(
    _ mel: [Float], progress: ProgressHandler,
    predict: ([Float]) throws -> Logits
  ) throws -> Logits {
    let count = mel.count / 128
    var starts = Array(stride(from: -6, to: count - 6, by: 1488))
    if count > 1488 { starts[starts.count - 1] = count - 1494 }
    var beats = [Float](repeating: -1000, count: count)
    var downbeats = beats
    for (index, start) in starts.reversed().enumerated() {
      try Task.checkCancellation()
      let a = max(0, start)
      let b = min(start + 1500, count)
      // The fixed Core ML tensor needs trailing zeros for sub-window audio.
      var chunk = [Float](repeating: 0, count: 1500 * 128)
      chunk.replaceSubrange((a - start) * 128..<(b - start) * 128, with: mel[a * 128..<b * 128])
      let (beat, down) = try predict(chunk)
      for i in (start + 6)..<min(count, start + 1494) {
        beats[i] = beat[i - start]
        downbeats[i] = down[i - start]
      }
      progress(Double(index + 1) / Double(starts.count))
    }
    return (beats, downbeats)
  }

  static func pick(_ logits: Logits, rate: Double, length: Int64) throws -> BeatPrediction {
    let beats = try BeatPath().decode(logits.0)
    // The downbeats the network marks, each on its nearest beat.
    var marked = [Int]()
    var nearest = 0
    for i in logits.1.indices where logits.1[i] > 0 && !beats.isEmpty {
      guard logits.1[i] == logits.1[max(i - 3, 0)...min(i + 3, logits.1.count - 1)].max() else {
        continue
      }
      while nearest + 1 < beats.count && abs(beats[nearest + 1] - i) < abs(beats[nearest] - i) {
        nearest += 1
      }
      if marked.last != nearest { marked.append(nearest) }
    }
    if marked.count > 4 {  // too few to establish a meter
      marked = barlines(beats.map { BeatPath.peak(logits.1, $0) }, meter: meter(marked))
    }
    let frames = beats.map { min(length - 1, Int64((Double($0) * rate / 50).rounded())) }
    return BeatPrediction(
      beats: frames, downbeats: marked.map { frames[$0] },
      unsteady: Set(BeatPath.unsteady(beats, in: logits.0).map { frames[$0] }))
  }
}

extension BeatThis {
  // split_piece returns a shorter tensor for <1488 frames. The fixed-size
  // export has no length input. Keep the 6 real context frames on both sides
  // and mask only the remaining tail at each operation that mixes time.
  // Work on the private, verified staging copy only. No weight changes.
  static func maskPadding(in bundle: URL, length: Int) throws {
    let url = bundle.appendingPathComponent("model.mil")
    var program = try String(contentsOf: url, encoding: .utf8)
    func mask(_ name: String, _ valid: String, _ pad: String) -> String {
      let values = (0..<1500).map { $0 < length ? valid : pad }.joined(separator: ", ")
      return """
        tensor<fp32, [1500]> \(name) = const()[name = tensor<string, []>("\(name)"), val = tensor<fp32, [1500]>([\(values)])];
        """
    }
    let masks =
      mask("timeValid", "0x1p+0", "0x0p+0") + "\n" + mask("timeBias", "0x0p+0", "-0x1p+14")
    guard let start = program.range(of: "spect) {") else { throw CocoaError(.fileReadCorruptFile) }
    program.insert(contentsOf: "\n" + masks + "\n", at: start.upperBound)
    // Time is the last axis of each convolution input and of the temporal
    // attention scores. Mask keys before softmax, and zero convolution edges.
    for name in ["input_3", "input_49", "input_95", "input_141"]
      + [1, 3, 5, 6, 7, 8, 9, 10, 11].map({ "matmul_\($0)" })
    {
      let input = " \(name) = "
      guard let range = program.range(of: input),
        let line = program[..<range.lowerBound].lastIndex(of: "\n"),
        let end = program[range.upperBound...].firstIndex(of: ";")
      else { throw CocoaError(.fileReadCorruptFile) }
      let tensor = String(program[program.index(after: line)..<range.lowerBound])
      let op =
        name.hasPrefix("matmul")
        ? "add(x = raw_\(name), y = timeBias)" : "mul(x = raw_\(name), y = timeValid)"
      let statement = "\n\(tensor) \(name) = \(op)[name = tensor<string, []>(\"mask_\(name)\")];"
      let operation = program[range.upperBound...end]
      program.replaceSubrange(
        range.lowerBound...end, with: " raw_\(name) = " + operation + statement)
    }
    try program.write(to: url, atomically: true, encoding: .utf8)
  }
}
