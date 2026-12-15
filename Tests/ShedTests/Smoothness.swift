import AppKit
import Foundation
import QuartzCore
@testable import ShedAudio
import ShedCore
import Testing

@testable import ShedApp

/// Plays a charted song in an on-screen window and watches the main thread. It makes a very
/// quiet hiss (-54 dBFS a stem) so the meters and spectrum move as they would on a recording.
/// SHED_SMOOTH=1 swift test -c release -Xswiftc -enable-testing --filter playbackSmoothness
/// SHED_SMOOTH_TRIALS and SHED_SMOOTH_SECONDS change the sample (5 trials of 8 s).
/// The window covers the screen for minutes, so ask whoever is using the machine first.
/// `mainThreadCosts` in Profile.swift measures without showing anything.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_SMOOTH"] != nil)) @MainActor
func playbackSmoothness() async throws {
  let environment = ProcessInfo.processInfo.environment
  let trials = environment["SHED_SMOOTH_TRIALS"].flatMap(Int.init) ?? 5
  let seconds = environment["SHED_SMOOTH_SECONDS"].flatMap(Double.init) ?? 8
  // Caps the app's own redraw rate, to stand in for a 120 Hz panel. Zero leaves it alone.
  let cap = environment["SHED_SMOOTH_HZ"].flatMap(Float.init) ?? 0
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }

  let rate = 48000
  var seed: UInt32 = 1
  let noise = (0..<rate * 64).map { _ -> Float in
    seed = seed &* 1_664_525 &+ 1_013_904_223
    return (Float(seed >> 8) / Float(1 << 23) - 1) * 0.002
  }
  let pcm = PCM(rate: Double(rate), left: noise, right: noise)
  let file = dir.appending(path: "hiss.wav")
  try pcm.write(file)
  let opened = try await Track.open(file)
  var p = opened.project
  // 125 BPM, two chords a bar, as in a charted pop song.
  let beats = (0..<130).map { Int64($0) * 23040 + 1000 }
  p.beatGrid = try BeatGrid.detected(
    beats, downbeats: stride(from: 0, to: 130, by: 4).map { beats[$0] },
    generator: "profile", source: p.primarySource)
  p.chords = stride(from: 0, to: 126, by: 2).map {
    ChordEvent(
      startFrame: beats[$0], endFrame: beats[$0 + 2], rootPitchClass: $0 % 12, quality: "m7")
  }
  p.sections = [
    SongSection(startFrame: 0, endFrame: beats[64], label: "Verse"),
    SongSection(startFrame: beats[64], endFrame: p.primarySource.frameCount, label: "Chorus"),
  ]
  p.setKey(tonic: 7, minor: true)
  var assets = [UUID: StemAsset]()
  for kind in SeparationModel.four.slots {
    let asset = try StemAsset(pcm, kind: kind, generator: "profile", source: p.primarySource)
    assets[asset.track.id] = asset
    p.stems.append(asset.track)
  }
  p.originalMix = false
  // A four bar loop, so every trial crosses the wrap.
  p.a = beats[8]
  p.anchor = beats[8]
  p.b = beats[24]
  p.loop = true
  try p.validate()
  let track = Track(
    pcm: pcm, project: p, diskState: p, peaks: opened.peaks, assets: assets, reusedPeaks: false)

  let app = NSApplication.shared
  app.setActivationPolicy(.regular)
  let session = Session(
    live: track, url: file, player: try Player(track),
    recovery: RecoverySnapshot(in: dir.appending(path: "Recovery")))
  defer { session.close() }
  let workspace = practiceWorkspace(session)
  let size = NSRect(x: 0, y: 0, width: 1240, height: 1330)
  let window = PracticeWindow(
    contentRect: size, styleMask: [.borderless], backing: .buffered,
    defer: false)
  window.isReleasedWhenClosed = false
  window.contentViewController = workspace
  window.setFrame(size, display: false)
  window.session = session
  window.center()
  // Stays on top, on every space, without taking the keyboard from whoever is using the
  // machine. Window managers leave a borderless window at this level where it is.
  window.level = .statusBar
  window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
  window.ignoresMouseEvents = true
  window.orderFrontRegardless()
  // Without the app's event pump the window never learns that it is visible.
  app.finishLaunching()
  defer {
    window.contentViewController = nil
    window.close()
  }
  func spin(_ duration: Double) {
    let end = Date(timeIntervalSinceNow: duration)
    while Date() < end {
      autoreleasepool {
        if let event = app.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) {
          if event.type != .keyDown { app.sendEvent(event) }
        }
      }
    }
  }

  let meter = FrameMeter()
  let link = try #require(window.contentView).displayLink(
    target: meter, selector: #selector(FrameMeter.frame(_:)))
  link.preferredFrameRateRange = CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
  link.add(to: .main, forMode: .common)
  defer { link.invalidate() }

  var woke: Double?
  var busy = [Double]()
  var positions = 0
  var hidden = 0
  var last = session.frame
  let observer = CFRunLoopObserverCreateWithHandler(
    nil, CFRunLoopActivity([.afterWaiting, .beforeWaiting]).rawValue, true, Int.max
  ) { _, activity in
    MainActor.assumeIsolated {
      if activity == .afterWaiting {
        woke = CACurrentMediaTime()
      } else if let start = woke {
        busy.append((CACurrentMediaTime() - start) * 1000)
        woke = nil
        if !window.occlusionState.contains(.visible) { hidden += 1 }
        if session.frame != last {
          positions += 1
          last = session.frame
        }
      }
    }
  }
  CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
  defer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }

  func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }
  // The app's own display link, where the build has one.
  if cap > 0 {
    func find(_ view: NSView) -> NSView? {
      view.className.contains("RefreshView") ? view : view.subviews.lazy.compactMap(find).first
    }
    spin(0.5)
    window.contentView.flatMap(find)?.setValue(cap, forKey: "ceiling")
  }
  session.perform(.play)
  spin(3)
  print(
    "SMOOTH screen \(window.screen?.maximumFramesPerSecond ?? 0) Hz, "
      + "visible \(window.occlusionState.contains(.visible)), playing \(session.playing), "
      + "\(trials) trials of \(seconds) s")

  let only = environment["SHED_SMOOTH_ONLY"]
  func run(_ name: String, drag: Bool) {
    if let only, only != name { return }
    var rows = [[Double]]()
    var step = 0
    session.holding = { drag }
    // A stem fader dragged back and forth at the display rate.
    let dragging = drag
      ? liveTimer(every: 1 / 120) {
        step += 1
        session.change(.drums) { $0.gainDB = -Double(step % 60) / 10 }
      } : nil
    spin(1)
    print("SMOOTH \(name) | start, playing \(session.playing)")
    fflush(stdout)
    hidden = 0
    var passes = 0
    for _ in 0..<trials {
      busy = []
      meter.gaps = []
      meter.last = nil
      positions = 0
      let start = cpu()
      let clock = CACurrentMediaTime()
      spin(seconds)
      let elapsed = CACurrentMediaTime() - clock
      let used = (cpu() - start) / elapsed * 100
      passes += busy.count
      let sorted = busy.sorted()
      let gaps = meter.gaps
      // Time beyond the frame a late callback should have taken, per second.
      let hitch = gaps.reduce(0) { $0 + ($1 > 12.5 ? $1 - 1000.0 / 120 : 0) } / elapsed
      rows.append([
        used,
        Double(sorted.count { $0 > 1000.0 / 120 }) / elapsed,
        sorted.isEmpty ? 0 : sorted[sorted.count * 99 / 100],
        sorted.last ?? 0,
        hitch,
        Double(gaps.count) / elapsed,
        Double(positions) / elapsed,
      ])
    }
    dragging?.invalidate()
    let seen = 100 * (1 - Double(hidden) / Double(max(1, passes)))
    print(String(format: "SMOOTH %@ | window visible %.0f%% of passes", name, seen))
    let names = [
      "main thread CPU %", "run loop passes over 8.3 ms /s", "p99 pass ms", "max pass ms",
      "hitch ms/s", "frame callbacks /s", "playhead positions /s",
    ]
    for (i, title) in names.enumerated() {
      let values = rows.map { $0[i] }
      let mean = values.reduce(0, +) / Double(values.count)
      let spread = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
      let sd = (spread / Double(max(1, values.count - 1))).squareRoot()
      print(
        String(
          format: "SMOOTH %@ | %@: mean %.2f sd %.2f min %.2f max %.2f", name, title, mean, sd,
          values.min()!, values.max()!))
    }
  }

  session.chartVisible = true
  run("chart", drag: false)
  run("chart, dragging a fader", drag: true)
  session.chartVisible = false
  run("no chart", drag: false)
  run("no chart, dragging a fader", drag: true)
  session.rollVisible = true
  run("piano roll", drag: false)
}

@MainActor private final class FrameMeter: NSObject {
  var last: Double?
  var gaps = [Double]()
  @objc func frame(_ link: CADisplayLink) {
    let now = CACurrentMediaTime()
    if let last { gaps.append((now - last) * 1000) }
    last = now
  }
}
