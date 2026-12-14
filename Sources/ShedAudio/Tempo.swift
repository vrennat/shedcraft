import Accelerate

/// A model-free constant-tempo estimate: spectral-flux onsets, autocorrelation,
/// then a comb fit over the whole recording. Beat This! handles tempo changes.
public enum TempoEstimate {
  public struct Result: Sendable, Equatable {
    public let bpm: Double
    public let barOne: Int64
  }

  private static let size = 1024

  public static func find(_ pcm: PCM) -> Result? {
    let hop = Int(pcm.rate / 100)
    let rate = pcm.rate / Double(hop)
    let count = (pcm.left.count - size) / hop
    guard count > Int(rate * 8), let setup = vDSP_create_fftsetup(10, FFTRadix(kFFTRadix2))
    else { return nil }
    defer { vDSP_destroy_fftsetup(setup) }

    var window = [Float](repeating: 0, count: size)
    vDSP_hann_window(&window, vDSP_Length(size), Int32(vDSP_HANN_NORM))
    var onset = [Float](repeating: 0, count: count)
    var low = [Float](repeating: 0, count: count)
    var frame = [Float](repeating: 0, count: size)
    var real = [Float](repeating: 0, count: size / 2)
    var imaginary = [Float](repeating: 0, count: size / 2)
    var previous = [Float](repeating: 0, count: size / 2)
    for i in 0..<count {
      let start = i * hop
      for k in 0..<size {
        frame[k] = (pcm.left[start + k] + pcm.right[start + k]) / 2 * window[k]
      }
      real.withUnsafeMutableBufferPointer { r in
        imaginary.withUnsafeMutableBufferPointer { m in
          var split = DSPSplitComplex(realp: r.baseAddress!, imagp: m.baseAddress!)
          frame.withUnsafeBytes {
            vDSP_ctoz(
              $0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1,
              vDSP_Length(size / 2))
          }
          vDSP_fft_zrip(setup, &split, 1, 10, FFTDirection(FFT_FORWARD))
        }
      }
      for k in 1..<size / 2 {
        let magnitude = log1p(hypot(real[k], imaginary[k]))
        let rise = max(0, magnitude - previous[k])
        previous[k] = magnitude
        onset[i] += rise
        if k < 5 { low[i] += rise }
      }
    }
    onset[0] = 0
    low[0] = 0
    // Keep only peaks above the local average.
    let radius = Int(rate / 4)
    var sums = [Float](repeating: 0, count: count + 1)
    for i in 0..<count { sums[i + 1] = sums[i] + onset[i] }
    let envelope = (0..<count).map { i in
      let a = max(0, i - radius)
      let b = min(count, i + radius + 1)
      return max(0, onset[i] - (sums[b] - sums[a]) / Float(b - a))
    }
    guard envelope.max()! > 1 else { return nil }

    var best = (score: 0.0, bpm: 0.0)
    for lag in Int(rate * 60 / 200)...Int(rate * 60 / 55) {
      var sum: Float = 0
      envelope.withUnsafeBufferPointer {
        vDSP_dotpr(
          $0.baseAddress!, 1, $0.baseAddress! + lag, 1, &sum, vDSP_Length(count - lag))
      }
      let bpm = rate * 60 / Double(lag)
      let octaves = log2(bpm / 115) / 0.9
      let score = Double(sum) / Double(count - lag) * exp(-0.5 * octaves * octaves)
      if score > best.score { best = (score, bpm) }
    }
    guard best.bpm > 0 else { return nil }

    func value(_ values: [Float], _ position: Double) -> Float {
      let i = Int(position)
      guard i >= 0, i + 1 < count else { return 0 }
      let t = Float(position - Double(i))
      return values[i] * (1 - t) + values[i + 1] * t
    }
    var fit = (score: -1.0, bpm: best.bpm, phase: 0.0)
    for step in -150...150 {
      let bpm = best.bpm * (1 + Double(step) / 5000)
      let period = rate * 60 / bpm
      for phase in stride(from: 0.0, to: period, by: 1) {
        var sum: Float = 0
        var beats = 0
        for position in stride(from: phase, to: Double(count - 1), by: period) {
          sum += value(envelope, position)
          beats += 1
        }
        let score = Double(sum) / Double(max(1, beats))
        if score > fit.score { fit = (score, bpm, phase) }
      }
    }
    let bpm = abs(fit.bpm - fit.bpm.rounded()) < 0.15 ? fit.bpm.rounded() : fit.bpm
    let period = rate * 60 / fit.bpm
    // Call the beat class with the most bass onsets the downbeat.
    var bass = [Float](repeating: 0, count: 4)
    for (i, position) in stride(from: fit.phase, to: Double(count - 1), by: period).enumerated() {
      bass[i % 4] += value(low, position)
    }
    let first = bass.indices.max { bass[$0] < bass[$1] }!
    // A frame reports the onset that enters the far half of its window.
    let seconds = (fit.phase + Double(first) * period) / rate + Double(size) * 0.6 / pcm.rate
    return Result(bpm: bpm, barOne: min(Int64(pcm.left.count - 1), Int64(seconds * pcm.rate)))
  }
}
