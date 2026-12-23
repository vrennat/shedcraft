import AppKit
import CoreImage
import MetalKit
import ShedCore
import SwiftUI
import Testing

@testable import ShedAnalysis
@testable import ShedApp
@testable import ShedAudio

struct SilentTransport: Transport {
  var renderFailed: Bool { false }
  func poll(at time: Double) -> Position? { nil }
  func send(_ p: Project, audio: StemAudio, tone: Bool, frame: Int64, playing: Int32) -> Bool {
    true
  }
}

@MainActor private func rehearsal(_ url: URL, model: SeparationModel = .four, adaptive: Bool = false) throws -> Session {
  let bar: Int64 = 32000
  let count = 100 * bar
  let source = try AudioSourceRef(
    url: url, hash: String(repeating: "a", count: 64), rate: 16000,
    frames: count, tuning: 7)
  var p = Project(source)
  let form = [(0, 8, "Intro"), (8, 32, "Verse"), (32, 56, "Chorus"), (56, 100, "Bridge")]
  let patterns = [
    ["Ab", "Bbm7"], ["Ab", "Bbm7"], ["Fm7", "Eb", "Db"], ["Db"],
    ["Bbm7", "Ab/C"], ["Dbmaj7", "Eb"], ["Fm7", "Bbm7"], ["Eb", "Ebsus4", "Eb"],
    ["Ab"], ["Ab"], ["Fm7", "Eb"], ["Fm7", "Eb"],
    ["Dbmaj7", "Ab/C"], ["Bbm7", "Eb"], ["Ab", "Db", "Eb"], ["Ab"],
  ]
  p.setKey(tonic: 8, minor: false)
  p.setKey(tonic: 5, minor: true, in: (12 * bar)..<(20 * bar))
  for (a, b, name) in form {
    p.sections.append(
      SongSection(startFrame: Int64(a) * bar, endFrame: Int64(b) * bar, label: name))
    for i in a..<b {
      let pattern = patterns[(i - a + a / 8 * 4) % patterns.count]
      let offsets: [Int64] =
        pattern.count == 3 ? [0, 1, 2, 4] : (pattern.count == 2 ? [0, 2, 4] : [0, 4])
      for (j, label) in pattern.enumerated() {
        let symbol = try #require(ChordSymbol(label))
        let start = Int64(i) * bar + offsets[j] * bar / 4
        let end = Int64(i) * bar + offsets[j + 1] * bar / 4
        p.chords.append(
          ChordEvent(
            startFrame: start, endFrame: end, rootPitchClass: symbol.root,
            quality: symbol.quality, bassPitchClass: symbol.bass))
      }
    }
  }

  var seed: UInt64 = 21
  func noise() -> Float {
    seed = 6_364_136_223_846_793_005 &* seed &+ 1
    return Float(seed >> 40) / 16_777_216
  }
  var peaks = [Float]()
  for i in 0..<(Int(count) / 128) {
    let pulse = Double(i % 250) / 62.5
    let accent = pulse < 1 ? 0.52 : 0.34
    let beat = accent * exp(-6 * pulse.truncatingRemainder(dividingBy: 1))
    let phrase = 0.09 * sin(Double(i) / 76) + 0.06 * sin(Double(i) / 18)
    let envelope = 0.24 + phrase + beat
    let dynamics = i < 2000 ? 0.6 : (i < 8000 ? 0.94 : (i < 14000 ? 1.12 : 0.8))
    peaks.append(Float(dynamics * envelope) * (0.55 + noise() * 0.92))
  }
  let samples = [Float](repeating: 0, count: Int(count))
  let pcm = PCM(rate: source.sampleRate, left: samples, right: samples)
  var assets = [UUID: StemAsset]()
  p.separationModel = model
  if adaptive { p.automaticParts = StemKind.allCases }
  for kind in p.automaticParts ?? model.slots {
    let generator = adaptive ? (kind == .other ? StemTrack.residualID : StemTrack.megaID) : model.rawValue
    let asset = try StemAsset(pcm, kind: kind, generator: generator, source: source)
    assets[asset.track.id] = asset
    var track = asset.track
    track.gainDB = [-3, 1.5, -12, -4.5, -2, 0, 2, -4, -6, 0][kind.slot]
    p.stems.append(track)
  }
  p.changeBand(1) { $0.gain = -4 }
  p.changeBand(2) { $0.gain = 7 }
  p.changeBand(3) { $0.gain = 2 }
  p.a = 16 * bar
  p.anchor = p.a
  p.b = 24 * bar
  p.loop = true
  p.metronome = true
  p.speedRatio = 0.85
  p.countIn = 2
  p.savedLoops = [SavedLoop("Verse ending", p.a, p.b)]
  try p.validate()
  let track = Track(
    pcm: pcm, project: p, diskState: p, peaks: peaks, assets: assets, reusedPeaks: false)
  // Edits write a recovery copy. Keep it out of the app's own folder, or the
  // next launch offers to recover this made-up song.
  let recovery = FileManager.default.temporaryDirectory.appending(
    path: "Shedcraft tests \(ProcessInfo.processInfo.processIdentifier)/Recovery")
  let session = Session(
    track, url: url, player: SilentTransport(), recovery: RecoverySnapshot(in: recovery))
  session.playing = true
  session.frame = 17 * bar + 21100
  session.refreshRollSources()
  session.rollVisible = true
  session.rollShown = [.bass]
  session.timeline.fit((15 * bar)..<(25 * bar))
  session.timeline.resume(session.frame)
  var notes = [PitchNote]()
  // Syncopated eighths, held roots and octave jumps around the loop boundaries.
  let roots = [39, 32, 32, 29, 39, 37, 34, 29, 39, 32]
  for (index, root) in roots.enumerated() {
    let rhythm = index.isMultiple(of: 2) ? [0, 3, 4, 6, 7] : [0, 2, 5, 6]
    let intervals = index.isMultiple(of: 2) ? [0, 7, 12, 7, 5] : [0, 0, 7, 10]
    for (i, eighth) in rhythm.enumerated() {
      let start = Int64(15 + index) * bar + Int64(eighth) * bar / 8 + Int64(noise() * 230)
      let next = i + 1 < rhythm.count ? rhythm[i + 1] : 8
      let end = start + Int64(next - eighth) * bar / 8 - Int64(300 + noise() * 1200)
      let note = PitchNote(
        key: root + intervals[i], start: start, end: end,
        bends: [0, 0, 0, 1, 0, 0, 0], strength: 0.55 + noise() * 0.35)
      notes.append(note)
    }
  }
  session.rollCache.entries[session.rollLayers[0]]?.notes = notes
  // A melody on the original recording, drawn together with the bass.
  var melody = [PitchNote]()
  for b in 15..<25 {
    for (i, key) in [64, 67, 71, 69].enumerated() {
      let start = Int64(b) * bar + Int64(i) * bar / 4
      melody.append(
        PitchNote(key: key, start: start, end: start + bar / 5, bends: [0, 0, 0], strength: 0.7))
    }
  }
  session.rollShown = [nil, .bass]
  session.rollCache.entries[RollInput()]?.notes = melody
  var scope = [Float]()
  for i in 0..<4096 {
    let t = 2 * Double.pi * Double(i) / source.sampleRate
    let bass = sin(t * 77.78) + 0.6 * sin(t * 155.56)
    let mid = sin(t * 311.13) + sin(t * 392.0) + sin(t * 466.16)
    scope.append(Float(0.24 * bass + 0.05 * mid) + (noise() - 0.5) * 0.045)
  }
  session.meters.update(
    Levels(stems: [0.64, 0.42, 0.09, 0.25, 0.51, 0.19], output: [0.74, 0.68], scope: scope),
    rate: source.sampleRate, elapsed: 1 / 30)
  return session
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_UI_RENDERS"] != nil))
@MainActor func sectionRender() async throws {
  _ = NSApplication.shared
  let folder = URL(
    fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SHED_UI_RENDERS"]))
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  let s = try rehearsal(URL(fileURLWithPath: #filePath), model: .six)
  defer { s.rollCache.close() }
  s.rollVisible = false
  s.chartVisible = true
  s.alternate(.piano)
  try #require(s.alternating == .piano)
  for light in [false, true] {
    let style = light ? "light" : "dark"
    try await render(s, 1000, 660, light: light, to: folder.appending(path: "sections-\(style).png"))
    try await render(s, 1440, 900, light: light, to: folder.appending(path: "sections-wide-\(style).png"))
  }
  try await render(s, 1000, 660, light: false, to: folder.appending(path: "section-drag.png"),
                   previewCut: true)
  s.alternate(.bass)
  try await renderPanels(s, to: folder.appending(path: "practice-panels.png"))
}

private final class LevelProbe: PracticeInput {
  var inputRunning = false
  var levels = [InputLevel]()
  func startInput() throws -> Bool {
    inputRunning = true
    return false
  }
  func stopInput() { inputRunning = false }
  func restartOnDropout(_ enabled: Bool) {}
  func inputLevels() -> [InputLevel] {
    defer { levels = [] }
    return levels
  }
  func forgetInput() { levels = [] }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_UI_RENDERS"] != nil))
@MainActor func practiceRender() async throws {
  let environment = ProcessInfo.processInfo.environment
  let folder = URL(filePath: try #require(environment["SHED_UI_RENDERS"]))
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appending(path: "After Hours.wav")
  try Data(repeating: 0, count: 64).write(to: file)
  let s = try rehearsal(file)
  // Bars 19 and 20 have no steady beat, and the playhead is in them.
  let beats = (0..<400).map { Int64($0) * 8000 }
  let grid = try BeatGrid.detected(
    beats, downbeats: beats.indices.filter { $0 % 4 == 0 }.map { beats[$0] },
    unsteady: Set(beats[72..<80]), generator: ModelID.beats.rawValue, source: s.p.primarySource)
  s.edit { $0.beatGrid = grid }
  try #require(s.timing == grid)
  s.frame = beats[74] + 900
  let probe = LevelProbe()
  s.mic.toggle(probe, for: .timing) { true }
  await s.mic.pending?.value
  func panel(_ name: String, light: Bool) async throws {
    let view = NSHostingView(
      rootView: PracticeSummary(mic: s.mic, idle: .constant(3))
        .background(Color(nsColor: .windowBackgroundColor)))
    view.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
    view.frame = NSRect(origin: .zero, size: view.fittingSize)
    let window = NSWindow(
      contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.appearance = view.appearance
    window.contentView = view
    view.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(200))
    #expect(!window.isVisible)
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try #require(bitmap.representation(using: .png, properties: [:]))
      .write(to: folder.appending(path: name))
  }
  let day = 86_400.0
  for (back, minutes) in [(1.0, (52, 38)), (2, (20, 9)), (4, (75, 61)), (5, (31, 22)), (9, (40, 30))] {
    try s.mic.ledger.log.add(
      .init(elapsed: minutes.0 * 60, playing: minutes.1 * 60), on: .now - back * day)
  }
  try await panel("practice-start.png", light: false)
  for _ in 0..<12 {
    probe.levels =
      [InputLevel](repeating: .init(rest: 0.001), count: 1000)
      + [InputLevel](repeating: .init(rest: 0.2), count: 2150)
    s.mic.update()
  }
  for light in [false, true] {
    let style = light ? "light" : "dark"
    try await render(s, 1000, 660, light: light, to: folder.appending(path: "practice-\(style).png"))
    try await panel("practice-panel-\(style).png", light: light)
  }
  s.mic.stop()
  try await panel("practice-done.png", light: false)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_UI_RENDERS"] != nil))
@MainActor func instrumentRender() async throws {
  _ = NSApplication.shared
  let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SHED_UI_RENDERS"]))
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  let session = try rehearsal(URL(fileURLWithPath: #filePath), model: .six, adaptive: true)
  defer { session.rollCache.close() }
  session.eqOpen = true
  session.eqStem = .strings
  session.p.changeBand(1, stem: .strings) { $0.gain = -4 }
  session.p.mode = .side
  for light in [true, false] {
    let suffix = light ? "light" : "dark"
    try await render(session, 1000, 660, light: light, to: folder.appending(path: "auto-\(suffix).png"))
    try await render(session, 1440, 900, light: light, to: folder.appending(path: "auto-wide-\(suffix).png"))
    try await renderPanels(session, to: folder.appending(path: "auto-mix-\(suffix).png"), light: light)
  }
}

/// Opt in with SHED_UI_RENDERS pointing to an output directory. Never order a window on screen.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_UI_RENDERS"] != nil))
@MainActor func workspaceRender() async throws {
  _ = NSApplication.shared
  let folder = URL(
    fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SHED_UI_RENDERS"]))
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  let six = try rehearsal(URL(fileURLWithPath: #filePath), model: .six)
  six.eqOpen = true
  six.eqStem = .piano
  six.p.changeBand(1, stem: .piano) { $0.gain = -4 }
  six.p.mode = .side
  for light in [false, true] {
    let style = light ? "light" : "dark"
    try await render(six, 1000, 660, light: light, to: folder.appending(path: "six-\(style).png"))
  }
  six.notationVisible = true
  six.rollShown = [.guitar, .piano]
  six.p.noteParts[.guitar] = six.rollCache.entries[RollInput()]?.notes
  six.p.noteParts[.piano] = six.p.noteParts[.guitar]?.map {
    PitchNote(key: $0.key - 12, start: $0.start, end: $0.end)
  }
  for light in [false, true] {
    let style = light ? "light" : "dark"
    try await render(six, 1000, 660, light: light, to: folder.appending(path: "six-notation-\(style).png"))
  }
  six.rollVisible = true
  six.eqOpen = false
  six.p.mode = .stereo
  try await render(six, 1440, 900, light: false, to: folder.appending(path: "six-wide.png"))
  try await renderPanels(six, to: folder.appending(path: "six-panels.png"))
  six.rollCache.close()
  let detailed = try rehearsal(URL(fileURLWithPath: #filePath), model: .detailed)
  try await renderPanels(detailed, to: folder.appending(path: "detailed-panels.png"))
  try await renderPanels(detailed, to: folder.appending(path: "detailed-light.png"), light: true)
  detailed.rollCache.close()
  let session = try rehearsal(URL(fileURLWithPath: #filePath))
  let cases: [(Int, Int, Bool, Bool)] = [
    (1240, 1330, false, true), (1000, 860, true, true),
    (1000, 660, false, false), (1000, 660, true, false),
    (1000, 660, true, true),
  ]
  let bassScope = (0..<4096).map { i in
    let t = 2 * Double.pi * Double(i) / 16000
    return Float(0.3 * sin(t * 77.78) + 0.15 * sin(t * 155.56) + 0.02 * sin(t * 1244))
  }
  for (width, height, light, eq) in cases + [(1000, 660, false, true)] {
    session.eqOpen = eq
    session.p.originalMix = !light
    session.p.mode = light ? .side : .stereo
    session.p.chordDisplayMode = light ? .roman : .concert
    session.p.semitones = light ? -12 : 0
    session.frame = light ? 24 * 32000 - 100 : 17 * 32000 + 21100
    let suffix = "-\(eq ? "eq" : "mix")" + (light ? "-light" : "")
    try await render(
      session, width, height, light: light,
      to: folder.appendingPathComponent("\(width)x\(height)\(suffix).png"))
  }

  // One stem's equalizer, with the spectrum of that stem alone.
  session.p.originalMix = false
  session.p.changeBand(0, stem: .bass) {
    $0.kind = .lowShelf
    $0.gain = 4
  }
  session.p.changeBand(3, stem: .bass) { $0.gain = -6 }
  session.p.addBand(.lowCut, frequency: 30, gain: 0, stem: .bass)
  session.p.changeBand(2, stem: .vocals) { $0.gain = 3 }
  session.p[equalizer: .vocals].bypassed = true
  session.eqStem = .bass
  session.eqOpen = true
  session.meters.update(
    Levels(stems: [0.64, 0.42, 0.09, 0.25, 0.51, 0.19], output: [0.74, 0.68], scope: bassScope, scoped: .bass),
    rate: 16000, elapsed: 1)
  try await render(
    session, 1000, 660, light: false, to: folder.appendingPathComponent("1000x660-eq-bass.png"))
  session.eqStem = nil
  session.meters.update(
    Levels(stems: [0.64, 0.42, 0.09, 0.25, 0.51, 0.19], output: [0.74, 0.68], scope: bassScope),
    rate: 16000, elapsed: 1)

  session.eqOpen = false
  let melody = session.rollCache.entries[RollInput()]?.notes
  let phrase = [(65,0,2), (67,2,2), (68,4,4), (70,8,3), (72,12,6), (70,18,2),
                (69,20,2), (68,22,2), (65,24,8)]
  var passage = [PitchNote]()
  for bar in stride(from: 16, to: 24, by: 2) {
    for (pitch, offset, length) in phrase {
      let start = Int64(bar * 32000 + offset * 2000)
      passage.append(PitchNote(key: pitch, start: start, end: start + Int64(length * 2000)))
    }
  }
  session.rollCache.entries[RollInput()]?.notes = passage
  session.notationVisible = true
  session.p.semitones = 0
  session.p.chordDisplayMode = .concert
  session.frame = 17 * 32000 + 21100
  for light in [false, true] {
    let suffix = light ? "-light" : ""
    for mode in [NotationMode.staff, .bass, .guitar] {
      session.rollShown = mode == .bass ? [.bass] : [nil]
      session.notationMode = mode
      try await render(session, 1240, 860, light: light,
        to: folder.appendingPathComponent("notation-\(mode)\(suffix).png"))
    }
    session.rollShown = [nil, .bass]
    session.notationMode = .staff
    session.eqOpen = true
    try await render(session, 1000, 660, light: light,
      to: folder.appendingPathComponent("notation-small\(suffix).png"))
    session.eqOpen = false
  }

  session.rollCache.entries[RollInput()]?.notes = melody

  // The states a new recording passes through.
  let ready = session.p
  session.eqOpen = false
  session.p.mode = .stereo
  session.p.chordDisplayMode = .concert
  session.p.semitones = 0
  session.p.chords = []
  session.p.sections = []
  session.p.stems = []
  session.p.separationModel = .six
  session.chartVisible = true
  session.frame = 0
  session.job = Task {}
  session.importProgress = ImportProgress(active: .beats)
  session.phase = "Detecting beats"
  session.fraction = 0.3
  try await render(
    session, 1240, 860, light: false, to: folder.appendingPathComponent("loading-1-beats.png"))

  var found = session.p
  found.beatGrid = found.resolvedGrid
  session.p = found
  session.importProgress?.active = .stems
  session.phase = "Separating stems"
  session.fraction = 0.58
  try await render(
    session, 1240, 860, light: false, to: folder.appendingPathComponent("loading-2-stems.png"))

  session.p = ready
  session.p.mode = .stereo
  session.p.chordDisplayMode = .concert
  session.p.semitones = 0
  session.job = nil
  session.importProgress = nil
  try await render(
    session, 1240, 860, light: false, to: folder.appendingPathComponent("loading-3-ready.png"))
  session.rollCache.close()

  // The piano roll and the chart, then the screen an empty window shows.
  session.rollVisible = true
  try await render(
    session, 1240, 860, light: false, to: folder.appendingPathComponent("roll.png"))
  session.chartVisible = true
  session.rollVisible = false
  try await render(
    session, 1240, 860, light: false, to: folder.appendingPathComponent("chart.png"))
  let chartCases: [(Int, Int, Bool, Bool)] = [
    (1440, 900, false, false), (1440, 900, false, true), (1440, 900, true, true),
    (1280, 1000, false, false), (1280, 1000, false, true),
    (1000, 700, false, false), (1000, 700, false, true), (1000, 700, true, true),
    (1000, 660, false, true),
  ]
  for (width, height, light, eq) in chartCases {
    session.eqOpen = eq
    session.p.originalMix = false
    let suffix = "-\(eq ? "eq" : "mix")" + (light ? "-light" : "")
    try await render(
      session, width, height, light: light,
      to: folder.appendingPathComponent("chart-\(width)x\(height)\(suffix).png"))
  }
  let fullChart = session.p
  session.eqOpen = false
  session.p.chords = try (0..<100).map { i in
    let loop = i < 32 ? ["Ab", "Fm", "Db", "Eb"] : ["Dbmaj9", "Fm9", "Bbm6", "Eb7sus4"]
    let name = loop[i % 4]
    var chord = ChordEvent(
      startFrame: Int64(i * 32000), endFrame: Int64((i + 1) * 32000), rootPitchClass: nil,
      quality: "")
    chord.edit(try #require(ChordSymbol(name)))
    return chord
  }
  for mode in ChordDisplayMode.allCases {
    session.p.chordDisplayMode = mode
    try await render(
      session, 1000, 700, light: mode == .roman,
      to: folder.appendingPathComponent("progression-\(mode.rawValue).png"))
  }
  session.p = fullChart
  try await renderLayoutExtremes(session, to: folder)
  session.eqOpen = false
  try await renderWelcome(to: folder.appendingPathComponent("welcome.png"))
  try await renderWelcome(to: folder.appendingPathComponent("welcome-empty.png"), empty: true)
  try await renderWelcome(to: folder.appendingPathComponent("welcome-recovery.png"), recovery: true)
  try await renderPanels(session, to: folder.appendingPathComponent("panels.png"))
}

/// The chart's smallest and largest sizes and the splits at their limits, at a large and a
/// small window. These preferences are shared by every song, so they are cleared after.
@MainActor private func renderLayoutExtremes(_ session: Session, to folder: URL) async throws {
  let defaults = UserDefaults.standard
  let keys = [
    LayoutPreference.chartSize, LayoutPreference.waveShare, LayoutPreference.equalizerHeight,
  ]
  defer { for key in keys { defaults.removeObject(forKey: key) } }
  let windows = [(1440, 900), (1000, 660)]
  session.eqOpen = false
  for step in [0, ChartSize.scales.count - 1] {
    defaults.set(step, forKey: LayoutPreference.chartSize)
    for (width, height) in windows {
      try await render(
        session, width, height, light: false,
        to: folder.appendingPathComponent("size-chart-\(step)-\(width)x\(height).png"))
    }
  }
  defaults.removeObject(forKey: LayoutPreference.chartSize)
  for (name, share) in [("strip", 0.01), ("tall", 0.95)] {
    defaults.set(share, forKey: LayoutPreference.waveShare)
    for (width, height) in windows {
      try await render(
        session, width, height, light: false,
        to: folder.appendingPathComponent("size-wave-\(name)-\(width)x\(height).png"))
    }
  }
  defaults.removeObject(forKey: LayoutPreference.waveShare)
  session.eqOpen = true
  for (name, points) in [("compact", 1.0), ("tall", 2000.0)] {
    defaults.set(points, forKey: LayoutPreference.equalizerHeight)
    for (width, height) in windows {
      try await render(
        session, width, height, light: false,
        to: folder.appendingPathComponent("size-eq-\(name)-\(width)x\(height).png"))
    }
  }
  session.eqOpen = false
}

@MainActor private func renderWelcome(
  to url: URL, empty: Bool = false, recovery: Bool = false
) async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let shelf = empty ? Shelf(Library(folder: dir.appending(path: "Empty"))) : try await exampleShelf(dir)
  if recovery { shelf.recoveryNotice = ([.newer(4)], dir) }
  let view = NSHostingView(
    rootView: WelcomeView(
      shelf: shelf, youtube: YouTubeImport(), open: { _, _, _ in },
      choose: {}))
  view.frame = NSRect(x: 0, y: 0, width: recovery ? 1000 : 1160, height: recovery ? 638 : 740)
  view.appearance = NSAppearance(named: recovery ? .aqua : .darkAqua)
  let window = NSWindow(
    contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
  window.appearance = view.appearance
  window.contentView = view
  view.layoutSubtreeIfNeeded()
  try await Task.sleep(for: .milliseconds(200))
  #expect(!window.isVisible)
  let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
  view.cacheDisplay(in: view.bounds, to: bitmap)
  try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
}

/// A temporary library with a few songs, one of them no longer on disk.
@MainActor private func exampleShelf(_ dir: URL) async throws -> Shelf {
  let library = Library(folder: dir.appending(path: "Library"))
  try FileManager.default.createDirectory(
    at: library.folder.appending(path: "Entries"), withIntermediateDirectories: true)
  let songs: [(String, LibrarySummary.Origin, Double, ClosedRange<Double>?, String, Double, Double, String)] = [
    ("Night Drive", .youtube, 2, 0.42...0.51, "Ab major", 92, 221, "Verse ending · 85% speed"),
    ("Blue in Green", .file, 26, 0.18...0.29, "D minor", 58, 337, "Bars 17–24 · 75% speed"),
    ("Spain", .project, 80, 0.06...0.11, "B minor", 128, 586, "Intro · 70% speed"),
    ("Sir Duke", .file, 340, nil, "B major", 118, 233, "Not looped yet"),
  ]
  for (i, song) in songs.enumerated() {
    let file = dir.appending(path: song.0 + (song.1 == .project ? ".shed" : ".m4a"))
    if song.1 == .project {
      try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
    } else {
      try Data().write(to: file)
    }
    let waveform = (0..<160).map { j -> UInt8 in
      let x = Double(j) / 160
      let swell = 0.55 + 0.3 * sin(x * Double(5 + i) + Double(i)) + 0.1 * sin(Double(j) * 1.7)
      return UInt8(max(0.08, min(1, swell)) * 255)
    }
    var summary = LibrarySummary(
      title: song.0, origin: song.1, opened: Date() - song.2 * 3600, waveform: waveform,
      loop: song.3, musicalKey: song.4, bpm: song.5, seconds: song.6, leftOff: song.7)
    summary.key = song.1 == .project ? "p-" + UUID().uuidString : String(format: "%064x", i + 1)
    summary.bookmark = try file.bookmarkData(options: .withoutImplicitSecurityScope)
    try library.write(summary)
    if i == songs.count - 1 { try FileManager.default.removeItem(at: file) }
  }
  let shelf = Shelf(library)
  await shelf.reload()
  #expect(shelf.entries.count == songs.count && shelf.entries.last?.location == nil)
  return shelf
}

@MainActor private func renderPanels(_ session: Session, to url: URL, light: Bool = false) async throws {
  let view = NSHostingView(
    rootView: HStack(alignment: .top, spacing: 20) {
      SourcePanel(s: session) {}
      ForEach(session.mix.stems.prefix(2)) { StemPanel(s: session, stem: $0) {} }
    }.padding(20).background(Color(nsColor: .windowBackgroundColor)))
  view.frame = NSRect(x: 0, y: 0, width: 840, height: 310)
  view.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
  let window = NSWindow(
    contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
  window.appearance = view.appearance
  window.contentView = view
  view.layoutSubtreeIfNeeded()
  try await Task.sleep(for: .milliseconds(200))
  #expect(!window.isVisible)
  let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
  view.cacheDisplay(in: view.bounds, to: bitmap)
  try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
}

@MainActor private func render(
  _ session: Session, _ width: Int, _ height: Int, light: Bool, to url: URL, previewCut: Bool = false
) async throws {
  let workspace = practiceWorkspace(session)
  let frame = NSRect(x: 0, y: 0, width: width, height: height)
  let window = PracticeWindow(
    contentRect: frame, styleMask: [.titled, .closable, .resizable, .miniaturizable],
    backing: .buffered, defer: false)
  window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
  window.contentViewController = workspace
  window.setFrame(frame, display: false)
  window.title = "After Hours — Shedcraft"
  let root = try #require(window.contentView?.superview)
  for _ in 0..<6 {
    root.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    try await Task.sleep(for: .milliseconds(100))
  }
  #expect(root.bounds.size == frame.size)
  #expect(!window.isVisible)
  let strip = try checkTimeSurfaces(
    root, roll: session.rollVisible, sections: !session.timelineSections.isEmpty)
  if previewCut {
    let view = try #require(strip)
    let before = session.p
    let offset = session.timeline.song.x(before.sections[1].startFrame, view.bounds.width)
    func event(_ kind: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
      let pt = view.convert(NSPoint(x: x, y: view.bounds.midY), to: nil)
      try #require(root.hitTest(pt) === view)
      return try #require(NSEvent.mouseEvent(
        with: kind, location: pt, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    }
    view.mouseDown(with: try event(.leftMouseDown, offset))
    view.mouseDragged(with: try event(.leftMouseDragged, offset + 50))
    try await Task.sleep(for: .milliseconds(120))
    root.layoutSubtreeIfNeeded()
    #expect(session.p == before)
  }
  let bitmap = try #require(
    NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: Int(root.bounds.width),
      pixelsHigh: Int(root.bounds.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
  root.cacheDisplay(in: root.bounds, to: bitmap)
  try captureWaves(in: root, root: root, into: bitmap)
  let png = try #require(bitmap.representation(using: .png, properties: [:]))
  try png.write(to: url)
  if previewCut { strip?.cancelOperation(nil) }
  window.contentViewController = nil
}

@MainActor private func checkTimeSurfaces(_ root: NSView, roll: Bool, sections: Bool) throws
  -> SectionInputView?
{
  var strip: SectionInputView?
  var areas = [TimelineInput.Lane: CGRect]()
  // A collapsed mixer still produces a PNG, with names painted over gain controls.
  func checkMeter(_ view: LevelView) {
    #expect(view.bounds.width >= 40)
    let frame = view.convert(view.bounds, to: root)
    #expect(frame.minX >= 0 && frame.maxX <= root.bounds.width)
  }
  func visit(_ view: NSView) {
    if let input = view as? SectionInputView {
      let rect = input.convert(input.bounds, to: root)
      strip = input
      let middle = CGPoint(x: rect.midX, y: rect.midY)
      #expect(root.hitTest(root.convert(middle, to: root.superview)) === input)
    }
    if let meter = view as? LevelView { checkMeter(meter) }
    if let input = view as? TimelineInputView {
      let rect = input.convert(input.bounds, to: root)
      areas[input.lane] = rect
      let middle = CGPoint(x: rect.midX, y: rect.midY)
      #expect(root.hitTest(root.convert(middle, to: root.superview)) === input)
    }
    for child in view.subviews { visit(child) }
  }
  visit(root)
  #expect(areas.count == (roll ? 4 : 3))
  let wave = try #require(areas[.waveform])
  if sections {
    let view = try #require(strip)
    let area = view.convert(view.bounds, to: root)
    let overview = try #require(areas[.overview])
    #expect(area.width == overview.width && area.minX == overview.minX && area.height >= 18)
  } else {
    #expect(strip == nil)
  }
  #expect(wave.width >= 900 && wave.maxX <= root.bounds.width)
  #expect(wave.height >= 56)
  for lane in roll ? [TimelineInput.Lane.roll, .ruler] : [.ruler] {
    let area = try #require(areas[lane])
    #expect(area.minX == wave.minX && area.width == wave.width)
  }
  return strip
}
