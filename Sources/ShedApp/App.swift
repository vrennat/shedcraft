import AppKit
import ShedAudio
import ShedCore
import SwiftUI
import UniformTypeIdentifiers

@main @MainActor final class Application: NSObject, NSApplicationDelegate {
  static func main() {
    let app = NSApplication.shared
    let delegate = Application()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) { app.run() }
  }
  private let youtube = YouTubeImport()
  lazy var document = PracticeDocument(shelf: Shelf(.standard()), youtube: youtube)
  var preferences: Preferences { document.preferences }
  private var youtubePanel: NSPanel?
  func applicationDidFinishLaunching(_ notification: Notification) {
    let main = NSMenu()
    func menu(_ title: String) -> NSMenu {
      let item = main.addItem(withTitle: title, action: nil, keyEquivalent: "")
      let sub = NSMenu(title: title)
      item.submenu = sub
      return sub
    }
    let app = menu("Shedcraft")
    app.addItem(withTitle: "Settings…", action: #selector(settings), keyEquivalent: ",").target =
      self
    app.addItem(.separator())
    app.addItem(
      withTitle: "Quit Shedcraft", action: #selector(NSApplication.terminate(_:)),
      keyEquivalent: "q")
    let file = menu("File")
    file.addItem(withTitle: "Open…", action: #selector(openFile), keyEquivalent: "o").target = self
    file.addItem(withTitle: "Add from YouTube…", action: #selector(openVideo), keyEquivalent: "y").target = self
    file.addItem(withTitle: "Save Project…", action: #selector(saveFile), keyEquivalent: "s")
      .target = self
    file.addItem(withTitle: "Save a Copy…", action: #selector(copyProject), keyEquivalent: "S")
      .target = self
    file.addItem(withTitle: "Export…", action: #selector(exportFile), keyEquivalent: "e")
      .target = self
    file.addItem(withTitle: "Print Chart…", action: #selector(printChart), keyEquivalent: "p")
      .target = self
    let edit = menu("Edit")
    edit.addItem(withTitle: "Edit Chord", action: #selector(editChord), keyEquivalent: "k")
      .target = self
    edit.addItem(withTitle: "Undo", action: #selector(undoEdit), keyEquivalent: "z").target = self
    edit.addItem(withTitle: "Redo", action: #selector(redoEdit), keyEquivalent: "Z").target = self
    for (title, key, selector) in [
      ("Cut", "x", "cut:"), ("Copy", "c", "copy:"), ("Paste", "v", "paste:"),
      ("Select All", "a", "selectAll:"),
    ] {
      edit.addItem(withTitle: title, action: NSSelectorFromString(selector), keyEquivalent: key)
    }
    // Import runs all of these. They are here to run again, for example after
    // changing the tempo.
    let analyze = menu("Analyze")
    for (title, action) in [
      ("Detect Beats", #selector(detectBeats)),
      ("Analyze Chords & Sections", #selector(analyzeChart)),
      ("Separate Stems", #selector(separateStems)),
    ] {
      analyze.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
    }
    NSApp.mainMenu = main
    youtube.opened = { [weak self] file in
      self?.youtubePanel?.close()
      self?.document.load(file)
    }
    document.makeWindowControllers()
    document.showWindows()
    NSApp.activate(ignoringOtherApps: true)
    preferences.showNotice()
    document.offerRecovery()
  }
  @objc func openVideo() {
    if youtubePanel == nil {
      let panel = NSPanel(contentViewController: NSHostingController(
        rootView: YouTubeImportView(model: youtube)))
      panel.title = "Add from YouTube"
      panel.styleMask = [.titled, .closable]
      panel.isReleasedWhenClosed = false
      panel.hidesOnDeactivate = false
      panel.center()
      youtubePanel = panel
    }
    youtubePanel?.makeKeyAndOrderFront(nil)
  }
  @objc func settings() { preferences.open() }
  @objc func openFile() { document.choose() }
  @objc func copyProject() { document.session?.save(copy: true) }
  @objc func saveFile() { document.session?.save() }
  @objc func printChart() { if !document.loading { document.session?.printChart() } }
  @objc func editChord() {
    guard !document.loading, let s = document.session else { return }
    s.beginChordEdit(at: s.frame)
  }
  @objc func exportFile() { document.exportSheet() }
  @objc func detectBeats() { analyzable?.detectBeats() }
  @objc func analyzeChart() { analyzable?.analyze() }
  @objc func separateStems() { analyzable?.separate() }
  /// The session analysis can start on now.
  private var analyzable: Session? {
    guard !document.loading, let session = document.session, session.job == nil else { return nil }
    return session
  }
  @objc func undoEdit() { if !document.loading { document.session?.undo.undo() } }
  @objc func redoEdit() { if !document.loading { document.session?.undo.redo() } }
  func application(_ sender: NSApplication, open urls: [URL]) {
    if let url = urls.first { document.load(url) }
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    youtube.cancel()
    let session = document.session
    Task {
      // Quit waits for the library, and stays if it failed and saving was cancelled.
      guard await session?.settle() ?? true else {
        sender.reply(toApplicationShouldTerminate: false)
        return
      }
      let pending = session?.job
      session?.close()
      await pending?.value
      await document.shelf.settled()
      sender.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

final class PracticeWindow: NSWindow {
  weak var session: Session?
  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, let session, !(firstResponder is NSTextView) {
      let mods = event.modifierFlags.intersection([.command, .option, .shift, .control])
      if mods.isEmpty, event.charactersIgnoringModifiers?.lowercased() == "c" {
        if !event.isARepeat { session.chartVisible.toggle() }
        return
      }
      if mods.isEmpty, event.charactersIgnoringModifiers?.lowercased() == "p" {
        if !event.isARepeat { session.rollVisible.toggle() }
        return
      }
      let key = event.charactersIgnoringModifiers?.lowercased()
      if mods == .command || mods == [.command, .shift] {
        if key == "=" || key == "+" { session.zoomTime(2); return }
        if key == "-" { session.zoomTime(0.5); return }
      }
      if mods.isEmpty {
        switch key {
        case "e":
          if !event.isARepeat { session.toggleEQ() }
          return
        case "z":
          if !event.isARepeat { session.timeline.fit(session.p.a..<session.p.b) }
          return
        case "x":
          if !event.isARepeat { session.timeline.restore() }
          return
        case "f":
          if !event.isARepeat { session.timeline.toggleFollow(session.frame) }
          return
        default: break
        }
      }
      let numbers: [UInt16] = [18, 19, 20, 21]
      if let slot = numbers.firstIndex(of: event.keyCode), mods == .command || mods == .option {
        session.perform(mods == .command ? Action.solos[slot] : Action.mutes[slot])
        return
      }
      if mods == [.command, .shift], event.keyCode == 37 {
        if !event.isARepeat { session.perform(.microphone) }
        return
      }
      if mods == [.command, .shift], event.keyCode == 2 {
        session.perform(.drumLock)
        return
      }
      if mods == .command, event.keyCode == 28 {
        session.perform(.bassUp)
        return
      }
    }
    if event.type == .keyDown, let session, !(firstResponder is NSTextView),
      event.modifierFlags.intersection([.command, .control]).isEmpty
    {
      let shift = event.modifierFlags.contains(.shift)
      let fine = event.modifierFlags.contains(.option)
      let actions: [UInt16: Action] = [
        49: shift ? .pause : .play, 36: .rewind, 13: .anchor, 33: fine ? .previous : .back,
        30: fine ? .next : .forward, 34: .start, 31: .end, 37: .loop, 27: .slower, 24: .faster,
        29: .normal, 41: .down, 39: .up, 42: .reset, 46: shift ? .section : .bar, 11: .beat,
        40: shift ? .count : .click, 51: .restart,
      ]
      if let action = actions[event.keyCode] {
        session.perform(action, fine: fine)
        return
      }
    }
    super.sendEvent(event)
  }
}

@MainActor final class PracticeDocument: NSDocument, NSWindowDelegate {
  let window = PracticeWindow(
    contentRect: NSRect(x: 0, y: 0, width: 1160, height: 740),
    styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
  let preferences = Preferences()
  let shelf: Shelf
  private let youtube: YouTubeImport
  var session: Session? {
    didSet { preferences.current.session = session }
  }
  var loading = false
  init(shelf: Shelf, youtube: YouTubeImport) {
    self.shelf = shelf
    self.youtube = youtube
    super.init()
  }
  override func makeWindowControllers() {
    window.title = "Shedcraft"
    window.minSize = NSSize(width: 1000, height: 660)
    window.isReleasedWhenClosed = false
    window.delegate = self
    addWindowController(NSWindowController(window: window))
    welcome()
    window.center()
  }
  func welcome() {
    window.contentView = NSHostingView(
      rootView: WelcomeView(
        shelf: shelf, youtube: youtube,
        open: { [weak self] url, play in
          self?.load(url) { if play { $0.perform(.play) } }
        },
        choose: { [weak self] in self?.choose() }))
    Task { await shelf.reload() }
  }
  /// The window names what is open, not the untitled document behind it.
  override var displayName: String! {
    get { window.title }
    set {}
  }
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    guard !loading else { return false }
    guard let current = session else { return true }
    loading = true
    Task {
      guard await current.settle() else {
        loading = false
        return
      }
      let pending = current.job
      current.close()
      await pending?.value
      session = nil
      // The app can outlive this window, so drop the views that retain the session.
      window.contentViewController = nil
      window.title = "Shedcraft"
      welcome()
      loading = false
      window.close()
    }
    return false
  }
  func choose() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [
      .audio, .movie, UTType(exportedAs: "org.shedcraft.project", conformingTo: .package),
    ]
    if panel.runModal() == .OK, let url = panel.url { load(url) }
  }
  private var recoveryDeferred = false
  func offerRecovery() {
    if loading {
      recoveryDeferred = true
      return
    }
    recoveryDeferred = false
    do {
      for var item in try RecoverySnapshot.pending() {
        guard let state = item.state else { continue }
        let prompt = NSAlert()
        prompt.messageText = "Recover edits to “\(state.primarySource.name)”?"
        prompt.informativeText =
          "Open a recovered copy and save it as a new project. The original stays unchanged."
        for title in ["Recover", "Later", "Discard"] { prompt.addButton(withTitle: title) }
        switch prompt.runModal() {
        case .alertFirstButtonReturn:
          load(item.url, recovery: item)
          return
        case .alertThirdButtonReturn: try item.discard()
        default: continue
        }
      }
    } catch { NSAlert(error: error).runModal() }
  }
  func load(
    _ url: URL, recovery: RecoverySnapshot = RecoverySnapshot(),
    then opened: @escaping (Session) -> Void = { _ in }
  ) {
    guard !loading else { return }
    guard let current = session else { return open(url, recovery: recovery, then: opened) }
    loading = true
    Task {
      // The library has the current song before anything reads it.
      let ready = await current.settle()
      loading = false
      if ready { open(url, recovery: recovery, then: opened) }
    }
  }
  private func open(
    _ url: URL, recovery: RecoverySnapshot, then opened: @escaping (Session) -> Void
  ) {
    // A recovered copy is temporary, so it is not worth remembering.
    let shelf = recovery.state == nil ? shelf : nil
    window.makeKeyAndOrderFront(nil)
    loading = true
    session?.job?.cancel()
    session?.suspended = true
    window.title = "Opening \(url.lastPathComponent)…"
    window.ignoresMouseEvents = true
    window.session = nil
    if session == nil {
      window.contentView = NSHostingView(rootView: OpeningView(name: url.lastPathComponent))
    }
    Task {
      defer {
        loading = false
        session?.suspended = false
        window.ignoresMouseEvents = false
        window.session = session
        // Opening failed or was cancelled with nothing to go back to.
        if session == nil { welcome() }
        if recoveryDeferred { offerRecovery() }
      }
      await session?.job?.value
      await self.shelf.settled()
      do {
        let track: Track
        do {
          track = try await Track.open(url, library: shelf?.library)
        } catch SourceAccessError.reselect {
          let panel = NSOpenPanel()
          panel.message = "Select the original recording to restore access to this project."
          panel.allowedContentTypes = [.audio, .movie]
          guard panel.runModal() == .OK, let file = panel.url else {
            window.title = session?.p.primarySource.name ?? "Shedcraft"
            return
          }
          track = try await Track.open(url, reselecting: file)
        }
        window.title = "Starting audio…"
        // Keep an empty window movable while macOS starts the audio device.
        window.ignoresMouseEvents = session != nil
        let player = try await Player.open(track)
        let editor = Session(
          live: track, url: url, player: player, recovery: recovery, shelf: shelf)
        session?.close()
        session = editor
        window.contentViewController = practiceWorkspace(editor)
        window.title = track.project.primarySource.name + " — Shedcraft"
        // A recovered copy is temporary, so it is not worth returning to.
        if recovery.state == nil { NSDocumentController.shared.noteNewRecentDocumentURL(url) }
        if recovery.state == nil && track.diskState == nil {
          editor.autoAnalyze(after: editor.estimateTempo())
        } else if shelf != nil && editor.location == nil && track.project.chartOrigin == nil {
          editor.resumeImport()
        }
        opened(editor)
      } catch {
        window.title = "Shedcraft"
        NSAlert(error: error).runModal()
      }
    }
  }
  func exportSheet() {
    guard !loading, let session, window.attachedSheet == nil else { return }
    let alert = NSAlert()
    alert.messageText = "Export"
    alert.informativeText = session.p.chords.isEmpty
      ? "Analyze chords and sections to enable chart export."
      : "Audio includes playback settings. Charts use the full track and current transposition."
    let options = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 280, height: 30))
    let audio = ["Full track · WAV", "A–B loop · WAV", "Full track · M4A", "A–B loop · M4A"]
    options.addItems(withTitles: audio + ChartFormat.allCases.map { "Chord chart · " + $0.title })
    options.autoenablesItems = false
    for i in audio.count..<options.numberOfItems {
      options.item(at: i)?.isEnabled = !session.p.chords.isEmpty
    }
    let noteStart = options.numberOfItems
    options.addItems(withTitles: ["Notes · raw MIDI", "Notes · beat-quantized MIDI"])
    for i in noteStart..<options.numberOfItems {
      options.item(at: i)?.isEnabled = session.canExportNotes
    }
    options.setAccessibilityLabel("Export format")
    options.selectItem(at: session.p.loop ? 1 : 0)
    alert.accessoryView = options
    alert.addButton(withTitle: "Export…")
    alert.addButton(withTitle: "Cancel")
    alert.beginSheetModal(for: window) { [weak self] response in
      guard response == .alertFirstButtonReturn, self?.session === session,
        !session.suspended else { return }
      let i = options.indexOfSelectedItem
      if i >= noteStart {
        session.exportNotes(snapped: i > noteStart)
      } else if i >= audio.count {
        session.exportChart(ChartFormat.allCases[i - audio.count])
      } else {
        session.export(loop: i % 2 == 1, aac: i >= 2)
      }
    }
  }
}

@MainActor func practiceWorkspace(_ session: Session) -> NSViewController {
  NSHostingController(rootView: Deck(s: session).background(DisplayRefresh(s: session)))
}

extension Application: NSMenuItemValidation {
  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    switch item.action {
    case #selector(detectBeats), #selector(analyzeChart), #selector(separateStems):
      analyzable != nil
    default: true
    }
  }
}
