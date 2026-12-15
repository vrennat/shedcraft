import AppKit
import MetalKit
import ShedCore
import Testing

@testable import ShedAnalysis
@testable import ShedApp
@testable import ShedAudio

@Test func pointerZoomAndDiagonalDrag() {
  var t = Timeline(length: 1_000_000, rate: 48000, anchor: 400_000)
  let initial = t.visible
  for x in [0.0, 0.17, 0.5, 0.91, 1] {
    t.zoom(by: 2.7, at: x, from: initial)
    #expect(abs(t.visible.position(x, 1) - initial.position(x, 1)) <= 1)
  }
  t.zoom(by: 2, at: 0.2, from: initial, translation: 0.25)
  #expect(t.visible.span == initial.span / 2)
  #expect(t.visible.position(0.45, 1) == initial.position(0.2, 1))
  #expect(t.paused)
}

@Test func timelineBoundsAndOverviewEdges() {
  var t = Timeline(length: 100000, rate: 48000, anchor: 0)
  t.zoom(by: 1e6, at: 0)
  #expect(t.visible == TimeWindow(start: 0, span: 2400))
  t.pan(by: .max)
  #expect(t.visible.end == 100000)
  t.resize(.left, to: -500)
  #expect(t.visible == t.song)
  t.resize(.right, to: 50000)
  t.resize(.left, to: 70000)
  #expect(t.visible == TimeWindow(start: 47600, span: 2400))
  t.resize(.right, to: 1)
  #expect(t.visible.end == 50000)
  t.pan(by: .min)
  #expect(t.visible.start == 0)
  t.zoom(by: 0.00001, at: 0.9)
  #expect(t.visible == t.song)
  var tiny = Timeline(length: 20, rate: 8000, anchor: 19)
  tiny.zoom(by: 20, at: 1)
  #expect(tiny.visible == tiny.song)
}

@Test func fitRestoreAndFollow() {
  var t = Timeline(length: 200000, rate: 48000, anchor: 0)
  let original = t.visible
  t.fit(80000..<95000)
  #expect(t.visible == TimeWindow(start: 80000, span: 15000))
  t.fit(80000..<95000)
  t.pan(by: 1200)
  t.restore()
  #expect(t.visible == original && t.previous == nil)
  t.pan(by: 20000)
  t.follow(150000)
  #expect(t.visible.start == 20000)
  t.resume(150000)
  #expect(t.visible.start <= 150000 && t.visible.end > 150000)
  t.toggleFollow(0)
  t.resume(0)
  #expect(t.visible.start > 0 && !t.follows)
  t.fit(-1000..<100)
  #expect(t.visible == TimeWindow(start: 0, span: 2400))
  t.fit(199980..<250000)
  #expect(t.visible.end == 200000)
}

private struct TestTransport: Transport {
  var renderFailed: Bool { false }
  func poll(at time: Double) -> Position? { nil }
  func send(_ p: Project, audio: StemAudio, tone: Bool, frame: Int64, playing: Int32) -> Bool {
    true
  }
}

@MainActor private func makeSession(_ dir: URL, seconds: Double = 2) async throws -> Session {
  let file = dir.appendingPathComponent("fixture.wav")
  try fixture(seconds).write(file)
  return Session(
    try await Track.open(file), url: file, player: TestTransport(),
    recovery: RecoverySnapshot(in: dir))
}

@Test @MainActor func stoppingRevealsTheAnchorWhenFollowing() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let s = try await makeSession(dir)
  defer { s.close() }
  s.perform(.play)
  s.frame = s.length - 1
  s.timeline.follow(s.frame)
  #expect(s.timeline.visible.start > s.p.anchor)
  s.perform(.play)
  #expect(!s.playing && s.frame == s.p.anchor)
  #expect(s.timeline.visible.start == 0)

  // A manual pan should stay where the musician left it.
  s.perform(.play)
  s.timeline.pan(by: s.length)
  let page = s.timeline.visible
  s.perform(.play)
  #expect(s.timeline.visible == page)
}

@Test @MainActor func timelineGesturesAndKeys() async throws {
  _ = NSApplication.shared
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let s = try await makeSession(dir)
  let window = PracticeWindow(
    contentRect: NSRect(x: 0, y: 0, width: 800, height: 200),
    styleMask: .titled, backing: .buffered, defer: false)
  window.session = s
  window.isReleasedWhenClosed = false
  defer {
    window.close()
    s.close()
  }
  func drag(
    _ lane: TimelineInput.Lane, _ from: CGFloat, _ to: CGFloat, dy: CGFloat = 0,
    modifiers: NSEvent.ModifierFlags = []
  ) throws {
    let view = TimelineInputView(s, lane)
    window.contentView = view
    func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
      try #require(
        NSEvent.mouseEvent(
          with: type, location: NSPoint(x: x, y: y),
          modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    }
    view.mouseDown(with: try event(.leftMouseDown, from, 150))
    if from != to || dy != 0 {
      view.mouseDragged(with: try event(.leftMouseDragged, to, 150 + dy))
    }
    view.mouseUp(with: try event(.leftMouseUp, to, 150 + dy))
    #expect(!s.trackingTime && s.loopPreview == nil)
  }
  func key(_ key: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags = []) throws {
    let event = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: mods,
        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: key,
        charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
    window.sendEvent(event)
  }
  try drag(.overview, 100, 200)
  #expect(s.timeline.visible.start == 12000)
  try drag(.overview, 300, 400)
  #expect(s.timeline.visible.end == 48000)
  try drag(.ruler, 400, 500, dy: -100)
  let page = s.timeline.visible
  #expect(page.span == 18000 && page.position(500, 800) == 30000)
  try drag(.waveform, 100, 600)
  #expect(s.p.loop && s.p.a == page.position(100, 800))
  try drag(.roll, 600, 700)
  #expect(s.p.b == page.position(700, 800))
  try drag(.roll, 200, 300, modifiers: .shift)
  #expect(s.frame == page.position(300, 800))
  try drag(.waveform, 350, 350)
  #expect(s.frame == page.position(350, 800))
  try key("z", 6)
  #expect(s.timeline.visible.start == s.p.a && s.timeline.visible.end == s.p.b)
  try key("x", 7)
  #expect(s.timeline.visible == page)
  try key("=", 24, .command)
  #expect(s.timeline.visible.span == page.span / 2 && s.p.speedRatio == 1)
  try key("-", 27, .command)
  #expect(s.timeline.visible.span == page.span)
  try key("-", 27)
  #expect(s.p.speedRatio == 0.95)
  #expect(!window.isVisible)
}

@Test @MainActor func metalBufferReuse() async throws {
  _ = NSApplication.shared
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let s = try await makeSession(dir)
  defer { s.close() }
  let device = try #require(MTLCreateSystemDefaultDevice())
  let desc = MTLTextureDescriptor.texture2DDescriptor(
    pixelFormat: .bgra8Unorm,
    width: 800, height: 100, mipmapped: false)
  desc.usage = .renderTarget
  let pass = MTLRenderPassDescriptor()
  pass.colorAttachments[0].texture = device.makeTexture(descriptor: desc)
  let command = try #require(device.makeCommandQueue()?.makeCommandBuffer())
  let encoder = try #require(command.makeRenderCommandEncoder(descriptor: pass))
  for overview in [true, false] {
    let wave = WaveView(frame: NSRect(x: 0, y: 0, width: 800, height: 100), device: device)
    wave.configure(s, overview: overview)
    func draw(_ frame: Int64, width: CGFloat = 800) throws -> MTLBuffer {
      let geometry = WaveGeometry(
        visible: s.timeline.visible, loop: s.loopBounds,
        anchor: s.timelineAnchor, markers: s.timelineMarkers, grid: overview ? nil : s.timing)
      wave.update(geometry, playhead: frame)
      wave.encode(encoder, size: CGSize(width: width, height: 100))
      return try #require(wave.backgroundBuffer)
    }
    let first = try draw(0)
    s.p.changeBand(1) { $0.gain += 1 }
    for frame in 1...60 { #expect(try draw(Int64(frame * 100)) === first) }
    s.p.markers.append(Marker(.beat, "beat", 42))
    let marked = try draw(6100)
    #expect(marked !== first)
    let resized = try draw(6200, width: 750)
    #expect(resized !== marked)
    s.timeline.pan(by: 800)
    #expect(try draw(6300, width: 750) !== resized)
  }
  encoder.endEncoding()
  let completed: Bool = await withCheckedContinuation { continuation in
    command.addCompletedHandler { result in
      continuation.resume(returning: result.status == .completed)
    }
    command.commit()
  }
  #expect(completed)
}

@Test @MainActor func backgroundRollSources() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let s = try await makeSession(dir, seconds: 0.2)
  defer { s.close() }
  s.prepareRoll()
  await s.pitchCheck?.value
  #expect(!s.rollVisible && s.job == nil && s.rollCache.missingModel)
  s.rollCache.use { _, input in
    dispatchPrecondition(condition: .notOnQueue(.main))
    return [
      PitchNote(
        key: input.kind == .bass ? 33 : 69, start: input.offset,
        end: input.offset + 4800, bends: [], strength: 0.8)
    ]
  }
  func ready() async throws -> RollData {
    let data = try #require(s.rollCache.entries[s.rollLayers[0]])
    await s.rollCache.notesTask?.value
    try #require(data.notes != nil)
    return data
  }
  let original = try await ready()
  #expect(s.currentNotes.first?.key == 69)
  let bass = try StemAsset(s.track.pcm, kind: .bass, generator: "test", source: s.p.primarySource)
  s.assets[bass.track.id] = bass
  s.p.stems.append(bass.track)
  s.rollShown = [.bass]
  let before = try await ready()
  #expect(s.currentNotes.first?.key == 33)
  s.p.stems[0].alignmentOffsetFrames = 120
  let aligned = try await ready()
  #expect(aligned !== before && s.currentNotes.first?.start == 120)
  s.p.stems[0].gainDB = -3
  s.rollVisible = true
  s.p.loop = true
  #expect(s.rollCache.entries[s.rollLayers[0]] === aligned && s.job == nil)
  s.rollShown = [nil]
  #expect(s.rollCache.entries[s.rollLayers[0]] === original)
}

@Test @MainActor func noteEditHistory() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let s = try await makeSession(dir)
  defer { s.close() }
  s.refreshRollSources()
  let input = RollInput()
  let original = PitchNote(key: 49, start: 0, end: 12000)
  s.rollCache.entries[input]?.notes = [original]
  s.undo.groupsByEvent = false
  func change(_ action: () -> Void) {
    s.undo.beginUndoGrouping()
    action()
    s.undo.endUndoGrouping()
  }
  change { s.addNote(key: 60, at: 25100, to: input) }
  let added = try #require(s.noteSelection)
  #expect(added.note.start == 24000 && added.note.end == 36000)
  #expect(s.undo.undoActionName == "Notes")
  let grid = NoteGrid(s.p)
  let move = NoteDrag(selection: added, grid: grid, resize: false)
  change { s.replaceNote(added, with: move.preview(delta: 6400, semitones: 5)) }
  let moved = try #require(s.noteSelection)
  #expect(moved.note == PitchNote(key: 65, start: 30000, end: 42000))
  let resize = NoteDrag(selection: moved, grid: grid, resize: true)
  change { s.replaceNote(moved, with: resize.preview(delta: 12000, semitones: -2)) }
  let resized = try #require(s.noteSelection)
  #expect(resized.note.end == 54000 && resized.note.key == 65)
  change { s.replaceNote(resized, with: nil) }
  #expect(s.currentNotes == [original])
  s.edit {
    $0.speedRatio = 0.7
    $0.loop = true
  }
  s.undo.undo()
  #expect(s.currentNotes.last == resized.note && s.p.loop && s.p.speedRatio == 0.7)
  let file = dir.appendingPathComponent("notes.shed")
  try PackageStore.save(s.p, to: file)
  #expect(try PackageStore.read(file) == s.p)
  for _ in 0..<3 { s.undo.undo() }
  #expect(s.p.noteParts.isEmpty && s.currentNotes == [original])
  for _ in 0..<4 { s.undo.redo() }
  #expect(s.currentNotes == [original])
  change { s.replaceNote(NoteSelection(input: input, index: 0, note: original), with: nil) }
  s.rollCache.entries[input]?.notes = [resized.note]
  #expect(s.currentNotes.isEmpty)
  s.undo.groupsByEvent = true
  s.rollCache.use { _, _ in [original] }
  s.retranscribe()
  await s.rollCache.notesTask?.value
  #expect(s.p.noteParts[nil] == [original])
}

@Test @MainActor func rollPointerAndDelete() async throws {
  _ = NSApplication.shared
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let s = try await makeSession(dir)
  s.refreshRollSources()
  s.rollCache.entries[RollInput()]?.notes = []
  let window = PracticeWindow(
    contentRect: CGRect(x: 0, y: 0, width: 800, height: 200),
    styleMask: .titled, backing: .buffered, defer: false)
  window.session = s
  window.isReleasedWhenClosed = false
  defer {
    window.close()
    s.close()
  }
  let view = TimelineInputView(s, .roll)
  window.contentView = view
  view.keys = KeyRange(low: 56, count: 10)
  func key(_ text: String, _ code: UInt16) throws {
    window.sendEvent(
      try #require(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, characters: text,
          charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)))
  }
  func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, clicks: Int = 1) throws
    -> NSEvent
  {
    try #require(
      NSEvent.mouseEvent(
        with: type, location: CGPoint(x: x, y: y),
        modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
        context: nil, eventNumber: 1, clickCount: clicks, pressure: 1))
  }
  try key("n", 45)
  #expect(s.notationVisible && !s.chartVisible && !s.rollVisible)
  try key("p", 35)
  #expect(s.rollVisible && !s.notationVisible)
  view.mouseDown(with: try event(.leftMouseDown, 201, 90, clicks: 2))
  view.mouseUp(with: try event(.leftMouseUp, 201, 90, clicks: 2))
  #expect(s.currentNotes == [PitchNote(key: 60, start: 6000, end: 18000)])
  view.mouseDown(with: try event(.leftMouseDown, 260, 90))
  view.mouseDragged(with: try event(.leftMouseDragged, 450, 130))
  #expect(s.notePreview?.key == 62 && s.currentNotes.first?.key == 60)
  view.mouseUp(with: try event(.leftMouseUp, 450, 130))
  #expect(s.currentNotes == [PitchNote(key: 62, start: 12000, end: 24000)])
  view.mouseDown(with: try event(.leftMouseDown, 798, 130))
  view.mouseDragged(with: try event(.leftMouseDragged, 590, 130))
  view.mouseUp(with: try event(.leftMouseUp, 590, 130))
  #expect(s.currentNotes.first?.end == 18000 && s.notePreview == nil)
  try key("\u{7f}", 51)
  #expect(s.currentNotes.isEmpty && !s.trackingTime)

  let bass = try StemAsset(
    s.track.pcm, kind: .bass, generator: "fixture", source: s.p.primarySource)
  s.assets[bass.track.id] = bass
  s.p.stems = [bass.track]
  s.rollShown = [nil, .bass]
  s.rollCache.entries[RollInput(bass.track)]?.notes = []
  s.addNote(key: 60, at: 0, to: RollInput())
  for clicks in 1...2 {
    view.mouseDown(with: try event(.leftMouseDown, 601, 130, clicks: clicks))
    view.mouseUp(with: try event(.leftMouseUp, 601, 130, clicks: clicks))
  }
  #expect(s.p.noteParts[nil]?.map(\.key) == [60, 62])
  #expect(s.p.noteParts[.bass] == nil)
}

@Test @MainActor func partEditsSurviveAnalysis() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let s = try await makeSession(dir)
  defer { s.close() }
  s.refreshRollSources()
  func install() throws {
    let bass = try StemAsset(
      s.track.pcm, kind: .bass, generator: "fixture", source: s.p.primarySource)
    s.assets[bass.track.id] = bass
    s.edit(arriving: true) { $0.stems = [bass.track] }
  }
  try install()
  s.rollShown = [.bass]
  let first = s.rollLayers[0]
  s.rollCache.entries[first]?.notes = []
  s.addNote(key: 41, at: 24000, to: first)
  let before = s.currentNotes
  try install()
  #expect(first != s.rollLayers[0] && s.currentNotes == before)
  let newGrid = try BeatGrid.detected(
    [0, 22000, 46000, 69000, 91000], downbeats: [0, 91000],
    generator: "fixture", source: s.p.primarySource)
  s.edit(arriving: true) {
    $0.beatGrid = newGrid
    $0.setKey(tonic: 1, minor: true)
  }
  #expect(s.currentNotes == before)
  s.rollCache.use { _, _ in throw CocoaError(.fileReadUnknown) }
  s.retranscribe()
  await s.rollCache.notesTask?.value
  #expect(s.currentNotes == before)
  s.rollCache.use { _, _ in [PitchNote(key: 38, start: 0, end: 11000)] }
  s.retranscribe()
  s.addNote(key: 43, at: 46000, to: s.rollLayers[0])
  await s.rollCache.notesTask?.value
  #expect(s.currentNotes.map(\.key) == [41, 43])
  #expect(s.p.noteParts[nil] == nil)
}

@Test @MainActor func undoFreshTranscription() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let s = try await makeSession(dir)
  defer { s.close() }
  s.refreshRollSources()
  let first = PitchNote(key: 62, start: 0, end: 10000)
  let second = PitchNote(key: 63, start: 0, end: 12000)
  s.rollCache.entries[RollInput()]?.notes = [first]
  s.rollCache.use { _, _ in [second] }
  s.undo.groupsByEvent = false
  s.undo.beginUndoGrouping()
  s.retranscribe()
  await s.rollCache.notesTask?.value
  s.undo.endUndoGrouping()
  #expect(s.currentNotes == [second])
  s.undo.undo()
  #expect(s.currentNotes == [first])
  s.undo.redo()
  #expect(s.currentNotes == [second])
}

@Test @MainActor func savedNotesWithoutCachedStemAudio() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  let s = try await makeSession(dir)
  defer { s.close() }
  let asset = try StemAsset(
    s.track.pcm, kind: .bass, generator: "fixture", source: s.p.primarySource)
  let note = PitchNote(key: 40, start: 0, end: 24000)
  s.p.stems = [asset.track]
  s.p.noteParts[.bass] = [note]
  s.refreshRollSources()
  s.rollShown = [.bass]
  #expect(s.currentNotes == [note])
  #expect(s.rollCache.entries[RollInput(asset.track)] == nil)
}
