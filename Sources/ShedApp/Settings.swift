import ShedCore
import SwiftUI

@MainActor let diagnostics = Diagnostics()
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
  func showNotice() {
    guard !UserDefaults.standard.bool(forKey: "diagnostics.notice") else { return }
    let alert = NSAlert()
    alert.messageText = "Development diagnostics"
    alert.informativeText =
      "Diagnostics are enabled by default during development. This build sends nothing. Future development builds may share crashes, performance, feature counts and device details under a random install ID. Audio, titles, paths, links, microphone data and marker content stay private. Change this anytime in Settings."
    alert.addButton(withTitle: "Continue")
    alert.addButton(withTitle: "Turn Off")
    if alert.runModal() == .alertSecondButtonReturn { diagnostics.enabled = false }
    UserDefaults.standard.set(true, forKey: "diagnostics.notice")
  }
}

struct SettingsView: View {
  let current: CurrentRecording
  @AppStorage("stretchEngine") private var engine = StretchEngine.signalsmith
  @State private var enabled = diagnostics.enabled
  @State private var id = diagnostics.installation
  @State private var showPending = false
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
      EnginePicker(label: "Engine for new recordings", selection: $engine)
      if let s = current.session {
        EnginePicker(label: "Engine for this recording", selection: s.binding(\.engine))
          .disabled(s.suspended)
        midi(s)
      } else {
        Text("Open a recording to learn MIDI controls.").foregroundStyle(.secondary)
      }
      Divider()
      Text("Development diagnostics").font(.title2.bold())
      Toggle("Allow development telemetry", isOn: $enabled)
        .onChange(of: enabled) { diagnostics.enabled = enabled }
      Text(
        "Diagnostics stay on this Mac for now and nothing is sent. Turning this off stops them and discards what is pending."
      ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      Text("Install ID").font(.headline)
      Text(id.uuidString).font(.system(.body, design: .monospaced)).textSelection(.enabled)
      HStack {
        Button("Rotate ID") {
          diagnostics.rotate()
          id = diagnostics.installation
        }
        Button("View pending telemetry") { showPending = true }
      }
    }.padding(24).frame(width: 430).sheet(isPresented: $showPending) {
      VStack(alignment: .leading, spacing: 18) {
        Text("Pending telemetry").font(.headline)
        if diagnostics.pending.isEmpty {
          Text("No pending payloads.")
        } else {
          ScrollView {
            ForEach(diagnostics.pending.indices, id: \.self) { i in
              Text(String(decoding: diagnostics.pending[i], as: UTF8.self)).textSelection(.enabled)
            }
          }
        }
        Button("Done") { showPending = false }.keyboardShortcut(.defaultAction)
      }.padding(24).frame(width: 360)
    }
  }
}
