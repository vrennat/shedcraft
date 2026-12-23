import ShedAnalysis
import AppKit
import Observation
import QuartzCore
import ShedAudio
import ShedCore
import SwiftUI
import UniformTypeIdentifiers

enum Action: String, CaseIterable {
  case soloDrums = "Solo drums"
  case soloBass = "Solo bass"
  case soloVocals = "Solo vocals"
  case soloOther = "Solo other"
  case soloGuitar = "Solo guitar"
  case soloPiano = "Solo piano"
  case muteDrums = "Mute drums"
  case muteBass = "Mute bass"
  case muteVocals = "Mute vocals"
  case muteOther = "Mute other"
  case muteGuitar = "Mute guitar"
  case mutePiano = "Mute piano"
  case drumLock = "Drum pitch lock"
  case bassUp = "Bass +8va"
  static let solos: [Action] = [.soloDrums, .soloBass, .soloVocals, .soloOther, .soloGuitar, .soloPiano]
  static let mutes: [Action] = [.muteDrums, .muteBass, .muteVocals, .muteOther, .muteGuitar, .mutePiano]
  case play = "Play / stop"
  case pause = "Pause / resume"
  case rewind = "Rewind"
  case anchor = "Set anchor"
  case back = "Previous bar"
  case forward = "Next bar"
  case previous = "Previous section"
  case next = "Next section"
  case start = "Set A"
  case end = "Set B"
  case loop = "Loop"
  case microphone = "Mic Auto-Restart"
  case practice = "Practice session"
  case restart = "Restart"
  case click = "Metronome"
  case count = "Count-in"
  case bar = "Bar"
  case beat = "Beat"
  case section = "Section"
  case slower = "Slower"
  case faster = "Faster"
  case normal = "Original speed"
  case down = "Pitch down"
  case up = "Pitch up"
  case reset = "Original pitch"
}

protocol Transport {
  var outputStalled: Bool { get }
  var renderFailed: Bool { get }
  func poll(at time: Double) -> Position?
  func levels(includeScope: Bool) -> Levels?
  func send(_ p: Project, audio: StemAudio, tone: Bool, frame: Int64, playing: Int32) -> Bool
  func send(_ p: Project, audio: StemAudio, tone: Bool, frame: Int64, playing: Int32,
    alternating: StemKind?) -> Bool
  func scope(_ stem: StemKind?)
}
extension Transport {
  var outputStalled: Bool { false }
  func send(_ p: Project, audio: StemAudio, tone: Bool, frame: Int64, playing: Int32,
    alternating: StemKind?) -> Bool {
    send(p, audio: audio, tone: tone, frame: frame, playing: playing)
  }
  // Test transports have no audio to meter.
  func levels(includeScope: Bool) -> Levels? { nil }
  func scope(_ stem: StemKind?) {}
}
extension Player: Transport {
  func levels(includeScope: Bool) -> Levels? { includeScope ? meterLevels() : meterPeaks() }
}

@MainActor @Observable final class Session {
  let track: Track
  let player: any Transport
  let mic = MicControl()
  let meters = Meters()
  @ObservationIgnored let playheads = Playheads()
  /// Host times of the latest display refresh and meter update.
  @ObservationIgnored private var displayedAt = 0.0
  @ObservationIgnored private var meteredAt = 0.0
  /// True while a control is being dragged. The recovery write waits for it,
  /// and the whole drag is one undo step.
  @ObservationIgnored var holding: () -> Bool = { false }
  @ObservationIgnored private var checkpointDue = false
  /// The drag in progress already has its undo step.
  @ObservationIgnored private var dragRecorded = false
  @ObservationIgnored private var snapshot: RecoverySnapshot
  /// Keeps an unsaved recording's state in the library, so closing it never asks to save.
  @ObservationIgnored private let memory: Memory?
  /// Shows a prompt and returns the choice. Tests answer without a window.
  @ObservationIgnored var ask: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }
  /// Why the library could not keep this song's latest state, if it could not.
  private(set) var libraryFailure: String?
  private var recovered = false
  let undo = UndoManager()
  @ObservationIgnored private var estimatedTempo: TempoEstimate.Result?
  /// Until the estimate is in, there is no tempo to double or halve.
  private(set) var estimating = false
  /// What the player has set since opening, so the estimate and the first beat detection don't
  /// replace it. The values can't tell: bar one can be chosen at the start of the recording,
  /// where it was anyway.
  struct Chosen {
    var bpm = false, barOne = false
    /// Doubled this many times, or halved if negative.
    var octaves = 0
    var isEmpty: Bool { !bpm && octaves == 0 && !barOne }
  }
  @ObservationIgnored private(set) var chosen = Chosen()
  @ObservationIgnored private(set) lazy var history = UndoLog(undo)
  var assets: [UUID: StemAsset]
  var job: Task<Void, Never>?
  var eqOpen = false
  func toggleEQ() { eqOpen.toggle() }
  /// The stem whose equalizer is shown, or nil for the whole mix.
  var eqStem: StemKind? { didSet { player.scope(eqStem) } }
  func editEQ(of stem: StemKind?) {
    eqStem = stem
    eqOpen = true
  }
  /// `eqStem` while that stem can play, so its equalizer can be heard.
  var eqTarget: StemKind? {
    guard let eqStem, !missingStems, mix.stems.contains(where: { $0.kind == eqStem }) else {
      return nil
    }
    return eqStem
  }
  @ObservationIgnored private var lastScroll: (stem: StemKind?, slot: Int, time: TimeInterval)?
  func scrollWidth(slot: Int, factor: Float, at time: TimeInterval) {
    let stem = eqTarget
    let continuing = lastScroll.map {
      $0.stem == stem && $0.slot == slot && (0..<0.3).contains(time - $0.time)
    } ?? false
    let before = p
    equalize(continuingScroll: continuing) { $0.changeBand(slot) { $0.q *= factor } }
    if before != p { lastScroll = (stem, slot, time) }
  }

  /// Changes the equalizer being edited. Shaping a stem means wanting to hear the stems.
  func equalize(continuingScroll: Bool = false, _ change: (inout Equalization) -> Void) {
    let stem = eqTarget
    edit(continuingScroll: continuingScroll) { p in
      let old = p[equalizer: stem]
      change(&p[equalizer: stem])
      if stem != nil && p[equalizer: stem] != old { p.originalMix = false }
    }
  }
  var playbackFailure = ""
  @ObservationIgnored private var lostOutput = false
  var importProgress: ImportProgress?
  /// When the import's chart landed, so what it brings can fade in rather than pop.
  @ObservationIgnored var chartLanded: ContinuousClock.Instant?
  var revealing: Bool { chartLanded.map { .now - $0 < .seconds(1) } ?? false }
  @ObservationIgnored var reportID = 0
  var phase = ""
  var stemMessage = ""
  var fraction = 0.0
  // Dragging a fader or an EQ point replaces p at the display rate, and only the mixer
  // shows those values. Views of p hear of every other change; `mix` hears of all.
  @ObservationIgnored private var project: Project
  private var revision = 0
  private var mixRevision = 0
  var p: Project {
    get {
      _ = revision
      return project
    }
    set {
      let old = project
      project = newValue
      mixRevision &+= 1
      // Views also show whether there is anything to save.
      if !Self.sameSong(old, newValue) || (old != saved) != (newValue != saved) { revision &+= 1 }
      publish(since: old)
    }
  }
  /// `p`, for views that show gains and EQ bands.
  var mix: Project {
    _ = mixRevision
    return project
  }
  private static func sameSong(_ old: Project, _ new: Project) -> Bool {
    var old = old
    old.bands = new.bands
    if old.stems.map(\.id) == new.stems.map(\.id) {
      for i in old.stems.indices {
        old.stems[i].gainDB = new.stems[i].gainDB
        old.stems[i].equalizer = new.stems[i].equalizer
      }
    }
    return old == new
  }
  // Publish the timeline fields separately too, so the timeline skips unrelated edits.
  private func publish(since oldValue: Project) {
    chart.update(p, frame: frame)
    refreshReadout()
    if oldValue.anchor != p.anchor { timelineAnchor = p.anchor }
    if oldValue.sections != p.sections { timelineSections = p.sections }
    if oldValue.markers != p.markers { timelineMarkers = p.markers }
    if oldValue.a != p.a || oldValue.b != p.b || oldValue.loop != p.loop {
      timelineLoop = p.loop ? p.a...p.b : nil
    }
    if oldValue.stems != p.stems {
      if let eqStem, !p.stems.contains(where: { $0.kind == eqStem }) { self.eqStem = nil }
      if !rollSources.isEmpty { refreshRollSources() }
    }
    if oldValue.noteParts != p.noteParts {
      noteSelection = nil
      requestNotes()
    }
  }
  private(set) var timelineAnchor: Int64
  private(set) var timelineSections: [SongSection]
  private(set) var timelineMarkers: [Marker]
  private(set) var timelineLoop: ClosedRange<Int64>?
  let chart: ChartState
  private var diskState: Project?
  var saved: Project
  var location: URL?
  /// Moves on every display refresh, so views follow `playheads` or `readout` instead.
  @ObservationIgnored var frame: Int64 {
    didSet {
      guard frame != oldValue else { return }
      chart.follow(frame)
      refreshReadout()
      playheads.move(to: frame)
    }
  }
  let readout: Readout
  var playing = false
  private(set) var alternating: StemKind?
  private(set) var backingPass = false
  var tone = false
  var speed: Double
  var count = 0
  var timeline: Timeline
  var trackingTime = false
  var loopPreview: ClosedRange<Int64>?
  var barPreview: (bar: BeatAnchor, frame: Int64)?
  var loopBounds: ClosedRange<Int64>? {
    loopPreview ?? timelineLoop
  }
  func zoomTime(_ factor: Double) {
    let x = timeline.visible.x(frame, 1)
    timeline.zoom(by: factor, at: (0...1).contains(x) ? x : 0.5)
  }
  var chartVisible = false { didSet { if chartVisible { rollVisible = false; notationVisible = false } } }
  var rollVisible = false {
    didSet {
      if rollVisible { chartVisible = false; notationVisible = false }
      else { noteSelection = nil }
    }
  }
  var notationVisible = false { didSet { if notationVisible { rollVisible = false; chartVisible = false } } }
  var notationMode = NotationMode.staff
  let rollCache = RollCache()
  /// The pitch range chosen by hand. Nil fits the visible notes.
  var rollKeys: KeyRange?
  var noteSelection: NoteSelection?
  var notePreview: PitchNote?
  var rollSources = [RollInput]()
  /// Which parts the piano roll shows: nil is the original recording.
  var rollShown: Set<StemKind?> = [nil] { didSet { noteSelection = nil; requestNotes() } }
  @ObservationIgnored var pitchCheck: Task<Void, Never>?
  var editingChord: ChordDraft?
  var loopName = ""
  var suspended = false
  var learning: Action?
  private var statusMessage = ""
  var message: String {
    get {
      if let libraryFailure, location == nil {
        return "Shedcraft could not keep this song in its library. Save it as a project. \(libraryFailure)"
      }
      return statusMessage
    }
    set { statusMessage = newValue }
  }
  var tempo = TapTempo()
  @ObservationIgnored private var autosave: Task<Void, Never>?
  @ObservationIgnored private var pedals: Pedals?
  @ObservationIgnored private var timer: Timer?
  var rate: Double { track.project.primarySource.sampleRate }
  var length: Int64 { track.project.primarySource.frameCount }
  private(set) var timing: BeatGrid { didSet { refreshReadout() } }
  private func refreshReadout() { readout.update(p, timing: timing, frame: frame) }
  var dirty: Bool {
    if location == nil && libraryFailure != nil { return true }
    return recovered || (p != saved && (memory == nil || location != nil))
  }

  init(
    _ track: Track, url: URL, player: any Transport, recovery: RecoverySnapshot = RecoverySnapshot(),
    shelf: Shelf? = nil
  ) {
    self.track = track
    self.player = player
    snapshot = recovery
    recovered = recovery.state != nil
    assets = track.assets
    let project = track.project
    timelineAnchor = project.anchor
    timelineSections = project.sections
    timelineMarkers = project.markers
    timelineLoop = project.loop ? project.a...project.b : nil
    self.project = project
    chart = ChartState(project, frame: project.anchor)
    chartVisible = !project.chords.isEmpty
    let timing = project.resolvedGrid
    self.timing = timing
    readout = Readout(project, timing: timing, frame: project.anchor)
    // Keep the exact JSON state for conflict checks.
    diskState = track.diskState
    saved = track.diskState ?? project
    timeline = Timeline(length: project.primarySource.frameCount,
      rate: project.primarySource.sampleRate, anchor: project.anchor)
    frame = track.project.anchor
    speed = track.project.speedRatio
    let file = recovery.state == nil && url.pathExtension.lowercased() == "shed" ? url : nil
    #if SHED_PREVIEW
    // Opening a project in a preview must never upgrade the original on autosave.
    location = nil
    memory = file == nil ? shelf.map { Memory(shelf: $0, track: track, project: nil) } : nil
    #else
    location = file
    memory = shelf.map { Memory(shelf: $0, track: track, project: file) }
    #endif
    memory?.reported = { [weak self] in self?.libraryFailed($0) }
    if dirty && p != snapshot.state { checkpoint() }
    remember()
    send(frame: frame)
  }
  convenience init(
    live track: Track, url: URL, player: Player, recovery: RecoverySnapshot, shelf: Shelf? = nil
  ) {
    self.init(track, url: url, player: player, recovery: recovery, shelf: shelf)
    holding = { NSEvent.pressedMouseButtons & 1 != 0 }
    prepareRoll()
    do {
      pedals = try Pedals { [weak self] pedal in Task { @MainActor in self?.receive(pedal) } }
    } catch { message = "MIDI unavailable" }
    // The display drives the transport. This covers the window being off screen,
    // where pedals still work, and the chores that need no particular rate.
    timer = liveTimer(every: 0.1) { [weak self] in
      guard let self else { return }
      self.mic.update()
      self.flushCheckpoint()
      let now = CACurrentMediaTime()
      if now - self.displayedAt > 0.2 { self.refresh(at: now) }
    }
  }
  /// A display refresh whose picture will appear at `time`.
  func display(at time: Double) {
    displayedAt = CACurrentMediaTime()
    refresh(at: time)
  }
  /// Brings the interface up to what is heard at `time`. Properties are assigned
  /// only when they change, since every assignment redraws their readers.
  private func refresh(at time: Double) {
    let since = time - meteredAt
    if since > Meters.interval - 0.002, let levels = player.levels(includeScope: eqOpen) {
      meters.update(levels, rate: rate, elapsed: min(since, 0.1))
      meteredAt = time
    }
    if player.renderFailed { playbackFailure = "Could not render audio." }
    let position = player.poll(at: time)
    if player.outputStalled {
      if !lostOutput {
        lostOutput = true
        pauseOutput()
        playbackFailure = Self.outputWarning
      }
      return
    }
    if lostOutput {
      lostOutput = false
      if playbackFailure == Self.outputWarning { playbackFailure = "" }
    }
    guard let pos = position else { return }
    if alternating != nil && backingPass != pos.backingPass { backingPass = pos.backingPass }
    if mic.armed != pos.armed { mic.armed = pos.armed }
    if mic.signalPresent != pos.signalPresent { mic.signalPresent = pos.signalPresent }
    frame = pos.frame
    if pos.playing && !playing { timeline.resume(pos.frame) }
    if playing != pos.playing { playing = pos.playing }
    let page = timeline.visible
    if pos.playing && timeline.follows && !timeline.paused && !trackingTime && (pos.frame < page.start || pos.frame >= page.end) {
      timeline.follow(pos.frame)
    }
    if speed != pos.speed { speed = pos.speed }
    if count != pos.count { count = pos.count }
  }
  private static let updateWarning = "Could not update playback."
  private static let outputWarning = "Audio stopped. Check Sound settings and relaunch Shedcraft."

  // A queued restart may not yet have reached the display.
  private func pauseOutput() {
    tone = false
    send(playing: 0)
    playing = false
  }

  func close() {
    mic.stop()
    pauseOutput()
    suspended = true
    if location != nil || libraryFailure == nil {
      remember()
      memory?.flush()
    }
    job?.cancel()
    pitchCheck?.cancel()
    rollCache.close()
    assets.removeAll()
    timer?.invalidate()
    autosave?.cancel()
    pedals = nil
    undo.removeAllActions()
    history.reset()
    // Called only after a confirmed close or successful document switch.
    clearSnapshot()
  }
  /// Until the library holds the song again, it counts as unsaved: closing asks
  /// first, and edits make a recovery copy.
  private func libraryFailed(_ error: String?) {
    libraryFailure = error
    // A song being switched away from is asked about by `release`.
    guard !suspended else { return }
    checkpointDue = true
    flushCheckpoint()
  }
  /// Stop edits before the last write on quit, close, or a song switch. Ask
  /// once about any unsaved changes, and never retry a discarded write.
  func release() async -> Bool {
    suspended = true
    job?.cancel()
    await job?.value
    await rememberNow()
    // Save panels are synchronous and need the editor available.
    suspended = false
    guard confirmClose() else {
      if libraryFailure != nil { libraryFailed(libraryFailure) }
      return false
    }
    pauseOutput()
    suspended = true
    return true
  }
  func rememberNow() async {
    guard let memory else { return }
    remember()
    memory.flush()
    await memory.settled()
  }
  /// A saved project is listed as it is on disk.
  private func remember() {
    guard let memory else { return }
    let state = location == nil || saved == p ? p : saved
    let grid = state == p ? timing : state.resolvedGrid
    memory.note(state, timing: grid, assets: assets, project: location)
  }
  private func clearSnapshot() {
    do { try snapshot.discard() } catch {
      message = "Could not remove the recovery copy. \(error.localizedDescription)"
    }
  }
  /// Writing on every movement of a drag stalls the interface.
  func flushCheckpoint() {
    guard !suspended, !holding() else { return }
    dragRecorded = false
    if checkpointDue { checkpoint() }
  }
  private func checkpoint() {
    checkpointDue = false
    remember()
    if !dirty {
      clearSnapshot()
      return
    }
    do { try snapshot.update(p, assets: assets) } catch {
      message = "Recovery failed. Save your project now. \(error.localizedDescription)"
    }
  }
  func receive(_ pedal: Pedal) {
    guard !suspended else { return }
    if let learning {
      pedal.learn(learning.rawValue)
      message = "\(pedal.key) → \(learning.rawValue)"
      self.learning = nil
    } else if let value = pedal.binding(),
      let action = Action(rawValue: value)
    {
      perform(action)
    }
  }
  var canAlternate: Bool {
    p.loop && !p.originalMix && hasStems && p.stems.count >= 2
  }

  /// Preview the two mixes without touching the document, undo stack or export.
  func alternate(_ kind: StemKind?) {
    guard !suspended, kind != alternating else { return }
    if let kind, !canAlternate || !p.stems.contains(where: { $0.kind == kind }) { return }
    let start = kind == nil ? -1 : p.a
    guard player.send(monitor, audio: audio, tone: tone, frame: start, playing: -1, alternating: kind)
    else {
      playbackFailure = Self.updateWarning
      return
    }
    if playbackFailure == Self.updateWarning { playbackFailure = "" }
    alternating = kind
    backingPass = false
    if start >= 0 {
      frame = start
      timeline.reveal(start)
    }
  }

  func send(frame: Int64 = -1, playing: Int32 = -1) {
    if lostOutput && tone { tone = false }
    if !player.send(monitor, audio: audio, tone: tone, frame: frame, playing: playing,
      alternating: alternating) {
      playbackFailure = Self.updateWarning
    } else if playbackFailure == Self.updateWarning {
      playbackFailure = ""
    }
  }
  func binding<T>(_ key: WritableKeyPath<Project, T>) -> Binding<T> {
    Binding(get: { self.p[keyPath: key] }, set: { value in self.edit { $0[keyPath: key] = value } })
  }
  /// `arriving` marks a result that lands on its own, such as analysis finishing.
  /// It gets its own undo step even if a control is being dragged at the time.
  func edit(arriving: Bool = false, continuingScroll: Bool = false, _ change: (inout Project) -> Void) {
    guard !suspended else { return }
    let old = p, chosenBefore = chosen
    var next = p
    change(&next)
    guard old != next else { return }
    guard (try? next.validate()) != nil else {
      chosen = chosenBefore
      return
    }
    // Preflight a new voice bank before committing an edit. UndoManager has already
    // consumed its entry during replay, so restore the document and register the
    // inverse even if the normal playback send below fails.
    let replay = undo.isUndoing || undo.isRedoing
    let reconfigure = !replay && (old.originalMix != next.originalMix
      || old.stems.map(\.id) != next.stems.map(\.id))
    if reconfigure {
      var candidate = next
      if candidate.stems.contains(where: { assets[$0.id] == nil }) {
        candidate.stems = []
        candidate.automaticParts = nil
        candidate.clearMissingTarget()
      }
      let parts = audio(for: candidate)
      guard player.send(candidate, audio: parts, tone: tone, frame: -1, playing: -1) else {
        playbackFailure = "Could not switch stems. Kept the current mix."
        return
      }
      playbackFailure = ""
    }
    // Only the first change of a drag is recorded, so undo returns to where it started.
    // Undo and redo always record, to build each other's history.
    // Moving around and practice settings are not edits of the song, so they stay out.
    lastScroll = nil
    let held = !arriving && holding()
    if old.changesSong(to: next) {
      if replay || !(continuingScroll || (held && dragRecorded)) {
        let name = old.changeName(to: next)
        // An estimate replaces the opening tempo without adding an undo step.
        // Snapshots taken before it arrived still contain the provisional tempo.
        let provisional = estimatedTempo == nil
        undo.registerUndo(withTarget: self) { target in
          MainActor.assumeIsolated {
            var restored = old
            if provisional, let estimate = target.estimatedTempo {
              Self.fill(&restored, from: estimate, keeping: chosenBefore)
            }
            target.edit {
              $0 = restored.keepingPractice(of: $0)
              target.chosen = chosenBefore
            }
          }
        }
        undo.setActionName(name)
        if !undo.isUndoing && !undo.isRedoing { history.note(name) }
      }
      dragRecorded = held
    }
    if old.beatGrid != next.beatGrid || old.bpm != next.bpm || old.grid != next.grid {
      timing = next.resolvedGrid
    }
    if alternating != nil && (!next.loop || next.originalMix || old.stems.map(\.id) != next.stems.map(\.id)
      || zip(old.stems, next.stems).contains(where: {
        $0.isMuted != $1.isMuted || $0.isSoloed != $1.isSoloed
      })) {
      alternating = nil
      backingPass = false
    }
    p = next
    if old.sections != next.sections && next.loop && (old.a != next.a || old.b != next.b)
        && (frame == old.a || frame < next.a || frame >= next.b) {
      frame = next.a
      timeline.reveal(frame)
      send(frame: frame)
    } else if !reconfigure {
      send()
    }
    changed()
  }
  /// Keeps the new state safe: in the library, a recovery copy or, after a pause, the saved file.
  private func changed() {
    checkpointDue = true
    flushCheckpoint()
    autosave?.cancel()
    if location != nil && dirty {
      autosave = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(3)) } catch { return }
        _ = self?.save()
      }
    }
  }
  @discardableResult func save(copy: Bool = false) -> Bool {
    guard !suspended else { return false }
    var url = copy ? nil : location
    if url == nil {
      let panel = NSSavePanel()
      panel.nameFieldStringValue =
        (p.primarySource.name as NSString).deletingPathExtension + ".shed"
      panel.allowedContentTypes = [
        UTType(exportedAs: "org.shedcraft.project", conformingTo: .package)
      ]
      guard panel.runModal() == .OK, let chosen = panel.url else { return false }
      url = chosen
    }
    guard let url else { return false }
    do {
      try write(to: url, copy: copy)
      return true
    } catch {
      NSAlert(error: error).runModal()
      return false
    }
  }
  func write(to url: URL, copy: Bool) throws {
    var written = p
    if copy || location == nil { written.id = UUID() }
    try track.save(
      written, to: url, replacing: copy || location == nil ? nil : diskState, assets: assets)
    if p.id != written.id { p = written }
    autosave?.cancel()
    diskState = p
    saved = p
    recovered = false
    location = url
    clearSnapshot()
    remember()
  }
  func confirmClose() -> Bool {
    if !dirty { return true }
    if location != nil && save() { return true }
    let alert = NSAlert()
    alert.messageText = "Save this practice project?"
    alert.informativeText = "Keep your loops, markers and playback settings in a .shed file."
    if let libraryFailure, location == nil {
      alert.informativeText =
        "The library update failed (\(libraryFailure)). "
        + "Save a project to keep your latest changes."
    } else if location != nil {
      alert.informativeText =
        "The original could not be updated. Keep your edits in a new project or discard them."
    }
    // The library package may already be on disk if only its Recents row failed.
    let leave = libraryFailure != nil && location == nil ? "Close Anyway" : "Discard"
    for title in [location == nil ? "Save…" : "Save a Copy…", leave, "Cancel"] {
      alert.addButton(withTitle: title)
    }
    switch ask(alert) {
    case .alertFirstButtonReturn: return save(copy: location != nil)
    case .alertSecondButtonReturn: return true
    default: return false
    }
  }
  func export(loop: Bool, aac: Bool) {
    let panel = NSSavePanel()
    panel.allowedContentTypes = [aac ? .mpeg4Audio : .wav]
    panel.nameFieldStringValue =
      (loop ? "Practice loop" : "Practice track") + (aac ? ".m4a" : ".wav")
    guard panel.runModal() == .OK, let url = panel.url else { return }
    var project = monitor
    let stems = audio
    if playing { project.speedRatio = speed }
    let pcm = track.pcm
    message = "Exporting…"
    Task {
      do {
        try await Task.detached { [project] in
          try Bounce.render(pcm, project, loop: loop, audio: stems).write(url)
        }.value
        message = "Exported \(url.lastPathComponent)"
      } catch {
        message = "Export failed"
        NSAlert(error: error).runModal()
      }
    }
  }
  func seek(_ value: Int64) {
    let k = min(length - 1, max(0, value))
    edit {
      $0.anchor = k
      if k < $0.a || k >= $0.b { $0.loop = false }
    }
    frame = k
    timeline.reveal(k)
    send(frame: k)
  }
  func select(_ a: Int64, _ b: Int64, fixedRange: Bool? = true) {
    guard p.validLoop(a, b) else { return }
    edit {
      $0.fixedLoopRange = fixedRange
      $0.a = a
      $0.b = b
      $0.loop = true
      $0.anchor = a
    }
    frame = a
    timeline.reveal(a)
    send(frame: a)
  }
  /// Loops a part and zooms to it, with a little of what surrounds it. Following
  /// stays on, so the view moves again if playback leaves the part.
  func practice(_ a: Int64, _ b: Int64) {
    guard p.validLoop(a, b) else { return }
    select(a, b, fixedRange: nil)
    let margin = (b - a) / 20
    timeline.fit(a - margin..<b + margin)
    timeline.resume(a)
  }
  /// Fills in a new recording's tempo. It is recomputed on each open, so it neither enters undo
  /// nor dirties the document, unless that was already saved with the provisional tempo.
  @discardableResult func estimateTempo() -> Task<Void, Never> {
    let start = p
    return findTempo { session, found in
      if let found { session.applyEstimate(found, startedWith: start) }
    }
  }
  /// Takes about 0.05 seconds for a song of four minutes. `use` runs before anything can
  /// see that the estimate is in.
  func findTempo(
    _ use: @escaping @MainActor (Session, TempoEstimate.Result?) -> Void
  ) -> Task<Void, Never> {
    let pcm = track.pcm
    estimating = true
    return Task { [weak self] in
      let found = await Task.detached(priority: .utility) { TempoEstimate.find(pcm) }.value
      guard let self else { return }
      use(self, found)
      estimating = false
    }
  }

  /// Edits made in the meantime stay, and undoing them brings back the estimate, not the
  /// provisional tempo.
  func applyEstimate(_ found: TempoEstimate.Result, startedWith start: Project) {
    guard !suspended, start.beatGrid == nil else { return }
    estimatedTempo = found
    var next = p
    Self.fill(&next, from: found, keeping: chosen)
    p = next
    if location == nil { Self.fill(&saved, from: found, keeping: Chosen()) }
    timing = next.resolvedGrid
    send()
    // The library, the recovery copy and a saved file may hold the provisional tempo.
    changed()
  }
  /// Leaves the project as it is if a locked bar doesn't fit the estimate.
  private static func fill(
    _ project: inout Project, from estimate: TempoEstimate.Result, keeping chosen: Chosen
  ) {
    let grid = project.resolvedGrid
    guard grid.generatorID == "manual", !(chosen.bpm && chosen.barOne) else { return }
    let locked = grid.beats.first { $0.isUserLocked && $0.barNumber == 1 }?.sourceFrame
    try? project.useManualTempo(
      chosen.bpm ? project.bpm : estimate.bpm,
      barOne: locked ?? (chosen.barOne ? project.grid : estimate.barOne))
  }
  /// Leaves bar one where it is unless given another.
  func setTempo(_ bpm: Double, barOne: Int64? = nil) {
    edit { project in
      do {
        try project.useManualTempo(bpm, barOne: barOne ?? project.grid)
        if project.beatGrid == nil { project.beatGrid = project.resolvedGrid }
        chosen.bpm = true
        if barOne != nil { chosen.barOne = true }
      } catch let error as GridEditError { message = error.localizedDescription }
      catch { message = "Tempo change would lose a locked bar." }
    }
  }
  func canScaleBeats(doubling: Bool) -> Bool {
    !estimating && p.canScaleBeats(doubling: doubling)
  }
  func scaleBeats(doubling: Bool) {
    guard !estimating else { return }
    edit { project in
      do {
        try project.scaleBeats(doubling: doubling)
        chosen.octaves += doubling ? 1 : -1
      } catch { message = error.localizedDescription }
    }
  }
  func setMeter(_ meter: Meter) {
    edit { project in
      do { try project.setMeter(meter) }
      catch { message = error.localizedDescription }
    }
  }
  func lockBar(_ bar: Int, at frame: Int64) {
    edit { project in
      do { try project.lockBar(bar, at: frame) }
      catch let error as GridEditError { message = error.localizedDescription }
      catch { message = "Barline would cross another lock or the recording boundary." }
    }
  }
  func tap() {
    if let bpm = tempo.tap(at: ProcessInfo.processInfo.systemUptime) {
      setTempo(bpm, barOne: frame)
    }
  }
  func perform(_ action: Action, fine: Bool = false) {
    if lostOutput && (action == .play || action == .pause || action == .restart) {
      playbackFailure = Self.outputWarning
      return
    }
    switch action {
    case .soloDrums, .soloBass, .soloVocals, .soloOther, .soloGuitar, .soloPiano:
      change(StemKind.allCases[Action.solos.firstIndex(of: action)!]) { $0.isSoloed.toggle() }
    case .muteDrums, .muteBass, .muteVocals, .muteOther, .muteGuitar, .mutePiano:
      change(StemKind.allCases[Action.mutes.firstIndex(of: action)!]) { $0.isMuted.toggle() }
    case .drumLock: change(.drums) { $0.followsGlobalPitch.toggle() }
    case .bassUp: change(.bass) { $0.octaveUpMonitor.toggle() }
    case .play, .pause:
      if playing {
        if action == .play {
          frame = p.anchor
          if !trackingTime { timeline.follow(frame) }
        }
        send(frame: action == .play ? p.anchor : -1, playing: 0)
      } else {
        timeline.resume(frame)
        send(playing: 1)
      }
      playing.toggle()
    case .microphone, .practice:
      if !suspended, let input = player as? any PracticeInput {
        mic.toggle(input, for: action == .practice ? .timing : .restart)
      }
    case .restart:
      timeline.resume(p.loop ? p.a : p.anchor)
      send(frame: p.loop ? p.a : p.anchor, playing: 1)
    case .rewind:
      frame = p.anchor
      timeline.follow(frame)
      send(frame: frame)
    case .anchor: edit { $0.anchor = frame }
    case .back, .forward:
      seek(timing.adjacentBar(from: frame, forward: action == .forward, in: p))
    case .next, .previous:
      if !p.sections.isEmpty {
        let position = p.loop ? p.a : frame
        let index = p.sections.lastIndex { $0.startFrame <= position } ?? 0
        let count = p.sections.count
        let section = p.sections[(index + (action == .next ? 1 : count-1)) % count]
        practice(section.startFrame, section.endFrame)
        return
      }
      let starts = Array(
        Set([Int64(0)] + p.markers.filter { $0.tier == .section }.map(\.sourceFrame))
      ).sorted()
      let current = p.loop ? p.a : frame
      let a =
        action == .next
        ? (starts.first { $0 > current } ?? starts[0])
        : (starts.last { $0 < current } ?? starts.last!)
      practice(a, starts.first { $0 > a } ?? length)
    case .start:
      edit {
        $0.fixedLoopRange = true
        $0.a = frame
        if !$0.validLoop(frame, $0.b) { $0.b = length }
      }
    case .end:
      if p.validLoop(p.a, frame) {
        edit {
          $0.fixedLoopRange = true
          $0.b = frame
          $0.loop = true
        }
      }
    case .loop: edit { $0.loop.toggle() }
    case .click: edit { $0.metronome.toggle() }
    case .count: edit { $0.countIn = $0.countIn == 0 ? 2 : 0 }
    case .bar, .beat, .section:
      let tier: Marker.Tier = action == .bar ? .bar : (action == .beat ? .beat : .section)
      edit { project in
        let number = project.markers.filter { $0.tier == tier }.count + 1
        project.markers.append(Marker(tier, "\(tier.rawValue.capitalized) \(number)", frame))
        if tier != .section && timing.generatorID == "manual" {
          do {
            try project.useManualTempo(project.bpm, barOne: frame)
            chosen.barOne = true
          } catch let error as GridEditError { message = error.localizedDescription }
          catch { message = "Marker added. Keeping locked barlines." }
        }
      }
      if tier == .beat { tap() }
    case .slower, .faster:
      edit {
        $0.speedRatio = min(
          2, max(0.25, $0.speedRatio + (fine ? 0.01 : 0.05) * (action == .slower ? -1 : 1)))
      }
    case .normal: edit { $0.speedRatio = 1 }
    case .reset:
      edit {
        $0.semitones = 0
        $0.cents = 0
        $0.snap = false
      }
    case .down, .up:
      let d = action == .down ? -1 : 1
      edit {
        if fine {
          $0.snap = false
          $0.cents = min(50, max(-50, $0.cents + Double(d * 5)))
        } else {
          $0.semitones = min(12, max(-12, $0.semitones + d))
        }
      }
    }
  }
}
