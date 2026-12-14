import AVFoundation
import ShedAudio
import ShedCore
import SwiftUI

protocol PracticeInput: AnyObject {
  var inputRunning: Bool { get }
  func startInput() throws -> Bool
  func stopInput()
}
extension Player: PracticeInput {}

@MainActor @Observable final class MicControl {
  private weak var input: (any PracticeInput)?
  private(set) var pending: Task<Void, Never>?
  var enabled: Bool { input != nil || pending != nil }
  var bluetooth = false
  var armed = false
  var signalPresent = false
  var message = ""

  func stop() {
    pending?.cancel()
    pending = nil
    input?.stopInput()
    input = nil
    bluetooth = false
    armed = false
    signalPresent = false
    message = ""
  }
  func checkInput() {
    if let input, !input.inputRunning {
      stop()
      message = "Input changed. Check Sound settings and enable the mic again."
    }
  }
  func toggle(
    _ device: any PracticeInput,
    permission: @escaping @MainActor () async -> Bool = {
      await AVCaptureDevice.requestAccess(for: .audio)
    }
  ) {
    if enabled {
      stop()
      return
    }
    message = "Requesting microphone access…"
    pending = Task { [weak self, weak device] in
      let allowed = await permission()
      guard !Task.isCancelled, let self else { return }
      pending = nil
      guard allowed else {
        message = "Allow Shedcraft in System Settings → Privacy & Security → Microphone."
        return
      }
      guard let device else { return }
      do {
        bluetooth = try device.startInput()
        input = device
        message = ""
      } catch {
        message = "Could not start raw input. Check Sound settings and try again."
      }
    }
  }
}

struct PracticeControls: View {
  let s: Session
  @State private var open = false
  private func setting<T>(_ key: WritableKeyPath<PracticeConfig, T>) -> Binding<T> {
    Binding(
      get: { s.p.resolvedPractice[keyPath: key] },
      set: { value in
        s.edit { project in
          var config = project.resolvedPractice
          config[keyPath: key] = value
          project.practice = config
        }
      })
  }
  var body: some View {
    HStack(spacing: 2) {
      MicToggle(s: s)
      Button {
        open.toggle()
      } label: {
        Image(
          systemName: s.mic.bluetooth || !s.mic.message.isEmpty
            ? "exclamationmark.triangle.fill" : "chevron.down"
        )
        .foregroundStyle(s.mic.bluetooth || !s.mic.message.isEmpty ? Color.cue : .ink)
      }.accessibilityLabel("Mic Auto-Restart settings")
        .tip(
          "Mic Auto-Restart",
          s.mic.message.isEmpty
            ? "Set the target, dropout and restart count-in." : s.mic.message
        )
        .popover(isPresented: $open) {
          VStack(alignment: .leading, spacing: 12) {
            Text("Mic Auto-Restart").font(.headline)
            MicNotice(mic: s.mic)
            details
          }.padding(16).frame(width: 280)
        }
    }
  }

  @ViewBuilder private var details: some View {
    let mic = s.mic
    let config = s.p.resolvedPractice
    if mic.enabled && mic.message.isEmpty {
      if !s.p.loop || !s.playing {
        Text("Play a loop to listen for notes.")
      } else {
        Text(mic.armed ? "Armed" : "Listening for two notes…")
      }
    }
    Text("Use headphones or direct input.").font(.callout).foregroundStyle(.secondary)
    if !s.p.stems.isEmpty && !s.missingStems {
      Picker("Target", selection: setting(\.target)) {
        Text("Whole loop").tag(StemKind?.none)
        ForEach(s.p.stems) { stem in
          Text(stem.kind.rawValue.capitalized).tag(Optional(stem.kind))
        }
      }
    } else {
      Text("Target · Whole loop").foregroundStyle(.secondary)
    }
    LabeledContent("Dropout") {
      ScrubValue.linear(
        "Dropout", String(format: "%.1f beats", config.holdBeats),
        value: setting(\.holdBeats), range: 0.5...4, step: 0.5, reset: 1.5, perPoint: 0.04
      )
      .frame(width: 90)
    }
    LabeledContent("Restart count-in") {
      ScrubValue.integer(
        "Restart count-in", "\(config.countIn) beats",
        value: setting(\.countIn), range: 1...4, reset: 2
      ).frame(width: 90)
    }
  }
}

struct MicToggle: View {
  let s: Session
  var body: some View {
    let mic = s.mic
    Toggle(isOn: Binding(get: { mic.enabled }, set: { _ in s.perform(.microphone) })) {
      HStack(spacing: 5) {
        Image(systemName: mic.signalPresent ? "waveform" : "mic.fill")
        Text(mic.armed ? "Armed" : "Auto")
      }
    }.toggleStyle(DeckToggle(color: .cycle)).controlSize(.small)
      .tip(
        "Mic Auto-Restart",
        "Listens while you play and restarts the loop when you stop. Use headphones or direct input.",
        keys: ["⇧⌘L"]
      )
      .accessibilityLabel("Mic Auto-Restart")
      .accessibilityValue(mic.signalPresent ? "Signal" : "Quiet")
  }
}

struct MicNotice: View {
  let mic: MicControl
  var body: some View {
    if mic.bluetooth {
      Label(
        "Bluetooth mic may switch playback to mono (HFP). Use a built-in or USB mic.",
        systemImage: "exclamationmark.triangle.fill"
      )
      .padding(8).background(.orange.opacity(0.18), in: RoundedRectangle(cornerRadius: 6))
    } else if !mic.message.isEmpty {
      Text(mic.message)
    }
  }
}
