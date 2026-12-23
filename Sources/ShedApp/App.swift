import AppKit
import ShedAudio
import ShedCore
import SwiftUI
import UniformTypeIdentifiers

@main @MainActor final class Application: NSObject, NSApplicationDelegate {
  private var spaceMonitor: Any?
  private var undoItem: NSMenuItem?
  private var redoItem: NSMenuItem?
  private var historyItem: NSMenuItem?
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
    // One window per song; tabs would only add Show Tab Bar and Show All Tabs to View.
    NSWindow.allowsAutomaticWindowTabbing = false
    // A held mouse button can put AppKit in a tracking loop that never calls
    // `sendEvent`, so the space bar is also caught here while a button is down.
    NotificationCenter.default.addObserver(
      forName: .scrubValueSpace, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.document.session?.perform(.play) }
    }
    spaceMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      guard NSEvent.pressedMouseButtons != 0, event.keyCode == 49,
        event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
        let window = event.window as? PracticeWindow, let session = window.session
      else { return event }
      if !event.isARepeat { session.perform(event.modifierFlags.contains(.shift) ? .pause : .play) }
      return nil
    }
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
    app.addItem(
      withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: ""
    ).target = self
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
    edit.delegate = self
    undoItem = edit.addItem(withTitle: "Undo", action: #selector(undoEdit), keyEquivalent: "z")
    undoItem?.target = self
    redoItem = edit.addItem(withTitle: "Redo", action: #selector(redoEdit), keyEquivalent: "Z")
    redoItem?.target = self
    let history = edit.addItem(withTitle: "Undo History", action: nil, keyEquivalent: "")
    history.submenu = NSMenu(title: "Undo History")
    history.submenu?.delegate = self
    historyItem = history
    for (title, key, selector) in [
      ("Cut", "x", "cut:"), ("Copy", "c", "copy:"), ("Paste", "v", "paste:"),
      ("Select All", "a", "selectAll:"),
    ] {
      edit.addItem(withTitle: title, action: NSSelectorFromString(selector), keyEquivalent: key)
    }
    // ⌘+ and ⌘− already zoom the waveform in time, so the chart's size takes Option too.
    let view = menu("View")
    let notation = view.addItem(withTitle: "Notation", action: #selector(toggleNotation), keyEquivalent: "n")
    notation.keyEquivalentModifierMask = []
    notation.target = self
    for (title, key, action) in [
      ("Larger Chart", "=", #selector(largerChart)), ("Smaller Chart", "-", #selector(smallerChart)),
      ("Default Chart Size", "0", #selector(defaultChart)),
    ] {
      let item = view.addItem(withTitle: title, action: action, keyEquivalent: key)
      item.keyEquivalentModifierMask = [.command, .option]
      item.target = self
    }
    // Import runs all of these. They are here to run again, for example after
    // changing the tempo.
    let analyze = menu("Analyze")
    for (title, action) in [
      ("Retranscribe Visible Parts", #selector(retranscribe)),
      ("Detect Beats", #selector(detectBeats)),
      ("Analyze Chords & Sections", #selector(analyzeChart)),
      ("Separate Stems", #selector(separateStems)),
    ] {
      analyze.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
    }
    let help = menu("Help")
    let feedback = help.addItem(
      withTitle: "Send Feedback…", action: #selector(sendFeedback), keyEquivalent: "f")
    feedback.keyEquivalentModifierMask = [.command, .shift]
    feedback.target = self
    NSApp.mainMenu = main
    NSApp.helpMenu = help
    youtube.opened = { [weak self] file in
      self?.youtubePanel?.close()
      self?.document.load(file)
    }
    document.makeWindowControllers()
    document.showWindows()
    NSApp.activate(ignoringOtherApps: true)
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
  /// Takes the picture before the sheet exists, so it shows the app and not the form.
  @objc func sendFeedback() {
    let window = document.window
    guard window.attachedSheet == nil else { return }
    let model = FeedbackModel(
      metadata: FeedbackContext.metadata(of: document.session),
      capture: FeedbackCapture.screenshot(of: window), installation: feedbackIdentity.installation,
      transport: FeedbackSender(endpoint: FeedbackContext.endpoint))
    let sheet = NSWindow(contentViewController: NSHostingController(
      rootView: FeedbackView(model: model) { [weak window] in
        if let sheet = window?.attachedSheet { window?.endSheet(sheet) }
      }))
    sheet.styleMask = [.titled]
    window.beginSheet(sheet)
  }
  @objc func checkForUpdates() { Task { await UpdateCheck.run() } }
  @objc func toggleNotation() { document.session?.notationVisible.toggle() }
  @objc func largerChart() { ChartSize.change(by: 1) }
  @objc func smallerChart() { ChartSize.change(by: -1) }
  @objc func defaultChart() { ChartSize.reset() }
  @objc func openFile() { document.choose() }
  @objc func copyProject() { document.session?.save(copy: true) }
  @objc func saveFile() { document.session?.save() }
  @objc func printChart() { if !document.loading { document.session?.printChart() } }
  @objc func editChord() {
    guard !document.loading, let s = document.session else { return }
    s.beginChordEdit(at: s.frame)
  }
  @objc func exportFile() { document.exportSheet() }
  @objc func retranscribe() { analyzable?.retranscribe() }
  @objc func detectBeats() { analyzable?.detectBeats() }
  @objc func analyzeChart() { analyzable?.analyze() }
  @objc func separateStems() { analyzable?.separate() }
  /// The session analysis can start on now.
  private var analyzable: Session? {
    guard !document.loading, let session = document.session, session.job == nil else { return nil }
    return session
  }
  private var activeUndo: UndoManager? {
    if let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
      return editor.undoManager
    }
    guard !document.loading, NSApp.keyWindow === document.window else { return nil }
    return document.session?.undo
  }
  @objc func undoEdit() { activeUndo?.undo() }
  @objc func redoEdit() { activeUndo?.redo() }
  /// A history row undoes up to and including itself (tag 0 and up) or redoes back to it.
  @objc func stepHistory(_ item: NSMenuItem) {
    guard !document.loading, let undo = document.session?.undo else { return }
    if item.tag >= 0 {
      for _ in 0...item.tag where undo.canUndo { undo.undo() }
    } else {
      for _ in 0..<(-item.tag) where undo.canRedo { undo.redo() }
    }
  }
  func application(_ sender: NSApplication, open urls: [URL]) {
    if let url = urls.first { document.load(url) }
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    youtube.cancel()
    let leaving = document.quit()
    Task { sender.reply(toApplicationShouldTerminate: await leaving.value) }
    return .terminateLater
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

final class PracticeWindow: NSWindow {
  weak var session: Session?
  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, let session, !(firstResponder is NSTextView) {
      let mods = event.modifierFlags.intersection([.command, .option, .shift, .control])
      if mods.isEmpty, session.rollVisible, let note = session.noteSelection {
        if event.keyCode == 51 || event.keyCode == 117 {
          if !event.isARepeat { session.replaceNote(note, with: nil) }
          return
        }
        if event.keyCode == 53 { session.noteSelection = nil; return }
      }
      if mods.isEmpty, event.charactersIgnoringModifiers?.lowercased() == "c" {
        if !event.isARepeat { session.chartVisible.toggle() }
        return
      }
      if mods.isEmpty, event.charactersIgnoringModifiers?.lowercased() == "n" {
        if !event.isARepeat { session.notationVisible.toggle() }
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
      let numbers: [UInt16] = [18, 19, 20, 21, 23, 22]
      if let slot = numbers.firstIndex(of: event.keyCode), mods == .command || mods == .option {
        session.perform(mods == .command ? Action.solos[slot] : Action.mutes[slot])
        return
      }
      if mods == [.command, .shift], event.keyCode == 37 {
        if !event.isARepeat { session.perform(.microphone) }
        return
      }
      if mods == [.command, .shift], event.keyCode == 35 {
        if !event.isARepeat { session.perform(.practice) }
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
  private let practice: PracticeLedger
  var session: Session? {
    didSet { preferences.current.session = session }
  }
  /// Opening, closing and quitting happen one at a time, each on the song the
  /// one before left.
  let changes = SongChanges()
  var loading: Bool { changes.busy }
  init(shelf: Shelf, youtube: YouTubeImport, practice: PracticeLedger = .shared) {
    self.shelf = shelf
    self.youtube = youtube
    self.practice = practice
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
        open: { [weak self] url, play, hash in
          self?.load(url, expectedRecordingHash: hash) { if play { $0.perform(.play) } }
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
    guard session != nil else { return true }
    closeWindow()
    return false
  }
  /// Leaves the song, then closes the window.
  @discardableResult func closeWindow() -> Task<Bool, Never> {
    changes.run { [self] in
      guard await leave() else { return false }
      // The app can outlive this window, so drop the views that retain the session.
      window.contentViewController = nil
      window.title = "Shedcraft"
      welcome()
      window.close()
      return true
    }
  }
  /// Leaves the song before the app quits. False keeps it open.
  func quit() -> Task<Bool, Never> {
    changes.run { [self] in
      guard await leave() else { return false }
      // Closing the song saved its practice time, unless another copy was saving.
      practice.save()
      await shelf.settled()
      return true
    }
  }
  /// Writes the song to the library, asks to save if that failed or it is a
  /// project with edits, and closes it. Runs only inside a change.
  private func leave() async -> Bool {
    guard let current = session else { return true }
    guard await current.release() else { return false }
    current.close()
    session = nil
    return true
  }
  func choose() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [
      .audio, .movie, UTType(exportedAs: "org.shedcraft.project", conformingTo: .package),
    ]
    if panel.runModal() == .OK, let url = panel.url { load(url) }
  }
  /// Waits for any song being opened or closed, so its prompts come first.
  func offerRecovery(in folder: URL = RecoverySnapshot.folder) {
    // Finder may send its open event before the first queued task runs.
    // Leave the document available when there is nothing to recover.
    var problems = [ProjectFormatError]()
    let pending = Result {
      try RecoverySnapshot.pending(in: folder) { problems.append($0) }
    }
    shelf.recoveryNotice = problems.isEmpty ? nil : (problems, folder)
    if case .success(let items) = pending, items.isEmpty { return }
    changes.run { [self] in
      do {
        for var item in try pending.get() {
          guard let state = item.state else { continue }
          let prompt = NSAlert()
          prompt.messageText = "Recover edits to “\(state.primarySource.name)”?"
          prompt.informativeText =
            "Open a recovered copy and save it as a new project. The original stays unchanged."
          for title in ["Recover", "Later", "Discard"] { prompt.addButton(withTitle: title) }
          switch prompt.runModal() {
          case .alertFirstButtonReturn:
            await open(item.url, recovery: item, then: { _ in })
            return true
          case .alertThirdButtonReturn: try item.discard()
          default: continue
          }
        }
      } catch { NSAlert(error: error).runModal() }
      return true
    }
  }
  func load(
    _ url: URL, recovery: RecoverySnapshot = RecoverySnapshot(), expectedRecordingHash: String? = nil,
    then opened: @escaping (Session) -> Void = { _ in }
  ) {
    guard !loading else { return }
    changes.run { [self] in
      await open(url, recovery: recovery, expectedRecordingHash: expectedRecordingHash, then: opened)
      return true
    }
  }
  private func open(
    _ url: URL, recovery: RecoverySnapshot, expectedRecordingHash: String? = nil,
    then opened: @escaping (Session) -> Void
  ) async {
    // A recovered copy is temporary, so it is not worth remembering.
    let shelf = recovery.state == nil ? shelf : nil
    window.makeKeyAndOrderFront(nil)
    let previous = session
    window.title = "Opening \(url.lastPathComponent)…"
    window.ignoresMouseEvents = true
    window.session = nil
    if session == nil {
      window.contentView = NSHostingView(rootView: OpeningView(name: url.lastPathComponent))
    }
    defer {
      session?.suspended = false
      window.ignoresMouseEvents = false
      window.session = session
      // Opening failed or was cancelled with nothing to go back to.
      if session == nil { welcome() }
    }
    // Stops the current song and writes its latest state, so a reopen reads it.
    if let previous, !(await previous.release()) {
      window.title = previous.p.primarySource.name + " — Shedcraft"
      return
    }
    await self.shelf.settled()
    do {
      let track: Track
      var openedURL = url
      do {
        track = try await Track.open(url, library: shelf?.library,
          expectedRecordingHash: expectedRecordingHash)
      } catch SourceAccessError.reselect {
        let panel = NSOpenPanel()
        panel.message = "Select the original, unmodified recording."
        panel.allowedContentTypes = [.audio, .movie]
        guard panel.runModal() == .OK, let file = panel.url else {
          window.title = session?.p.primarySource.name ?? "Shedcraft"
          return
        }
        if let expectedRecordingHash {
          openedURL = file
          track = try await Track.open(file, library: shelf?.library,
            expectedRecordingHash: expectedRecordingHash)
        } else {
          track = try await Track.open(url, reselecting: file)
        }
      }
      window.title = "Starting audio…"
      // Keep an empty window movable while macOS starts the audio device.
      window.ignoresMouseEvents = session != nil
      let player = try await Player.open(track)
      let editor = Session(
        live: track, url: openedURL, player: player, recovery: recovery, shelf: shelf)
      if let session { editor.mic.continueTiming(from: session.mic, on: player) }
      session?.close()
      session = editor
      window.contentViewController = practiceWorkspace(editor)
      window.title = track.project.primarySource.name + " — Shedcraft"
      // A recovered copy is temporary, so it is not worth returning to.
      if recovery.state == nil { NSDocumentController.shared.noteNewRecentDocumentURL(openedURL) }
      if recovery.state == nil && track.diskState == nil {
        editor.autoAnalyze(after: editor.estimateTempo())
      } else if shelf != nil && editor.location == nil && track.project.chartOrigin == nil
        && openedURL.pathExtension.lowercased() != "shed" {
        editor.resumeImport()
      }
      opened(editor)
    } catch {
      window.title = previous.map { $0.p.primarySource.name + " — Shedcraft" } ?? "Shedcraft"
      window.ignoresMouseEvents = false
      _ = await NSAlert(error: error).beginSheetModal(for: window)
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
    options.addItems(withTitles: NoteFormat.allCases.map { "Notes · " + $0.rawValue })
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
        session.exportNotes(NoteFormat.allCases[i - noteStart])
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

extension Application: NSMenuDelegate {
  func menuNeedsUpdate(_ menu: NSMenu) {
    let undo = activeUndo
    if menu === historyItem?.submenu {
      rebuildHistory(menu)
    } else {
      undoItem?.title = undo?.canUndo == true ? undo!.undoMenuItemTitle : "Undo"
      redoItem?.title = undo?.canRedo == true ? undo!.redoMenuItemTitle : "Redo"
      historyItem?.isHidden = undo == nil || undo !== document.session?.undo
    }
  }
  private func rebuildHistory(_ menu: NSMenu) {
    menu.removeAllItems()
    guard let log = document.session?.history else { return }
    for (offset, name) in log.past.reversed().prefix(20).enumerated() {
      let item = menu.addItem(withTitle: name, action: #selector(stepHistory), keyEquivalent: "")
      item.target = self
      item.tag = offset
    }
    if !log.past.isEmpty && !log.future.isEmpty { menu.addItem(.separator()) }
    for (offset, name) in log.future.reversed().prefix(20).enumerated() {
      let item = menu.addItem(
        withTitle: "Redo " + name, action: #selector(stepHistory), keyEquivalent: "")
      item.target = self
      item.tag = -(offset + 1)
    }
    if menu.items.isEmpty {
      menu.addItem(withTitle: "No Changes", action: nil, keyEquivalent: "").isEnabled = false
    }
  }
}

extension Application: NSMenuItemValidation {
  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    switch item.action {
    case #selector(undoEdit): activeUndo?.canUndo == true
    case #selector(redoEdit): activeUndo?.canRedo == true
    case #selector(toggleNotation):
      !document.loading && document.session != nil && !(NSApp.keyWindow?.firstResponder is NSTextView)
    case #selector(retranscribe): analyzable?.rollCache.canDetect == true
    case #selector(separateStems):
      analyzable?.canSeparateStems == true
    case #selector(detectBeats), #selector(analyzeChart):
      analyzable != nil
    default: true
    }
  }
}

/// Runs steps that change the open song one after another. A step starts only
/// once every earlier one has finished, and sees the song it left.
@MainActor final class SongChanges {
  private var last: Task<Bool, Never>?
  private var waiting = 0
  var busy: Bool { waiting > 0 }

  @discardableResult func run(_ step: @escaping @MainActor () async -> Bool) -> Task<Bool, Never> {
    let previous = last
    waiting += 1
    let task = Task { @MainActor in
      _ = await previous?.value
      defer { self.waiting -= 1 }
      return await step()
    }
    last = task
    return task
  }
}
