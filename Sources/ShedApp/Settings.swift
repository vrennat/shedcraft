import ShedCore
import SwiftUI

@MainActor let diagnostics = Diagnostics()
@MainActor final class Preferences {
  private lazy var window: NSWindow = {
    let panel = NSWindow(contentViewController: NSHostingController(rootView: PrivacySettings()))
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

struct PrivacySettings: View {
  @AppStorage("stretchEngine") private var engine = StretchEngine.signalsmith
  @State private var enabled = diagnostics.enabled
  @State private var id = diagnostics.installation
  @State private var showPending = false
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      EnginePicker(label: "Engine for new recordings", selection: $engine)
      Divider()
      Text("Development diagnostics").font(.title2.bold())
      Toggle("Allow development telemetry", isOn: $enabled)
        .onChange(of: enabled) { diagnostics.enabled = enabled }
      Text(
        "This build has no telemetry sender. Turning this off stops diagnostics and discards pending payloads."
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
