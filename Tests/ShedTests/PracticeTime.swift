import ShedCore
import ShedDSP
import Testing

/// Feeds seconds of one level, with the ripple any real sound has.
private func hear(_ time: inout PracticeTime, _ level: Float, _ seconds: Double, song: Float = 0) {
  for i in 0..<Int(seconds * 50) {
    time.hear(InputLevel(rest: level * (i % 2 == 0 ? 1 : 0.95), song: song))
  }
}

@Test func practiceTimeCountsShortRests() {
  var time = PracticeTime()
  #expect(time.share == 0 && time.idle == 0)
  hear(&time, 0.001, 10)
  #expect(time.playing == 0 && time.elapsed == 10 && time.idle == 10)
  hear(&time, 0.2, 20)
  hear(&time, 0.001, 2)
  #expect(time.playing == 20 && time.idle == 2)
  hear(&time, 0.2, 8)
  #expect(time.playing == 30)
  hear(&time, 0.001, 20)
  hear(&time, 0.2, 10)
  hear(&time, 0.001, 30)
  #expect(time.playing == 40 && time.elapsed == 100 && time.share == 0.4)
}

@Test func practiceTimeIgnoresAConstantHum() {
  var time = PracticeTime()
  hear(&time, 0.02, 120)
  #expect(time.playing == 0)
  hear(&time, 0.2, 30)
  #expect(time.playing == 30)
  hear(&time, 0.02, 10)
  #expect(time.playing == 30 && time.idle == 10)
}

@Test func practiceTimeLeavesOutWhatSpeakersPlay() {
  var time = PracticeTime()
  hear(&time, 0.001, 5)
  // What is left of a loud song after taking it out is not the player.
  hear(&time, 0.02, 20, song: 0.1)
  #expect(time.playing == 0)
  hear(&time, 0.08, 10, song: 0.1)
  #expect(time.playing == 10)
}

@Test func idleAlertSoundsOncePerPause() {
  var time = PracticeTime()
  hear(&time, 0.001, 1)
  hear(&time, 0.2, 5)
  hear(&time, 0.001, 59)
  func alerts() -> Bool { time.pauseReached(60) }
  #expect(!alerts())
  hear(&time, 0.001, 1)
  #expect(alerts())
  #expect(!alerts())
  // The alert through a speaker is not the player.
  hear(&time, 0.3, 1.5)
  #expect(!alerts())
  #expect(time.playing == 5)
  hear(&time, 0.001, 120)
  #expect(!alerts())
  hear(&time, 0.2, 1)
  #expect(time.playing == 6)
  hear(&time, 0.001, 60)
  #expect(alerts())
}

@Test func inputLevelsNeedNoPlayback() throws {
  let silence = [Float](repeating: 0, count: 48000)
  let g = try #require(shedCreate(48000, silence, silence, 48000))
  defer { shedDestroy(g) }
  let half = [Float](repeating: 0.5, count: 1024)
  let quiet = [Float](repeating: 0, count: 1024)
  // One full window, then one split across two blocks.
  half.withUnsafeBufferPointer { shedInput(g, $0.baseAddress!, $0.baseAddress!, 960, 48000, 1) }
  quiet.withUnsafeBufferPointer { shedInput(g, $0.baseAddress!, $0.baseAddress!, 480, 48000, 0) }
  half.withUnsafeBufferPointer { shedInput(g, $0.baseAddress!, $0.baseAddress!, 480, 48000, 0) }
  var levels = [ShedLevel](repeating: ShedLevel(level: -1, slice: -2, pass: 0), count: 8)
  #expect(shedInputLevels(g, &levels, 8) == 2)
  #expect(levels[0].level == 0.5 && abs(levels[1].level - 0.35355) < 0.0001 && levels[2].level == -1)
  // Only a block with a host time says when it was.
  #expect(levels[0].slice == 50 && levels[1].slice == -1)
  #expect(shedInputLevels(g, &levels, 8) == 0)
  // A stalled reader loses the overflow and nothing else.
  for _ in 0..<1100 { shedInput(g, silence, silence, 960, 48000, 0) }
  var all = [ShedLevel](repeating: ShedLevel(), count: 2048)
  #expect(shedInputLevels(g, &all, 2048) == 1024)
}
