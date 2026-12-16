import AppKit
import ShedCore
import SwiftUI

struct SectionMove: Equatable {
  let id: UUID
  let frame: SourceFrame
}

extension Session {
  /// Split at the playhead, including in a song that has never been analyzed.
  func splitAtPlayhead() {
    let at = frame
    edit { $0.splitAtPlayhead(at) }
  }
}

struct SectionStrip: View {
  let s: Session
  let sections: [SongSection]
  let song: TimeWindow
  let selected: ClosedRange<Int64>?
  @State private var moving: SectionMove?
  @State private var renaming: SongSection?

  private var preview: [SongSection] {
    guard let moving, let i = sections.firstIndex(where: { $0.id == moving.id }), i > 0 else {
      return sections
    }
    var shown = sections
    shown[i - 1].endFrame = moving.frame
    shown[i].startFrame = moving.frame
    return shown
  }

  var body: some View {
    GeometryReader { geo in
      let width = geo.size.width
      ZStack(alignment: .leading) {
        ForEach(preview) { section in
          let x = song.x(section.startFrame, width)
          let span = max(0, song.x(section.endFrame, width) - x - 1)
          sectionButton(section, width: span).offset(x: x)
        }
        if let moving {
          let x = song.x(moving.frame, width)
          Rectangle().fill(Color.signal).frame(width: 2, height: 20).offset(x: x - 1)
          Text(cutLabel(moving.frame))
            .font(.caption.monospacedDigit().bold()).foregroundStyle(Color.black)
            .frame(width: 76, height: 18).background(Color.signal, in: .rect(cornerRadius: 4))
            .offset(x: x + 80 <= width ? x + 3 : x - 79)
        }
      }
      .frame(width: width, alignment: .leading)
      .overlay { TimeNeedle(s: s, page: song) }
      .overlay {
        SectionInput(s: s, sections: sections, moving: $moving, rename: { renaming = $0 })
      }
    }
    .frame(height: 20)
    .popover(item: $renaming) { original in
      SectionRename(s: s, original: original, name: original.label)
    }
  }

  private func cutLabel(_ frame: Int64) -> String {
    if let i = s.timing.index(at: frame) {
      let beat = s.timing.beats[i]
      if beat.sourceFrame == frame && beat.isDownbeat { return "Bar \(beat.barNumber)" }
    }
    return clockTime(frame, rate: s.rate)
  }

  private func sectionButton(_ section: SongSection, width: CGFloat) -> some View {
    let tint = Color.section(section, in: sections)
    let active = sections.first { $0.id == section.id }.map {
      selected == $0.startFrame...$0.endFrame
    } ?? false
    return Button {
      s.practice(section.startFrame, section.endFrame)
    } label: {
      Text(section.label).font(.caption.bold()).lineLimit(1)
        .minimumScaleFactor(0.72).allowsTightening(true)
        .foregroundStyle(tint).frame(width: width, height: 20)
        .background(tint.opacity(0.14))
        .overlay(alignment: .leading) {
          if section.startFrame > 0 && width > 8 {
            Capsule().fill(tint.opacity(0.6)).frame(width: 2, height: 10).padding(.leading, 1)
          }
        }
        .overlay(alignment: .bottom) {
          if active { Rectangle().fill(Color.signal).frame(height: 2.5) }
        }
        .clipped().contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .tip(section.label, "Click to loop. Drag a divider to a bar, or Option-drag freely. Right-click to edit.")
    .accessibilityAction(named: "Rename") { renaming = section }
  }
}

private struct SectionRename: View {
  let s: Session
  let original: SongSection
  @State var name: String
  @FocusState private var focused: Bool
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    HStack {
      TextField("Section name", text: $name).frame(width: 175)
        .focused($focused).onAppear { focused = true }
        .onSubmit { save() }.onExitCommand { dismiss() }
      Button("Rename") { save() }.disabled(trimmed.isEmpty)
    }.padding(12)
  }
  private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
  private func save() {
    guard !trimmed.isEmpty else { return }
    s.renameSection(original, to: trimmed)
    dismiss()
  }
}

/// Keep hit testing in song coordinates even while the two buttons change size.
private struct SectionInput: NSViewRepresentable {
  let s: Session
  let sections: [SongSection]
  @Binding var moving: SectionMove?
  let rename: (SongSection) -> Void

  func makeNSView(context: Context) -> SectionInputView { SectionInputView(s) }
  func updateNSView(_ view: SectionInputView, context: Context) {
    view.preview = { moving = $0 }
    view.rename = rename
    view.window?.invalidateCursorRects(for: view)
  }
}

final class SectionInputView: NSView {
  private weak var s: Session?
  var preview: (SectionMove?) -> Void = { _ in }
  var rename: (SongSection) -> Void = { _ in }
  private var drag: (section: SongSection, origin: CGFloat, initial: [SongSection])?
  private var moved = false

  init(_ s: Session) {
    self.s = s
    super.init(frame: .zero)
    setAccessibilityElement(false)
  }
  required init?(coder: NSCoder) { nil }

  private func x(_ event: NSEvent) -> CGFloat { convert(event.locationInWindow, from: nil).x }

  override func resetCursorRects() {
    guard let s else { return }
    for section in s.timelineSections.dropFirst() {
      let x = s.timeline.song.x(section.startFrame, bounds.width)
      addCursorRect(CGRect(x: x - 5, y: 0, width: 10, height: bounds.height), cursor: .resizeLeftRight)
    }
  }

  override func mouseDown(with event: NSEvent) {
    guard let s, !s.suspended else { return }
    window?.makeFirstResponder(nil)
    let at = x(event)
    let sections = s.timelineSections
    let page = s.timeline.song
    func distance(_ section: SongSection) -> CGFloat {
      abs(page.x(section.startFrame, bounds.width) - at)
    }
    let nearest = sections.dropFirst().min { distance($0) < distance($1) }
    let target = page.position(at, bounds.width)
    guard let section = sections.last(where: { $0.startFrame <= target }) else { return }
    moved = false
    if let nearest, distance(nearest) <= 5 {
      drag = (nearest, at, sections)
    } else {
      drag = nil
    }
    click = section
  }

  private var click: SongSection?
  private func proposed(_ event: NSEvent) -> SectionMove? {
    guard let s, let drag, s.timelineSections == drag.initial else { return nil }
    let dx = x(event) - drag.origin
    guard moved || abs(dx) >= 2 else { return nil }
    moved = true
    let page = s.timeline.song
    let at = page.position(page.x(drag.section.startFrame, bounds.width) + dx, bounds.width)
    guard let cut = s.p.sectionCut(id: drag.section.id, near: at, splitting: false,
      snap: !event.modifierFlags.contains(.option)) else { return nil }
    return SectionMove(id: drag.section.id, frame: cut)
  }

  override func mouseDragged(with event: NSEvent) {
    if drag != nil { preview(proposed(event)) }
    else if !bounds.contains(convert(event.locationInWindow, from: nil)) { click = nil }
  }

  override func mouseUp(with event: NSEvent) {
    defer { cancelOperation(nil) }
    guard let s else { return }
    if let move = proposed(event) {
      s.edit { $0.moveSectionStart(id: move.id, to: move.frame) }
    } else if !moved, let click, s.timelineSections.contains(click) {
      s.practice(click.startFrame, click.endFrame)
    }
  }

  override func cancelOperation(_ sender: Any?) {
    drag = nil
    click = nil
    preview(nil)
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    guard let s else { return nil }
    let at = s.timeline.song.position(x(event), bounds.width)
    let parts = s.timelineSections
    guard let index = parts.lastIndex(where: { $0.startFrame <= at }) else { return nil }
    let part = parts[index]
    let menu = NSMenu()
    menu.autoenablesItems = false
    // Resolve the cut when the menu opens. Playback may continue while it is open.
    func item(_ title: String, enabled: Bool = true, action: @escaping (Session) -> Void) {
      let entry = SectionMenuItem(title: title) { [weak s] in
        guard let s, !s.suspended, parts == s.timelineSections else { return }
        action(s)
      }
      entry.isEnabled = enabled
      menu.addItem(entry)
    }
    item("Rename…") { [weak self] _ in self?.rename(part) }
    let snapped = !event.modifierFlags.contains(.option)
    let cut = s.p.sectionCut(id: part.id, near: at, splitting: true, snap: snapped)
    let title = cut.map { "Split at " + clockTime($0, rate: s.rate) } ?? "Split Here"
    item(title, enabled: cut != nil) { session in
      if let cut { session.edit { $0.splitSection(id: part.id, at: cut) } }
    }
    menu.addItem(.separator())
    item("Merge with Previous", enabled: index > 0) { session in
      session.edit { $0.mergeSection(id: part.id, withNext: false) }
    }
    item("Merge with Next", enabled: index + 1 < parts.count) { session in
      session.edit { $0.mergeSection(id: part.id, withNext: true) }
    }
    item("Delete Section", enabled: parts.count > 1) { session in
      session.edit { $0.deleteSection(id: part.id) }
    }
    return menu
  }
}

private final class SectionMenuItem: NSMenuItem {
  private let run: () -> Void
  init(title: String, run: @escaping () -> Void) {
    self.run = run
    super.init(title: title, action: #selector(performEdit), keyEquivalent: "")
    target = self
  }
  required init(coder: NSCoder) {
    run = {}
    super.init(coder: coder)
  }
  @objc private func performEdit() { run() }
}
