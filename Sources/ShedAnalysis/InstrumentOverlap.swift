import Accelerate
import Foundation
import ShedAudio
import ShedCore

/// Compare complete, overlap-added estimates so the assignment can't
/// switch instruments at every inference boundary.
enum InstrumentOverlap {
  private static func validate(_ input: PCM, against reference: PCM) throws {
    guard (8000...384000).contains(input.rate), input.rate == reference.rate,
      input.left.count == reference.left.count
    else { throw CocoaError(.fileReadCorruptFile) }
  }

  private static func dot(_ a: PCM, _ b: PCM, _ span: Range<Int>? = nil) -> Double {
    let i = span ?? a.left.indices
    return Double(vDSP.dot(a.left[i], b.left[i])) + Double(vDSP.dot(a.right[i], b.right[i]))
  }

  private static func silence(_ part: PCM) -> PCM {
    let zero = [Float](repeating: 0, count: part.left.count)
    return PCM(rate: part.rate, left: zero, right: zero)
  }

  static func resolveWinds(
    _ parts: inout [StemKind: PCM], woodwinds: PCM, mix: PCM
  ) throws {
    guard let horns = parts[.horns], let strings = parts[.strings] else { return }
    for part in [horns, strings, woodwinds] { try validate(part, against: mix) }
    try Task.checkCancellation()
    let wind = dot(horns, horns)
    let bowed = dot(strings, strings)
    let reference = dot(mix, mix)
    guard wind > 0.003 * reference, bowed > 0.01 * wind else { return }

    // Sometimes the same bowed phrase trades places between the masks.
    // Require local waveform agreement throughout the audible wind part.
    let reeds = dot(woodwinds, woodwinds)
    if bowed > 2 * wind,
      followsStrings(horns, strings: strings, power: wind, minimum: 0.5),
      reeds < 0.01 * wind
        || followsStrings(woodwinds, strings: strings, power: reeds, minimum: 0.25)
    {
      let missing = (dot(horns, mix) - dot(horns, strings)) / wind
      let gain = Float(min(1, max(0, missing)))
      parts[.strings] = PCM(
        rate: mix.rate, left: vDSP.add(multiplication: (horns.left, gain), strings.left),
        right: vDSP.add(multiplication: (horns.right, gain), strings.right))
      parts[.horns] = silence(horns)
      return
    }

    // The wind family can contain both sax and cello. Its difference
    // from the woodwind mask can also be genuine brass. Require two
    // distinct signals, support from Strings and a dark residual.
    guard reeds > 0.1 * wind, reeds < wind else { return }
    let rest = PCM(
      rate: mix.rate, left: vDSP.subtract(horns.left, woodwinds.left),
      right: vDSP.subtract(horns.right, woodwinds.right))
    let power = dot(rest, rest)
    guard power > max(0.1 * wind, 0.003 * reference), power < wind,
      abs(dot(rest, woodwinds)) < 0.45 * sqrt(power * reeds),
      hasStringSupport(rest, strings: strings, power: power),
      dot(rest, mix) - dot(rest, strings) - dot(rest, woodwinds) > 0.5 * power,
      try hasWeakUpperMidrange(rest)
    else { return }
    parts[.horns] = woodwinds
    parts[.strings] = PCM(
      rate: mix.rate, left: vDSP.add(strings.left, rest.left),
      right: vDSP.add(strings.right, rest.right))
  }

  // One independent phrase is enough to keep the fader, even on a long track.
  private static func followsStrings(
    _ part: PCM, strings: PCM, power: Double, minimum: Double
  ) -> Bool {
    let width = Int(part.rate / 2)
    let count = part.left.count
    for i in stride(from: 0, to: count, by: width) {
      let span = i..<min(i + width, count)
      let energy = dot(part, part, span)
      if energy <= 0.05 * power * Double(span.count) / Double(count) { continue }
      if dot(part, strings, span) <= minimum * sqrt(energy * dot(strings, strings, span)) {
        return false
      }
    }
    return true
  }

  // Strings can be very quiet where the wind mask took most of the
  // bow. Look for matching notes, not a small projection over the song.
  private static func hasStringSupport(_ rest: PCM, strings: PCM, power: Double) -> Bool {
    let width = Int(rest.rate / 10)
    var shared = 0.0
    for i in stride(from: 0, to: rest.left.count, by: width) {
      let span = i..<min(i + width, rest.left.count)
      let energy = dot(rest, rest, span)
      if dot(rest, strings, span)
        > max(0.01 * energy, 0.5 * sqrt(energy * dot(strings, strings, span)))
      {
        shared += energy
      }
    }
    return shared > 0.1 * power
  }

  // Brass often has strong 1–2 kHz partials. A majority vote over
  // active frames limits the effect of a single bright attack.
  private static func hasWeakUpperMidrange(_ part: PCM) throws -> Bool {
    let size = 4096
    let hop = Int(part.rate / 20)
    guard part.left.count >= size,
      let fft = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(size), .FORWARD)
    else { return false }
    defer { vDSP_DFT_DestroySetup(fft) }
    let window = vDSP.window(
      ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
    let first = Int((Double(size) * 1000 / part.rate).rounded())
    let band = first..<(2 * first)
    let all = 1...size / 2
    let zero = [Float](repeating: 0, count: size)
    var input = zero
    var real = zero
    var imag = zero
    var frames = [(total: Float, mid: Float)]()
    var peak: Float = 0
    for i in stride(from: 0, through: part.left.count - size, by: hop) {
      try Task.checkCancellation()
      var total: Float = 0
      var mid: Float = 0
      for channel in [part.left, part.right] {
        vDSP.multiply(channel[i..<(i + size)], window, result: &input)
        vDSP_DFT_Execute(fft, input, zero, &real, &imag)
        total += vDSP.sumOfSquares(real[all]) + vDSP.sumOfSquares(imag[all])
        mid += vDSP.sumOfSquares(real[band]) + vDSP.sumOfSquares(imag[band])
      }
      frames.append((total, mid))
      peak = max(peak, total)
    }
    let active = frames.filter { $0.total > peak * 0.01 }
    return active.count >= 15 && active.filter { $0.mid < 0.1 * $0.total }.count * 2 > active.count
  }

  /// A short guitar body resonance near 100 Hz can get its own Bass
  /// fader. Require shared attacks but different decays, and veto a
  /// pitched sustain or a distinct bass from the companion.
  @discardableResult
  static func recoverGuitar(_ parts: inout [StemKind: PCM], companion: PCM? = nil) throws -> Bool {
    guard let bass = parts[.bass], let guitar = parts[.guitar] else { return false }
    try validate(guitar, against: bass)
    if let companion { try validate(companion, against: bass) }
    try Task.checkCancellation()
    let low = dot(bass, bass)
    let high = dot(guitar, guitar)
    guard bass.left.count >= Int(bass.rate), low > 0.01 * high, high > 0.01 * low,
      abs(dot(bass, guitar)) < 0.2 * sqrt(low * high),
      hasBodyResonance(bass, power: low)
    else { return false }
    if let companion {
      let power = dot(companion, companion)
      if power > 0.01 * low, dot(companion, bass) < 0.7 * sqrt(low * power) { return false }
    }
    let a = envelope(bass)
    let b = envelope(guitar)
    guard cosine(a, b) < 0.8, cosine(changes(a), changes(b)) > 0.5,
      hasTail(a, beyond: b),
      sustain(bass, delay: 0.060) < 0.65,
      sustain(bass, delay: 0.0625) < 0.65
    else { return false }
    parts[.guitar] = PCM(
      rate: bass.rate, left: vDSP.add(guitar.left, bass.left),
      right: vDSP.add(guitar.right, bass.right))
    parts[.bass] = silence(bass)
    return true
  }

  // A short staccato bass note underneath a sustained guitar chord
  // also shares its attack. Require the low resonance to ring on.
  private static func hasTail(_ bass: [Float], beyond guitar: [Float]) -> Bool {
    let quiet = 0.1 * vDSP.maximum(guitar)
    var tail: Float = 0
    for i in bass.indices where guitar[i] < quiet { tail += bass[i] * bass[i] }
    return tail > 0.05 * vDSP.sumOfSquares(bass)
  }

  private static func envelope(_ pcm: PCM) -> [Float] {
    let width = Int((pcm.rate * 1024 / 44100).rounded())
    return stride(from: 0, through: pcm.left.count - width, by: width).map { i in
      Float(sqrt(dot(pcm, pcm, i..<(i + width))))
    }
  }

  private static func changes(_ levels: [Float]) -> [Float] {
    vDSP.subtract(levels.dropFirst(), levels.dropLast())
  }

  private static func cosine(_ a: [Float], _ b: [Float]) -> Float {
    let norm = sqrt(vDSP.sumOfSquares(a)) * sqrt(vDSP.sumOfSquares(b))
    return norm > 0 ? vDSP.dot(a, b) / norm : 0
  }

  // At 100 Hz a five-millisecond shift reverses polarity. Check
  // each active interval so even a brief independent bass entry wins.
  private static func hasBodyResonance(_ pcm: PCM, power: Double) -> Bool {
    let lag = Int((pcm.rate * 0.005).rounded())
    let width = Int(pcm.rate / 4)
    let count = pcm.left.count
    for i in stride(from: 0, to: count - lag, by: width) {
      let end = min(i + width, count)
      let a = i..<(end - lag)
      let b = (i + lag)..<end
      let energy = dot(pcm, pcm, a)
      if energy <= 0.05 * power * Double(a.count) / Double(count) { continue }
      if overlap(pcm, a, b) >= -0.85 * sqrt(energy * dot(pcm, pcm, b)) { return false }
    }
    return true
  }

  private static func overlap(_ pcm: PCM, _ a: Range<Int>, _ b: Range<Int>) -> Double {
    Double(vDSP.dot(pcm.left[a], pcm.left[b])) + Double(vDSP.dot(pcm.right[a], pcm.right[b]))
  }

  // For the sustain check, take magnitudes within short windows so
  // successive notes with different phases can't cancel one another.
  private static func sustain(_ pcm: PCM, delay: Double) -> Double {
    let lag = Int((pcm.rate * delay).rounded())
    let width = Int(pcm.rate * 0.186)
    var cross = 0.0
    var earlier = 0.0
    var later = 0.0
    for i in stride(from: 0, to: pcm.left.count - lag, by: width) {
      let end = min(i + width, pcm.left.count)
      let a = i..<(end - lag)
      let b = (i + lag)..<end
      cross += abs(overlap(pcm, a, b))
      earlier += dot(pcm, pcm, a)
      later += dot(pcm, pcm, b)
    }
    return earlier * later > 0 ? cross / sqrt(earlier * later) : 0
  }
}
