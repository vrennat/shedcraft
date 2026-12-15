import ShedDSP

/// Places the playhead between audio blocks. The render thread describes each
/// block as it makes it, a little before it is heard.
struct PlaybackClock {
  private var blocks: [ShedStatus] = []  // oldest first
  private var serial: UInt64 = 0

  /// A seek, play or pause: earlier blocks no longer say where the playhead is.
  mutating func expect(_ serial: UInt64) {
    guard serial != self.serial else { return }
    self.serial = serial
    blocks.removeAll(keepingCapacity: true)
  }

  mutating func add(_ status: ShedStatus) {
    guard status.serial == serial else { return }
    if blocks.count == 64 { blocks.removeFirst() }
    blocks.append(status)
  }

  /// What is heard at `time`, on the clock of the block times. Nil until a block
  /// made since the last seek, play or pause has arrived. `time` must not go back.
  mutating func position(at time: Double) -> Position? {
    guard let latest = blocks.last else { return nil }
    while blocks.count > 1, blocks[1].time <= time { blocks.removeFirst() }
    let block = blocks[0]
    return Position(
      armed: latest.armed, signalPresent: latest.signalPresent, frame: frame(block, at: time),
      playing: block.playing, speed: block.speed, count: Int(block.count),
      backingPass: block.backingPass)
  }

  private func frame(_ block: ShedStatus, at time: Double) -> Int64 {
    // Without a host time there is nothing to interpolate from.
    guard block.time > 0 else { return block.frame }
    // Two blocks bound the guess when the audio thread stops reporting.
    let elapsed = min(max(0, time - block.time), 2 * block.duration)
    var position = (block.from + elapsed * block.advance).rounded()
    let end = Double(block.end)
    if position >= end {
      position = block.back < 0
        ? end - 1
        : Double(block.back) + (position - end).truncatingRemainder(dividingBy: end - Double(block.back))
    }
    return Int64(position)
  }
}
