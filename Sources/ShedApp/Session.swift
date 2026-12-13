import AppKit
import Observation
import ShedAudio
import ShedCore
import SwiftUI
import UniformTypeIdentifiers

enum Action: String, CaseIterable {
  case soloDrums = "Solo drums"
  case soloBass = "Solo bass"
  case soloVocals = "Solo vocals"
  case soloOther = "Solo other"
  case muteDrums = "Mute drums"
  case muteBass = "Mute bass"
  case muteVocals = "Mute vocals"
  case muteOther = "Mute other"
  case drumLock = "Drum pitch lock"
  case bassUp = "Bass +8va"
  static let solos: [Action] = [.soloDrums, .soloBass, .soloVocals, .soloOther]
  static let mutes: [Action] = [.muteDrums, .muteBass, .muteVocals, .muteOther]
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

@MainActor @Observable final class Session {
  let track: Track
  let player: Player
  let undo = UndoManager()
  var assets: [UUID: StemAsset]
  var job: Task<Void, Never>?
  var phase = ""
  var stemMessage = ""
  var fraction = 0.0
  var p: Project
  var saved: Project
  var location: URL?
  var frame: Int64
  var playing = false
  var tone = false
  var speed: Double
  var count = 0
  var zoom = 4.0
  var loopName = ""
  var suspended = false
  var learning: Action?
  var message = ""
  var tempo = TapTempo()
  @ObservationIgnored private var autosave: Task<Void, Never>?
  @ObservationIgnored private var pedals: Pedals?
  @ObservationIgnored private var timer: Timer?
  var rate: Double { p.primarySource.sampleRate }
  var length: Int64 { p.primarySource.frameCount }
  var beatLength: Double { rate * 60 / p.bpm }
  var dirty: Bool { p != saved }

  init(_ track: Track, url: URL) throws {
    self.track = track
    player = try Player(track)
    assets = track.assets
    var project = track.project
    if track.diskState == nil, let value = UserDefaults.standard.string(forKey: "stretchEngine"),
      let engine = StretchEngine(rawValue: value)
    {
      project.engine = engine
    }
    p = project
    saved = track.diskState ?? project
    frame = track.project.anchor
    speed = track.project.speedRatio
    if url.pathExtension.lowercased() == "shed" { location = url }
    send(frame: frame)
    do {
      pedals = try Pedals { [weak self] pedal in Task { @MainActor in self?.receive(pedal) } }
    } catch { message = "MIDI unavailable" }
    timer = Timer.scheduledTimer(withTimeInterval: 1 / 60, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, let pos = self.player.poll() else { return }
        if self.player.renderFailed { self.stemMessage = "Render failed. Try another engine." }
        self.frame = pos.frame
        self.playing = pos.playing
        self.speed = pos.speed
        self.count = pos.count
      }
    }
  }
  func close() {
    suspended = true
    if let sheet = NSApp.windows.first(where: { $0.isSheet && $0.sheetParent is PracticeWindow }),
      phase == "Checking model" { sheet.sheetParent?.endSheet(sheet, returnCode: .cancel) }
    job?.cancel()
    assets.removeAll()
    timer?.invalidate()
    autosave?.cancel()
    pedals = nil
    undo.removeAllActions()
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
  func send(frame: Int64 = -1, playing: Int32 = -1) {
    if !player.send(monitor, audio: audio, tone: tone, frame: frame, playing: playing) {
      stemMessage = "Could not start \(p.engine.rawValue). Try another engine."
    }
  }
  func binding<T>(_ key: WritableKeyPath<Project, T>) -> Binding<T> {
    Binding(get: { self.p[keyPath: key] }, set: { value in self.edit { $0[keyPath: key] = value } })
  }
  func edit(_ change: (inout Project) -> Void) {
    guard !suspended else { return }
    let old = p
    var next = p
    change(&next)
    guard old != next, (try? next.validate()) != nil else { return }
    if old.engine != next.engine {
      var candidate = next
      if missingStems { candidate.stems = [] }
      guard player.send(candidate, audio: audio, tone: tone) else {
        stemMessage = "\(next.engine.rawValue) unavailable. Keeping \(old.engine.rawValue)."
        return
      }
      stemMessage = ""
    }
    undo.registerUndo(withTarget: self) { target in
      MainActor.assumeIsolated { target.edit { $0 = old } }
    }
    p = next
    if old.engine == next.engine { send() }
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
      try track.save(p, to: url, replacing: copy || location == nil ? nil : saved, assets: assets)
      autosave?.cancel()
      saved = p
      location = url
      message = "Saved \(url.lastPathComponent)"
      return true
    } catch {
      NSAlert(error: error).runModal()
      return false
    }
  }
  func confirmClose() -> Bool {
    if !dirty { return true }
    if location != nil && save() { return true }
    let alert = NSAlert()
    alert.messageText = "Save this practice project?"
    alert.informativeText = "Keep your loops, markers and playback settings in a .shed file."
    if location != nil {
      alert.informativeText =
        "The original could not be updated. Keep your edits in a new project or discard them."
    }
    for title in [location == nil ? "Save…" : "Save a Copy…", "Discard", "Cancel"] {
      alert.addButton(withTitle: title)
    }
    switch alert.runModal() {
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
        diagnostics.use(.export)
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
    send(frame: k)
  }
  func select(_ a: Int64, _ b: Int64) {
    diagnostics.use(.loop)
    guard a >= 0, b <= length, b > a else { return }
    edit {
      $0.a = a
      $0.b = b
      $0.loop = true
      $0.anchor = a
    }
    frame = a
    send(frame: a)
  }
  func tap() {
    if let bpm = tempo.tap(at: ProcessInfo.processInfo.systemUptime) {
      edit {
        $0.bpm = bpm
        $0.grid = frame
      }
    }
  }
  func perform(_ action: Action, fine: Bool = false) {
    switch action {
    case .soloDrums, .soloBass, .soloVocals, .soloOther:
      change(StemKind.allCases[Action.solos.firstIndex(of: action)!]) { $0.isSoloed.toggle() }
    case .muteDrums, .muteBass, .muteVocals, .muteOther:
      change(StemKind.allCases[Action.mutes.firstIndex(of: action)!]) { $0.isMuted.toggle() }
    case .drumLock: change(.drums) { $0.followsGlobalPitch.toggle() }
    case .bassUp: change(.bass) { $0.octaveUpMonitor.toggle() }
    case .play, .pause:
      diagnostics.use(.playback)
      if playing {
        send(frame: action == .play ? p.anchor : frame, playing: 0)
      } else {
        send(frame: frame, playing: 1)
      }
      playing.toggle()
    case .restart: send(frame: p.loop ? p.a : p.anchor, playing: 1)
    case .rewind: send(frame: p.anchor)
    case .anchor: edit { $0.anchor = frame }
    case .back, .forward:
      seek(frame + Int64((beatLength * 4).rounded()) * (action == .back ? -1 : 1))
    case .next, .previous:
      let starts = Array(
        Set([Int64(0)] + p.markers.filter { $0.tier == .section }.map(\.sourceFrame))
      ).sorted()
      let current = p.loop ? p.a : frame
      let a =
        action == .next
        ? (starts.first { $0 > current } ?? starts[0])
        : (starts.last { $0 < current } ?? starts.last!)
      select(a, starts.first { $0 > a } ?? length)
    case .start:
      edit {
        $0.a = frame
        if $0.b <= frame { $0.b = length }
      }
    case .end:
      if frame > p.a {
        edit {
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
        if tier != .section { project.grid = frame }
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
