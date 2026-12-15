import ShedCore
import SwiftUI

@MainActor let feedbackIdentity = FeedbackIdentity()
@MainActor @Observable final class CurrentRecording {
  weak var session: Session?
}

@MainActor final class Preferences {
  let current = CurrentRecording()
  private lazy var window: NSWindow = {
    let panel = NSWindow(
      contentViewController: NSHostingController(rootView: SettingsView(current: current)))
    panel.title = "Shedcraft Settings"
    panel.isReleasedWhenClosed = false
    panel.center()
    return panel
  }()
  func open() { window.makeKeyAndOrderFront(nil) }
}

struct SettingsView: View {
  let current: CurrentRecording
  @State private var id = feedbackIdentity.installation
  private func midi(_ s: Session) -> some View {
    HStack {
      Menu("MIDI learn…") {
        ForEach(Action.allCases, id: \.self) { action in
          Button(action.rawValue) { s.learning = action }
        }
      }.fixedSize().tip("MIDI learn", "Choose an action, then press a MIDI note or pedal.")
      if let action = s.learning {
        Text("Play a note or CC for \(action.rawValue).").fixedSize(
          horizontal: false, vertical: true)
        Button("Cancel") { s.learning = nil }
      }
    }.onDisappear { s.learning = nil }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      if let s = current.session {
        midi(s)
      } else {
        Text("Open a recording to learn MIDI controls.").foregroundStyle(.secondary)
      }
      Divider()
      Text("Feedback ID").font(.headline)
      Text(id.uuidString).font(.system(.body, design: .monospaced)).textSelection(.enabled)
      Button("Reset Feedback ID") {
        feedbackIdentity.rotate()
        id = feedbackIdentity.installation
      }
    }.padding(24).frame(width: 430)
  }
}
