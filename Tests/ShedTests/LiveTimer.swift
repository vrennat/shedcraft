import AppKit
import Testing

@testable import ShedApp

@MainActor private final class Ticks { var live = 0, plain = 0 }

/// The playhead, meters and spectrum must keep moving while the mouse is held.
@Test @MainActor func livePreviewsKeepMovingDuringADrag() {
  _ = NSApplication.shared
  let ticks = Ticks()
  let live = liveTimer(every: 0.005) { ticks.live += 1 }
  // Shows that the check below can tell the two apart.
  let plain = Timer.scheduledTimer(withTimeInterval: 0.005, repeats: true) { _ in
    MainActor.assumeIsolated { ticks.plain += 1 }
  }
  defer {
    live.invalidate()
    plain.invalidate()
  }
  let end = Date(timeIntervalSinceNow: 0.2)
  while Date() < end { _ = RunLoop.main.run(mode: .eventTracking, before: end) }
  #expect(ticks.live > 0)
  #expect(ticks.plain == 0)
}

@Test func appTimersAllGoThroughLiveTimer() throws {
  let app = URL(filePath: #filePath).appending(path: "../../../Sources/ShedApp").standardized
  let files = try FileManager.default.contentsOfDirectory(at: app, includingPropertiesForKeys: nil)
  #expect(files.contains { $0.lastPathComponent == "LiveTimer.swift" })
  for file in files where file.lastPathComponent != "LiveTimer.swift" {
    let source = try String(contentsOf: file, encoding: .utf8)
    let banned = source.firstMatch(of: /\bscheduledTimer\b|\bTimer\(|\bTimer\.publish\b/)
    #expect(banned == nil, "\(file.lastPathComponent) makes its own timer; use liveTimer")
  }
}
