import Accelerate
import Foundation
import ShedAudio

public struct Spectrum: Sendable {
  public let hop: Int64
  public let columns: [[Float]]

  public static func compute(_ pcm: PCM, tuning: Double) async throws -> Spectrum {
    guard (8000...384000).contains(pcm.rate), abs(tuning) <= 50 else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let hop = max(Int(pcm.rate / 25), pcm.left.count / 60000)
    var columns = [[Float]](
      repeating: [Float](repeating: 0, count: 88),
      count: 1 + (pcm.left.count - 1) / hop)
    // Hann-windowed quadrature pairs. Process one key at a time to
    // bound kernel storage even for high sample rates.
    for key in 21...108 {
      try Task.checkCancellation()
      let hz = 440 * exp2((Double(key - 69) + tuning / 100) / 12)
      if hz >= pcm.rate / 2 { continue }
      let radius = Int(pcm.rate / (hz * (exp2(1.0 / 12) - 1)))
      var real = [Float]()
      var imag = [Float]()
      for j in -radius...radius {
        let gain = (1 + cos(.pi * Double(j) / Double(radius))) / Double(radius)
        let angle = 2 * Double.pi * hz * Double(j) / pcm.rate
        real.append(Float(gain * cos(angle)))
        imag.append(Float(gain * sin(angle)))
      }
      for i in columns.indices {
        if i % 256 == 0 { try Task.checkCancellation() }
        let start = i * hop - radius
        let src = max(0, start)..<min(pcm.left.count, start + real.count)
        let kernel = (src.lowerBound - start)..<(src.upperBound - start)
        func magnitude(_ channel: [Float]) -> Float {
          let x = vDSP.dot(channel[src], real[kernel])
          let y = vDSP.dot(channel[src], imag[kernel])
          return hypot(x, y)
        }
        columns[i][key - 21] = max(magnitude(pcm.left), magnitude(pcm.right))
      }
    }
    return Spectrum(hop: Int64(hop), columns: columns)
  }
}

extension PCM {
  public func delayed(by frames: Int64) -> PCM {
    guard frames != 0 else { return self }
    let n = left.count
    let offset = min(n, max(-n, Int(frames)))
    func shift(_ channel: [Float]) -> [Float] {
      let pad = [Float](repeating: 0, count: abs(offset))
      return offset > 0 ? pad + channel.dropLast(offset) : channel.dropFirst(-offset) + pad
    }
    return PCM(rate: rate, left: shift(left), right: shift(right))
  }
}
