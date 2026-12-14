import AppKit
import Testing
import WebKit

@testable import ShedApp

@Test func videoLinks() {
  let id = "M7lc1UVf-VE"
  for prefix in [
    "https://www.youtube.com/watch?v=", "https://youtu.be/", "https://m.youtube.com/shorts/",
    "https://youtube.com/embed/",
  ] {
    #expect(VideoLink(prefix + id)?.id == id)
  }
  for text in [
    "http://youtu.be/" + id, "https://youtube.com.example/watch?v=" + id,
    "https://youtu.be/123", "https://youtu.be/" + id + "%27", "https://a@youtu.be/" + id,
  ] {
    #expect(VideoLink(text) == nil)
  }
}

@Test func videoLoopAndMic() {
  var loop = VideoLoop(a: 5, b: 10, enabled: true)
  #expect(loop.shouldWrap(time: 10, state: 1))
  #expect(loop.shouldWrap(time: 10, state: 0))
  #expect(!loop.shouldWrap(time: 9.9, state: 1))
  #expect(!loop.shouldWrap(time: 11, state: 2))
  loop.enabled = false
  #expect(!loop.shouldWrap(time: 10, state: 1))
  var detector = SilenceDetector()
  for (i, db) in [-55, -20, -21, -50, -55, -18, -52].enumerated() {
    #expect(false == detector.update(db: Float(db), now: Double(i)))
  }
  #expect(false == detector.update(db: -60, now: 6.79))
  #expect(true == detector.update(db: -60, now: 6.81))
  #expect(false == detector.update(db: -60, now: 9))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_EMBED_TEST"] == "1"))
@MainActor func nativeVideo() async throws {
  _ = NSApplication.shared
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 640, height: 390), styleMask: .titled,
    backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  let video = VideoPractice()
  window.contentView = video.web
  window.makeKeyAndOrderFront(nil)
  defer {
    video.close()
    window.close()
  }
  video.link = "https://youtu.be/M7lc1UVf-VE"
  video.load()
  for _ in 0..<220 where !video.ready { try await Task.sleep(for: .milliseconds(100)) }
  try #require(video.ready, "Player reported \(video.message)")
  _ = try await video.web.evaluateJavaScript("player.mute();true")
  video.toggle()
  for _ in 0..<100 where !video.playing { try await Task.sleep(for: .milliseconds(100)) }
  try #require(video.playing)
  #expect(video.rates.contains(0.25) && video.rates.contains(2))
  video.changeSpeed(0.5)
  video.seek(8)
  for _ in 0..<60 where video.time < 7.5 || video.speed != 0.5 {
    try await Task.sleep(for: .milliseconds(100))
  }
  #expect(video.speed == 0.5 && video.time >= 7.5)
  video.loop = VideoLoop(a: 3, b: 8.5, enabled: true)
  for _ in 0..<70 where video.time > 6 || !video.playing {
    try await Task.sleep(for: .milliseconds(100))
  }
  try #require(video.playing && video.time >= 2.5 && video.time < 6)
  video.toggle()
  try await Task.sleep(for: .seconds(1))
  #expect(!video.playing)
}

@Test func micPassage() {
  var detector = SilenceDetector()
  let loop = VideoLoop(a: 5, b: 9, enabled: true)
  var fired = false
  for (index, time) in [5, 6, 7, 8, 1, 5].enumerated() {
    let db: Float = index == 0 || index == 2 ? -18 : -60
    fired = detector.sample(db, now: Double(index), time: Double(time), loop: loop)
  }
  #expect(!fired)
}
