import AppKit
import SwiftUI
import Testing
import ShedCore
@testable import ShedAudio
@testable import ShedApp

@MainActor
struct SectionControlsTests {
  private func session(_ dir: URL, player: any Transport = SilentTransport()) async throws -> Session {
    let file = dir.appending(path: "take.wav")
    try fixture(10).write(file)
    let s = Session(try await Track.open(file), url: file, player: player,
                    recovery: RecoverySnapshot(in: dir))
    s.undo.groupsByEvent = false
    s.p.sections = [
      SongSection(startFrame: 0, endFrame: 96000, label: "Intro"),
      SongSection(startFrame: 96000, endFrame: 288000, label: "Verse"),
      SongSection(startFrame: 288000, endFrame: 480000, label: "Chorus"),
    ]
    return s
  }

  private func step(_ s: Session, _ body: () throws -> Void) rethrows {
    s.undo.beginUndoGrouping()
    defer { s.undo.endUndoGrouping() }
    try body()
  }

  @Test func independentRangeOnUndo() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let s = try await session(dir)
    defer { s.close() }
    s.select(96000, 192000)
    let before = s.p
    let verse = before.sections[1].id
    step(s) { s.edit { $0.splitSection(id: verse, at: 192000) } }
    #expect(s.p.b == 192000)
    s.undo.undo()
    #expect(s.p.b == 192000)
    #expect(s.p.sections == before.sections)
    s.undo.redo()
    #expect(s.p.b == 192000)
  }

  @Test func freshIDsRetainSameSectionLoops() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let s = try await session(dir)
    defer { s.close() }
    s.practice(96000, 288000)
    s.p.savedLoops = [SavedLoop("Verse", 96000, 288000)]
    let initial = s.p
    step(s) {
      s.edit(arriving: true) { p in
        for i in p.sections.indices { p.sections[i].id = UUID() }
        p.followSectionLoops(from: initial)
      }
    }
    #expect(s.p.savedLoops == initial.savedLoops && s.p.fixedLoopRange == nil)
    s.undo.undo()
    step(s) { s.edit { $0.moveSectionStart(id: initial.sections[1].id, to: 115200) } }
    #expect(s.p.a == 115200 && s.p.savedLoops[0].a == 115200)
  }

  @Test func freshAnalysisKeepsIndependentRangeOnRedo() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let s = try await session(dir)
    defer { s.close() }
    s.select(96000, 288000)
    step(s) {
      s.edit(arriving: true) {
        $0.sections = [SongSection(startFrame: 0, endFrame: 480000, label: "Song")]
      }
    }
    s.undo.undo()
    s.undo.redo()
    #expect(s.p.a == 96000 && s.p.b == 288000)
  }

  @Test func stripEditing() async throws {
    _ = NSApplication.shared
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let s = try await session(dir)
    defer { s.close() }
    let rect = NSRect(x: 0, y: 0, width: 1000, height: 20)
    let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let view = SectionInputView(s)
    window.contentView = view
    var preview: SectionMove?
    view.preview = { preview = $0 }
    func mouse(_ kind: NSEvent.EventType, _ x: CGFloat, _ mods: NSEvent.ModifierFlags = []) throws -> NSEvent {
      try #require(NSEvent.mouseEvent(with: kind, location: NSPoint(x: x, y: 10),
        modifierFlags: mods, timestamp: 0, windowNumber: window.windowNumber,
        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    }
    view.mouseDown(with: try mouse(.leftMouseDown, 340))
    view.mouseUp(with: try mouse(.leftMouseUp, 340))
    #expect(s.p.loop && s.p.a == 96000 && s.p.b == 288000)
    s.p.savedLoops = [SavedLoop("My verse", 96000, 288000), SavedLoop("Pickup", 48000, 97000)]
    let earlier = s.p
    try step(s) {
      view.mouseDown(with: try mouse(.leftMouseDown, 201))
      view.mouseDragged(with: try mouse(.leftMouseDragged, 360))
      #expect(preview?.frame == 192000 && s.p.sections == earlier.sections)
      view.mouseUp(with: try mouse(.leftMouseUp, 360))
    }
    #expect(preview == nil && s.p.a == 192000 && s.frame == 192000)
    #expect(s.chart.project.sections == s.p.sections)
    #expect(s.p.savedLoops[0].a == 192000 && s.p.savedLoops[1] == earlier.savedLoops[1])
    s.undo.undo()
    #expect(s.p == earlier && s.frame == earlier.a && !s.undo.canUndo)
    try step(s) {
      view.mouseDown(with: try mouse(.leftMouseDown, 200))
      view.mouseDragged(with: try mouse(.leftMouseDragged, 236, .option))
      view.mouseUp(with: try mouse(.leftMouseUp, 236, .option))
    }
    #expect(s.p.a == 113280)
    let menu = try #require(view.menu(for: try mouse(.rightMouseDown, 393)))
    let split = try #require(menu.items.first { $0.title.hasPrefix("Split") })
    s.frame = 460000
    step(s) { menu.performActionForItem(at: menu.index(of: split)) }
    #expect(s.p.sections.count == 4 && s.p.b == 192000)
    let newMenu = try #require(view.menu(for: try mouse(.rightMouseDown, 465)))
    step(s) { newMenu.performActionForItem(at: newMenu.indexOfItem(withTitle: "Delete Section")) }
    #expect(s.p.sections.count == 3 && s.p.b == 288000)
    s.undo.undo()
    #expect(s.p.sections.count == 4 && s.p.b == 192000)
    s.select(320000, 384000)
    s.undo.redo()
    #expect(s.p.a == 320000 && s.p.b == 384000)
    #expect(!window.isVisible)
  }

  @Test func firstCutLeavesWholeSongLoopAlone() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let s = try await session(dir)
    defer { s.close() }
    s.p.sections = []
    s.select(0, s.length)
    s.p.savedLoops = [SavedLoop("Full", 0, s.length)]
    s.frame = 192000
    step(s) { s.splitAtPlayhead() }
    #expect(s.p.b == s.length && s.p.savedLoops[0].b == s.length)
    s.undo.undo()
    #expect(s.p.b == s.length && s.p.savedLoops[0].b == s.length)
    s.undo.redo()
    #expect(s.p.b == s.length && s.p.savedLoops[0].b == s.length)
  }

  @Test func redoReattachesClickedSectionOnly() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let s = try await session(dir)
    defer { s.close() }
    s.p.sections = []
    s.frame = 192000
    step(s) { s.splitAtPlayhead() }
    s.practice(0, 192000)
    s.undo.undo()
    s.undo.redo()
    let second = s.p.sections[1].id
    step(s) { s.edit { $0.moveSectionStart(id: second, to: 240000) } }
    #expect(s.p.b == 240000)
    s.undo.undo()
    s.undo.undo()
    s.select(0, 192000)
    s.undo.redo()
    step(s) { s.edit { $0.moveSectionStart(id: second, to: 240000) } }
    #expect(s.p.b == 192000)
  }

  @Test func customRangeSurvivesCoincidentSplitThenDrag() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let s = try await session(dir)
    defer { s.close() }
    s.select(96000, 192000)
    s.p.savedLoops = [SavedLoop("Riff", 96000, 192000)]
    s.frame = 192000
    step(s) { s.splitAtPlayhead() }
    let copy = dir.appending(path: "riff.shed")
    try PackageStore.save(s.p, to: copy)
    s.p = try PackageStore.read(copy)
    let newID = s.p.sections[2].id
    step(s) { s.edit { $0.moveSectionStart(id: newID, to: 240000) } }
    #expect(s.p.b == 192000 && s.p.savedLoops[0].b == 192000)
    s.undo.undo()
    s.practice(96000, 192000)
    step(s) { s.edit { $0.moveSectionStart(id: newID, to: 237000) } }
    #expect(s.p.b == 237000 && s.p.savedLoops[0].b == 192000)
  }

  @Test func firstCutWithoutAnalysis() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let s = try await session(dir)
    defer { s.close() }
    s.p.sections = []
    s.frame = 0
    s.splitAtPlayhead()
    #expect(s.p.sections.isEmpty && !s.undo.canUndo)
    s.frame = 142097
    step(s) { s.splitAtPlayhead() }
    #expect(s.p.sections.count == 2 && s.p.sections.first?.endFrame == 142097)
    s.undo.undo()
    #expect(s.p.sections.isEmpty)
  }
}
