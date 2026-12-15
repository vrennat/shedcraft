import AppKit
import Foundation
@testable import ShedAudio
import ShedCore
import Testing

@testable import ShedApp

/// What one step of a drag and one screen refresh cost on the main thread.
/// SHED_PROFILE=1 swift test -c release -Xswiftc -enable-testing --filter mainThreadCosts
@Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_PROFILE"] != nil)) @MainActor
func mainThreadCosts() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "long.wav")
  try fixture(184).write(file)
  let opened = try await Track.open(file)
  var stemmed = opened.project
  var assets = [UUID: StemAsset]()
  for kind in SeparationModel.six.slots {
    let asset = try StemAsset(
      opened.pcm, kind: kind, generator: "profile", source: stemmed.primarySource)
    assets[asset.track.id] = asset
    stemmed.stems.append(asset.track)
  }
  stemmed.originalMix = false
  let track = Track(
    pcm: opened.pcm, project: stemmed, diskState: stemmed, peaks: opened.peaks, assets: assets,
    reusedPeaks: false)
  let player = try Player(track)
  let session = Session(
    track, url: file, player: player, recovery: RecoverySnapshot(in: dir.appending(path: "R")))
  defer { session.close() }

  // 125 BPM, two chords a bar, as in a charted pop song.
  var project = session.p
  let beats = (0..<380).map { Int64($0) * 23040 + 1000 }
  project.beatGrid = try BeatGrid.detected(
    beats, downbeats: stride(from: 0, to: 380, by: 4).map { beats[$0] },
    generator: "profile", source: project.primarySource)
  project.chords = stride(from: 0, to: 376, by: 2).map {
    ChordEvent(
      startFrame: beats[$0], endFrame: beats[$0 + 2], rootPitchClass: $0 % 12, quality: "m7")
  }
  let starts = [Int64(0)] + stride(from: 32, to: 380, by: 32).map { beats[$0] }
  project.sections = zip(starts, starts.dropFirst() + [project.primarySource.frameCount]).map {
    SongSection(startFrame: $0.0, endFrame: $0.1, label: "Verse")
  }
  project.setKey(tonic: 7, minor: true)
  try project.validate()
  session.p = project

  // One screen refresh of the whole window, never ordered on screen.
  _ = NSApplication.shared
  let workspace = practiceWorkspace(session)
  let frame = NSRect(x: 0, y: 0, width: 1240, height: 1330)
  let window = PracticeWindow(
    contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
  window.contentViewController = workspace
  window.setFrame(frame, display: false)
  let root = try #require(window.contentView)
  func refresh() {
    RunLoop.current.run(until: Date())
    root.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    CATransaction.flush()
  }
  session.playing = true
  var tick: Int64 = 0
  for (name, chart) in [("chart", true), ("no chart", false)] {
    session.chartVisible = chart
    for _ in 0..<30 {
      refresh()
      try await Task.sleep(for: .milliseconds(20))
    }
    func views(_ view: NSView) -> Int { view.subviews.reduce(1) { $0 + views($1) } }
    print("VIEW \(name), AppKit views: \(views(root))")
    let clock = ContinuousClock()
    // Five rounds of 60 steps, reporting the spread of the round means.
    func measure(_ what: String, _ change: () -> Void) {
      let rounds = (0..<5).map { _ in
        var total = Duration.zero
        for _ in 0..<60 {
          total += clock.measure {
            change()
            refresh()
          }
        }
        let ms = Double(total.components.attoseconds) / 1e15 + Double(total.components.seconds) * 1000
        return ms / 60
      }
      let mean = rounds.reduce(0, +) / 5
      let sd = (rounds.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / 4).squareRoot()
      print(
        String(
          format: "VIEW %@, %@: mean %.2f sd %.2f min %.2f max %.2f ms", name, what, mean, sd,
          rounds.min()!, rounds.max()!))
    }
    measure("nothing") {}
    measure("unchanged speed, count and playing") {
      session.playing = true
      session.speed = 1
      session.count = 0
    }
    measure("playhead") {
      tick += 800
      session.frame = tick
    }
    measure("playhead and the rest of a tick") {
      tick += 800
      session.mic.armed = false
      session.mic.signalPresent = false
      session.frame = tick
      session.playing = true
      session.speed = 1
      session.count = 0
    }
    measure("meters") {
      tick += 1
      session.meters.update(
        Levels(stems: [Float(tick % 7) / 10, 0.2, 0.3, 0.4, 0.5, 0.6], output: [0.5, 0.4], scope: []),
        rate: 48000, elapsed: 1 / 30)
    }
    func findStrip(_ view: NSView) -> SectionInputView? {
      if let strip = view as? SectionInputView { return strip }
      for child in view.subviews {
        if let found = findStrip(child) { return found }
      }
      return nil
    }
    let strip = try #require(findStrip(root))
    let x = session.timeline.song.x(starts[1], strip.bounds.width)
    func mouse(_ type: NSEvent.EventType, _ offset: CGFloat) throws -> NSEvent {
      let location = strip.convert(NSPoint(x: x + offset, y: strip.bounds.midY), to: nil)
      return try #require(NSEvent.mouseEvent(
        with: type, location: location, modifierFlags: .option, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    }
    let drags = try (0..<60).map { try mouse(.leftMouseDragged, CGFloat($0 + 2)) }
    strip.mouseDown(with: try mouse(.leftMouseDown, 0))
    var index = 0
    measure("section drag step") {
      strip.mouseDragged(with: drags[index % drags.count])
      index += 1
    }
    strip.cancelOperation(nil)
    #expect(session.p.sections == project.sections)
    session.holding = { true }
    measure("fader drag step") {
      tick += 1
      session.change(.drums) { $0.gainDB = -Double(tick % 60) / 10 }
    }
    measure("EQ drag step") {
      tick += 1
      session.edit { $0.bands[2].gain = Float(tick % 24) / 2 }
    }
    session.holding = { false }
  }
  window.contentViewController = nil

  func time(_ name: String, _ count: Int = 200, _ body: (Int) throws -> Void) rethrows {
    let clock = ContinuousClock()
    let start = clock.now
    for i in 0..<count { try body(i) }
    let each = (clock.now - start) / count
    let ms = Double(each.components.attoseconds) / 1e15 + Double(each.components.seconds) * 1000
    print(String(format: "COST %@: %.3f ms", name, ms))
  }

  session.holding = { true }
  time("edit: speed step while dragging") { i in session.edit { $0.speedRatio = 0.5 + Double(i) / 500 } }
  time("edit: EQ band step while dragging") { i in
    session.edit {
      $0.bands[2].gain = Float(i % 24) / 2
    }
  }
  time("edit: pitch step (rebuilds chart)", 50) { i in session.edit { $0.semitones = i % 2 } }
  try time("validate") { _ in try session.p.validate() }
  time("engine send") { _ in session.send() }
  time("resolved grid") { _ in _ = session.p.resolvedGrid }
  time("monitor") { _ in _ = session.monitor }
  var copy = session.p
  copy.markers = []
  time("project compare") { _ in _ = copy == session.p }
  time("meters read and spectrum") { _ in
    if let levels = player.meterLevels() as Levels? {
      session.meters.update(levels, rate: session.rate, elapsed: 1 / 30)
    }
  }
  time("chart follow") { i in session.chart.follow(Int64(i) * 40000) }
  try time("recovery write (now once per drag)", 20) { i in
    var snapshot = RecoverySnapshot(in: dir.appending(path: "W\(i)"))
    try snapshot.update(session.p, assets: [:])
  }
}
