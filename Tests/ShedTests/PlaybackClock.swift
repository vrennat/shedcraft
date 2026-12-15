import ShedDSP
import Testing

@testable import ShedAudio

/// A 10 ms block of 48 kHz audio at source position `from`, heard at `time`.
private func block(
  _ time: Double, from: Double, advance: Double = 48_000, end: Int64 = 96_000,
  back: Int64 = -1, playing: Bool = true, serial: UInt64 = 0
) -> ShedStatus {
  var s = ShedStatus()
  s.time = time
  s.duration = 0.01
  s.from = from
  s.advance = advance
  s.end = end
  s.back = back
  s.playing = playing
  s.speed = advance / 48_000
  s.frame = Int64(from + 0.01 * advance)
  s.serial = serial
  return s
}

@Test func playheadInterpolatesBetweenBlocks() {
  var clock = PlaybackClock()
  #expect(clock.position(at: 1) == nil)
  clock.add(block(1, from: 1000))
  clock.add(block(1.01, from: 1480))
  // Reported before it is heard: the earlier block still places the playhead.
  #expect(clock.position(at: 1.005)?.frame == 1240)
  #expect(clock.position(at: 1.0125)?.frame == 1600)
}

@Test func playheadFollowsSpeed() {
  var clock = PlaybackClock()
  clock.add(block(1, from: 1000, advance: 24_000))
  let position = clock.position(at: 1.005)
  #expect(position?.frame == 1120)
  #expect(position?.speed == 0.5)
}

@Test func playheadWrapsWithTheLoop() {
  var clock = PlaybackClock()
  clock.add(block(1, from: 8_900, end: 9_000, back: 3_000))
  #expect(clock.position(at: 1.005)?.frame == 3_140)
}

@Test func playheadStopsAtTheEndOfTheSong() {
  var clock = PlaybackClock()
  clock.add(block(1, from: 8_900, end: 9_000))
  #expect(clock.position(at: 1.005)?.frame == 8_999)
}

@Test func playheadHoldsWhenStoppedOrNotReported() {
  var clock = PlaybackClock()
  clock.add(block(1, from: 500, advance: 0, playing: false))
  #expect(clock.position(at: 1.5)?.frame == 500)
  clock.add(block(2, from: 1000))
  // Two blocks ahead at most.
  #expect(clock.position(at: 9)?.frame == 1960)
}

@Test func playheadIgnoresBlocksFromBeforeASeek() {
  var clock = PlaybackClock()
  clock.add(block(1, from: 1000))
  clock.expect(1)
  #expect(clock.position(at: 1) == nil)
  clock.add(block(1.01, from: 1480))
  #expect(clock.position(at: 1.01) == nil)
  clock.add(block(1.02, from: 50_000, serial: 1))
  #expect(clock.position(at: 1.015)?.frame == 50_000)
  #expect(clock.position(at: 1.025)?.frame == 50_240)
}
