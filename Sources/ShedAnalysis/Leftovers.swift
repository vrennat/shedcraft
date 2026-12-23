import Accelerate
import Foundation
import ShedAudio

/// The sound no fader claimed. Either it holds an instrument Auto has no fader for, or it is
/// crumbs of the parts themselves: room sound, leakage and the model's own error.
enum Leftovers {
  /// The loudest four seconds that the parts can't explain, relative to the whole recording.
  /// Above this level there is an instrument in there. See docs/auto-stems.md for the test.
  static let instrumentDB = -19.0

  /// Gives the leftovers back to the parts they most likely came from. The result still adds
  /// up to the recording. Returns nil if the leftovers hold an instrument of their own.
  static func returned(_ rest: PCM, to parts: [PCM], mix: PCM) throws -> [PCM]? {
    let n = mix.left.count
    guard !parts.isEmpty, n > 0, (parts + [rest]).allSatisfy({
      $0.rate == mix.rate && $0.left.count == n && $0.right.count == n
    }) else { throw CocoaError(.fileReadCorruptFile) }
    let stft = try StereoSTFT(rate: mix.rate)
    let hop = stft.hop, bins = stft.bins
    let bin = Double(stft.size) / mix.rate
    // Lower than this, what's missing is a bass note or the ring of a drum.
    let telling = min(bins, Int((200 * bin).rounded()))..<min(bins, Int((16000 * bin).rounded()))

    // A room keeps sounding after the part stops, so each part explains a half-second tail.
    let decay = Float(pow(10, -6 * Double(hop) / mix.rate / 0.5))
    var tails = parts.map { _ in [Float](repeating: 0, count: bins) }

    let energy = [mix.left, mix.right].reduce(0.0) { $0 + Double(vDSP.sumOfSquares($1)) }
    let loudness = energy / Double(n) * Double(stft.size * stft.size) / 4
    guard loudness > 0 else { return parts }
    let frames = 1 + (n - 1 + stft.size - hop) / hop
    let span = min(frames, max(1, Int((4 * mix.rate / Double(hop)).rounded())))
    var unexplained = [Double]()

    // Each decision looks four frames ahead and four behind.
    let reach = 4
    var ring = [Frame?](repeating: nil, count: 2 * reach + 1)
    var result = parts.map { Stereo(left: $0.left, right: $0.right) }
    var remaining = Stereo(left: rest.left, right: rest.right)
    for t in 0..<(frames + reach) {
      try Task.checkCancellation()
      ring.removeFirst()
      if t < frames {
        let start = t * hop - stft.size + hop
        let spectrum = stft.forward(rest, at: start)
        for (k, part) in parts.enumerated() {
          let power = stft.power(stft.forward(part, at: start))
          tails[k] = vDSP.add(multiplication: (tails[k], decay), multiplication: (power, 1 - decay))
        }
        ring.append(Frame(start: start, spectrum: spectrum, power: stft.power(spectrum), tails: tails))
      } else {
        ring.append(nil)
      }
      guard let frame = ring[reach] else { continue }

      let near = ring.compactMap { $0 }
      let loud = smooth(near.map(\.power), width: 9)
      let explained = smooth(near.flatMap(\.tails), width: 9)
      var own = vDSP.divide(vDSP.subtract(loud, explained), vDSP.add(1e-20, loud))
      own = vDSP.clip(own, to: 0...1)
      let kept = vDSP.multiply(frame.power, vDSP.square(own))
      unexplained.append(Double(vDSP.sum(kept[telling])))
      if unexplained.count >= span {
        let level = unexplained.suffix(span).reduce(0, +) / Double(span) / loudness
        if 10 * log10(max(level, 1e-30)) > instrumentDB { return nil }
      }

      // Share by the fourth root of power. Sharing in proportion to power hands a quiet
      // part's own sound to the louder one beside it.
      let beside = ring[(reach - 1)...(reach + 1)].compactMap { $0 }
      let weights = parts.indices.map { k in
        vForce.sqrt(vForce.sqrt(vDSP.add(1e-20, smooth(beside.map { $0.tails[k] }, width: 3))))
      }
      let total = weights.dropFirst().reduce(weights[0]) { vDSP.add($0, $1) }
      for k in parts.indices.dropLast() {
        let piece = stft.inverse(frame.spectrum, gain: vDSP.divide(weights[k], total))
        result[k].add(piece, at: frame.start)
        remaining.add(piece, at: frame.start, scale: -1)
      }
    }
    // The final share is whatever remains, so rounding can't change the sum.
    result[parts.count - 1].add(remaining, at: 0)
    return result.map { PCM(rate: mix.rate, left: $0.left, right: $0.right) }
  }

  private struct Frame {
    let start: Int
    let spectrum: StereoSTFT.Spectrum
    let power: [Float]
    let tails: [[Float]]
  }

  /// Adds the rows together, then averages across neighboring frequencies.
  private static func smooth(_ rows: [[Float]], width: Int) -> [Float] {
    let sum = rows.dropFirst().reduce(rows[0]) { vDSP.add($0, $1) }
    let edge = width / 2
    let padded = [Float](repeating: sum[0], count: edge) + sum
      + [Float](repeating: sum[sum.count - 1], count: edge)
    return vDSP.multiply(1 / Float(width), vDSP.slidingWindowSum(padded, usingWindowLength: width))
  }
}

private struct Stereo {
  var left, right: [Float]

  mutating func add(_ piece: Stereo, at start: Int, scale: Float = 1) {
    let from = max(0, -start), to = min(piece.left.count, left.count - start)
    guard from < to else { return }
    func add(_ x: [Float], to y: inout [Float]) {
      x.withUnsafeBufferPointer { x in
        y.withUnsafeMutableBufferPointer { y in
          var scale = scale
          let target = y.baseAddress! + start + from
          vDSP_vsma(x.baseAddress! + from, 1, &scale, target, 1, target, 1, vDSP_Length(to - from))
        }
      }
    }
    add(piece.left, to: &left)
    add(piece.right, to: &right)
  }
}

/// Both channels in one complex transform, left as the real part and right as the imaginary.
/// A real gain that is the same at positive and negative frequencies keeps them apart.
private final class StereoSTFT {
  struct Spectrum { var real, imag: [Float] }

  let size, hop, bins: Int
  private let window: [Float]
  private let ahead, back: vDSP_DFT_Setup

  init(rate: Double) throws {
    // About 93 ms at any sample rate.
    size = max(256, 1 << Int(log2(rate * 4096 / 44100).rounded()))
    hop = size / 4
    bins = size / 2 + 1
    let step = 2 * Double.pi / Double(size)
    window = (0..<size).map { Float(sqrt(0.5 - 0.5 * cos(step * Double($0)))) }
    guard let ahead = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(size), .FORWARD) else {
      throw CocoaError(.featureUnsupported)
    }
    guard let back = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(size), .INVERSE) else {
      vDSP_DFT_DestroySetup(ahead)
      throw CocoaError(.featureUnsupported)
    }
    self.ahead = ahead
    self.back = back
  }

  deinit {
    vDSP_DFT_DestroySetup(ahead)
    vDSP_DFT_DestroySetup(back)
  }

  func forward(_ pcm: PCM, at start: Int) -> Spectrum {
    func windowed(_ channel: [Float]) -> [Float] {
      let from = max(0, -start), to = min(size, channel.count - start)
      if from == 0 && to == size { return vDSP.multiply(channel[start..<start + size], window) }
      var x = [Float](repeating: 0, count: size)
      for j in from..<max(from, to) { x[j] = channel[start + j] * window[j] }
      return x
    }
    return transform(ahead, windowed(pcm.left), windowed(pcm.right))
  }

  /// The power of both channels together, from 0 Hz to half the sample rate.
  func power(_ s: Spectrum) -> [Float] {
    let square = vDSP.add(multiplication: (s.real, s.real), multiplication: (s.imag, s.imag))
    var result = [Float](repeating: square[0], count: bins)
    square.withUnsafeBufferPointer { x in
      result.withUnsafeMutableBufferPointer { y in
        var half: Float = 0.5
        vDSP_vasm(x.baseAddress! + 1, 1, x.baseAddress! + size - 1, -1, &half,
                  y.baseAddress! + 1, 1, vDSP_Length(bins - 1))
      }
    }
    return result
  }

  func inverse(_ s: Spectrum, gain: [Float]) -> Stereo {
    let gain = gain + gain[1..<bins - 1].reversed()
    let x = transform(back, vDSP.multiply(s.real, gain), vDSP.multiply(s.imag, gain))
    // Four windows overlap at every sample, and their squares add up to two.
    let scale = vDSP.multiply(1 / Float(2 * size), window)
    return Stereo(left: vDSP.multiply(x.real, scale), right: vDSP.multiply(x.imag, scale))
  }

  private func transform(_ setup: vDSP_DFT_Setup, _ real: [Float], _ imag: [Float]) -> Spectrum {
    var result = Spectrum(real: real, imag: imag)
    vDSP_DFT_Execute(setup, real, imag, &result.real, &result.imag)
    return result
  }
}
