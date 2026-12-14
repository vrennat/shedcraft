import Foundation
import ShedCore

public enum NoteMIDI {
  // Raw preserves source seconds at 120 BPM. Snapped events live on
  // successive grid pulses, including a partial first/last interval.
  public static func encode(
    _ notes: [PitchNote], range: Range<Int64>, rate: Double,
    grid: BeatGrid?
  ) throws -> Data {
    guard !notes.isEmpty, !range.isEmpty, range.lowerBound >= 0, (8000...384000).contains(rate)
    else { throw CocoaError(.fileWriteInvalidFileName) }
    var events = [(tick: Int, bytes: [UInt8])]()
    var boundaries = [range.lowerBound]
    let meter = grid?.meter ?? .common
    let pulse = 3840 / meter.denominator
    events.append(
      (
        0,
        [
          0xff, 0x58, 4, UInt8(meter.numerator), UInt8(meter.denominator.trailingZeroBitCount), 24,
          8,
        ]
      ))
    var ticks = [0]
    if let grid {
      let beats = grid.beats.map(\.sourceFrame)
      boundaries += beats.filter { $0 > range.lowerBound && $0 < range.upperBound }
      boundaries.append(range.upperBound)
      for i in 1..<boundaries.count {
        let start = boundaries[i - 1]
        let length = boundaries[i] - start
        let index = min(grid.index(at: start) ?? 0, max(0, beats.count - 2))
        let period = beats.count >= 2 ? beats[index + 1] - beats[index] : length
        let width = max(1, Int((Double(pulse) * Double(length) / Double(period)).rounded()))
        let tempo = Int((Double(length) * 960e6 / rate / Double(width)).rounded())
        guard (1...0xffffff).contains(tempo) else { throw CocoaError(.featureUnsupported) }
        events.append(
          (
            ticks[i - 1],
            [0xff, 0x51, 3, UInt8(tempo >> 16), UInt8((tempo >> 8) & 255), UInt8(tempo & 255)]
          ))
        ticks.append(ticks[i - 1] + width)
      }
    } else {
      events.append((0, [0xff, 0x51, 3, 7, 161, 32]))
    }
    func nearest(_ frame: Int64) -> Int {
      var lo = 0
      var hi = boundaries.count - 1
      while hi - lo > 1 {
        let mid = (hi + lo) / 2
        if boundaries[mid] <= frame { lo = mid } else { hi = mid }
      }
      return frame - boundaries[lo] <= boundaries[hi] - frame ? lo : hi
    }
    var ends = [Int: Int]()
    for note in notes.sorted(by: { $0.start < $1.start }) {
      guard range.contains(note.start), note.start < note.end, note.end <= range.upperBound,
        (21...108).contains(note.key)
      else { throw CocoaError(.fileWriteUnknown) }
      let a: Int
      let b: Int
      if grid != nil {
        let i = min(nearest(note.start), ticks.count - 2)
        a = ticks[i]
        b = ticks[max(i + 1, nearest(note.end))]
      } else {
        a = Int((Double(note.start - range.lowerBound) * 1920 / rate).rounded())
        b = max(a + 1, Int((Double(note.end - range.lowerBound) * 1920 / rate).rounded()))
      }
      // Merge repeated strikes collapsed onto the same pulse.
      if let previous = ends[note.key], events[previous].tick > a {
        events[previous].tick = max(events[previous].tick, b)
        continue
      }
      events.append((a, [0x90, UInt8(note.key), 88]))
      ends[note.key] = events.count
      events.append((b, [0x80, UInt8(note.key), 0]))
    }
    let rawEnd = Int((Double(range.count) * 1920 / rate).rounded())
    let end = grid == nil ? rawEnd : ticks[ticks.count - 1]
    events.append((max(end, events.map(\.tick).max() ?? 0), [0xff, 0x2f, 0]))
    var track = Data()
    var last = 0
    for event in events.sorted(by: { $0.tick < $1.tick }) {
      var delta = event.tick - last
      guard delta <= 0x0fff_ffff else { throw CocoaError(.fileWriteOutOfSpace) }
      var bytes = [UInt8(delta & 127)]
      while delta >= 128 {
        delta >>= 7
        bytes.append(UInt8(delta & 127) | 128)
      }
      track.append(contentsOf: bytes.reversed())
      track.append(contentsOf: event.bytes)
      last = event.tick
    }
    guard track.count <= UInt32.max else { throw CocoaError(.fileWriteOutOfSpace) }
    var file = Data("MThd".utf8)
    file.append(contentsOf: [0, 0, 0, 6, 0, 0, 0, 1, 3, 192])
    file.append(contentsOf: "MTrk".utf8)
    for shift in [24, 16, 8, 0] { file.append(UInt8((track.count >> shift) & 255)) }
    file.append(track)
    return file
  }
}
