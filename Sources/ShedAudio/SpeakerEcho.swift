import Accelerate
import ShedCore
import ShedDSP

/// Tells the player from the song when the song comes from speakers. The app knows
/// what it plays, so it learns how the room carries that to the microphone and
/// takes it out. What is left is the player.
///
/// It reads sound that is already in memory and keeps only the last half second.
///
/// The filter is a partitioned frequency-domain Kalman filter: each partition
/// covers 20 ms of the path from one speaker, and learns fast while it is unsure
/// and slowly while something other than the song is heard. It needs no setup and
/// follows a moved microphone or a changed volume.
final class SpeakerEcho {
  private static let block = Int(ShedSliceSize)
  /// The spectrum of two blocks. The first bin is unused.
  private static let bins = block
  /// 0.4 seconds, for the delay of the devices and the echo of the room.
  private static let partitions = 20
  private static let rows = 2 * partitions
  /// How much of the path is still true 20 ms later.
  private static let keep: Float = 0.9995

  private let forward = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(2 * block), .FORWARD)!
  private let inverse = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(2 * block), .INVERSE)!
  /// What was played, one row for each channel and block, newest at `newest`.
  private var played = Bins(rows * bins)
  private var newest = 0
  /// The path from both speakers, and how far off each bin of it may be.
  private var path = Bins(rows * bins)
  private var doubt = [Float](repeating: 1, count: rows * bins)
  /// The power of what the song does not explain.
  private var other = [Float](repeating: 1e-4, count: bins)

  private var heard = [ShedSlice]()
  private var output = [Int64: ShedSlice]()
  private var last: Int64 = -1
  private var silentBlocks = partitions
  /// Levels to return once the sound around them is known.
  private(set) var waiting = [ShedLevel]()
  /// What the newest blocks are made of.
  private var shares = [Int64: Share]()
  private struct Share {
    /// Of the level, how much is not the song, and how much is. While the app is
    /// learning, taking the song out can add more than it takes.
    var rest: Float = 1
    var song: Float = 0
    var loud = true
  }
  /// The song's power in the input over about 0.2 seconds.
  private var recent: Float = 0
  /// The loudest block played, forgotten over a minute.
  private var loudest: Float = 0
  /// Blocks the path was learned from. It takes about 6 seconds.
  private var lessons = 0
  private static let enough = 300

  deinit {
    vDSP_DFT_DestroySetup(forward)
    vDSP_DFT_DestroySetup(inverse)
  }

  func hear(_ slice: ShedSlice) { heard.append(slice) }
  func play(_ slice: ShedSlice) { output[slice.index] = slice }

  struct Level {
    /// For the loop restart.
    var heard: ShedHeard
    /// For practice time.
    var input: InputLevel
  }

  /// Takes in new levels and returns those the sound around them is known for. The
  /// newest may wait for the next call.
  func levels(_ new: [ShedLevel]) -> [Level] {
    let known = output.keys.max() ?? -1
    var done = 0
    // The output is normally ahead. After half a second it is not coming.
    while done < heard.count, heard[done].index <= known || heard.count - done > 25 {
      take(heard[done])
      done += 1
    }
    heard.removeFirst(done)
    output = output.filter { $0.key >= last }

    waiting += new
    var result = [Level]()
    for level in waiting {
      if level.slice > last, waiting.count - result.count <= 50 { break }
      let share = shares[level.slice] ?? Share()
      let power = level.level * level.level * (1 - share.rest * share.rest)
      recent = 0.9 * recent + 0.1 * power
      let rest = level.level * min(1, share.rest)
      result.append(
        Level(
          heard: ShedHeard(
            level: level, rest: rest, song: max(0, recent).squareRoot(), loud: share.loud,
            learned: lessons >= Self.enough),
          input: InputLevel(rest: rest, song: level.level * share.song)))
    }
    waiting.removeFirst(result.count)
    shares = shares.filter { $0.key > last - 50 }
    return result
  }

  private func take(_ slice: ShedSlice) {
    // Blocks missing from the input still move the output along.
    let missing = slice.index - last - 1
    if last < 0 || missing < 0 || missing >= Self.partitions {
      played = Bins(Self.rows * Self.bins)
      silentBlocks = Self.partitions
    } else {
      for index in last + 1..<slice.index { advance(to: index) }
    }
    advance(to: slice.index)
    last = slice.index
    let playing = max(
      vDSP.rootMeanSquare(Self.channel(0, of: output[last])),
      vDSP.rootMeanSquare(Self.channel(1, of: output[last])))
    loudest = max(0.9995 * loudest, playing)
    var share = Share(loud: playing >= 0.5 * loudest)
    defer { shares[last] = share }
    // Nothing to take out, and nothing to learn from.
    guard silentBlocks < Self.partitions else { return }
    let microphone = Self.channel(0, of: slice)
    let song = predicted()
    let rest = vDSP.subtract(microphone, song)
    let level = vDSP.rootMeanSquare(microphone)
    if level > 0 {
      share.rest = vDSP.rootMeanSquare(rest) / level
      share.song = vDSP.rootMeanSquare(song) / level
    }
    learn(from: rest)
    lessons += 1
  }

  private func advance(to index: Int64) {
    newest = (newest + Self.partitions - 1) % Self.partitions
    var loudest: Float = 0
    for channel in 0..<2 {
      let samples = Self.channel(channel, of: output[index - 1])
        + Self.channel(channel, of: output[index])
      loudest = max(loudest, vDSP.maximumMagnitude(samples))
      transform(samples, into: &played, row: channel * Self.partitions + newest)
    }
    silentBlocks = loudest < 1e-5 ? silentBlocks + 1 : 0
  }
  private static func channel(_ channel: Int, of slice: ShedSlice?) -> [Float] {
    guard let slice else { return [Float](repeating: 0, count: block) }
    return withUnsafeBytes(of: slice.samples) {
      Array($0.bindMemory(to: Float.self)[(channel * block)..<((channel + 1) * block)])
    }
  }
  /// The row of `played` that goes with a row of the path.
  private func source(_ row: Int) -> Int {
    let partition = row % Self.partitions
    return row - partition + (newest + partition) % Self.partitions
  }

  /// The song as the microphone should hear it now.
  private func predicted() -> [Float] {
    var sum = Bins(Self.bins)
    for row in 0..<Self.rows {
      played.withSplit(row: source(row)) { x in
        path.withSplit(row: row) { w in
          sum.withSplit(row: 0) { y in
            vDSP_zvma(&x, 1, &w, 1, &y, 1, &y, 1, vDSP_Length(Self.bins))
          }
        }
      }
    }
    return Array(samples(sum)[Self.block...])
  }

  private func learn(from rest: [Float]) {
    let n = Self.bins
    var error = Bins(n)
    transform([Float](repeating: 0, count: Self.block) + rest, into: &error, row: 0)
    var expected = [Float](repeating: 1e-9, count: n)
    for k in 0..<n {
      other[k] = 0.9 * other[k] + 0.1 * (error.re[k] * error.re[k] + error.im[k] * error.im[k])
      expected[k] += other[k]
    }
    played.withUnsafe { x, xi in
      doubt.withUnsafeBufferPointer { doubt in
        expected.withUnsafeMutableBufferPointer { expected in
          for row in 0..<Self.rows {
            let (from, to) = (source(row) * n, row * n)
            for k in 0..<n {
              let power = x[from + k] * x[from + k] + xi[from + k] * xi[from + k]
              expected[k] += 0.5 * power * doubt[to + k]
            }
          }
        }
      }
    }
    let keep = Self.keep
    let fresh = 1 - keep * keep
    for row in 0..<Self.rows {
      let (from, to) = (source(row) * n, row * n)
      var step = Bins(n)
      played.withUnsafe { x, xi in
        doubt.withUnsafeMutableBufferPointer { doubt in
          step.withUnsafe { step, stepi in
            error.withUnsafe { e, ei in
              for k in 0..<n {
                let (a, b) = (x[from + k], xi[from + k])
                let gain = doubt[to + k] / expected[k]
                step[k] = gain * (a * e[k] + b * ei[k])
                stepi[k] = gain * (a * ei[k] - b * e[k])
                doubt[to + k] *= keep * keep * max(0, 1 - 0.5 * gain * (a * a + b * b))
              }
            }
          }
        }
      }
      // A partition is one block long. Anything later belongs to the next.
      var change = samples(step)
      for i in Self.block..<2 * Self.block { change[i] = 0 }
      transform(change, into: &step, row: 0)
      path.withUnsafe { w, wi in
        doubt.withUnsafeMutableBufferPointer { doubt in
          step.withUnsafe { step, stepi in
            for k in 0..<n {
              w[to + k] = keep * (w[to + k] + step[k])
              wi[to + k] = keep * (wi[to + k] + stepi[k])
              doubt[to + k] += fresh * (w[to + k] * w[to + k] + wi[to + k] * wi[to + k])
            }
          }
        }
      }
    }
  }

  private func transform(_ samples: [Float], into bins: inout Bins, row: Int) {
    var even = Bins(Self.bins)
    for i in 0..<Self.bins {
      even.re[i] = samples[2 * i] / 2
      even.im[i] = samples[2 * i + 1] / 2
    }
    bins.withSplit(row: row) {
      vDSP_DFT_Execute(forward, even.re, even.im, $0.realp, $0.imagp)
      $0.realp[0] = 0
      $0.imagp[0] = 0
    }
  }
  private func samples(_ bins: Bins) -> [Float] {
    var even = Bins(Self.bins)
    even.withSplit(row: 0) { vDSP_DFT_Execute(inverse, bins.re, bins.im, $0.realp, $0.imagp) }
    let scale = 1 / Float(2 * Self.block)
    var result = [Float](repeating: 0, count: 2 * Self.block)
    for i in 0..<Self.bins {
      result[2 * i] = even.re[i] * scale
      result[2 * i + 1] = even.im[i] * scale
    }
    return result
  }
}

/// Rows of complex numbers.
private struct Bins {
  var re: [Float]
  var im: [Float]
  init(_ count: Int) {
    re = [Float](repeating: 0, count: count)
    im = re
  }
  mutating func withUnsafe(
    _ body: (UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>) -> Void
  ) {
    re.withUnsafeMutableBufferPointer { re in
      im.withUnsafeMutableBufferPointer { im in body(re.baseAddress!, im.baseAddress!) }
    }
  }
  mutating func withSplit(row: Int, _ body: (inout DSPSplitComplex) -> Void) {
    let start = row * Int(ShedSliceSize)
    withUnsafe { re, im in
      var split = DSPSplitComplex(realp: re + start, imagp: im + start)
      body(&split)
    }
  }
}
