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

/// Only one feature listens at a time. Claiming the mic stops the previous user.
@MainActor final class MicLease {
  static let shared = MicLease()
  private weak var holder: AnyObject?
  private var release: (@MainActor () -> Void)?
  func claim(_ owner: AnyObject, release: @escaping @MainActor () -> Void) {
    if holder !== owner { self.release?() }
    holder = owner
    self.release = release
  }
}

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
  func toggle(_ device: any PracticeInput,
    permission: @escaping @MainActor () async -> Bool = {
      await AVCaptureDevice.requestAccess(for: .audio)
    }
  ) {
    if enabled { stop(); return }
    MicLease.shared.claim(self) { [weak self] in self?.stop() }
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
  private func setting<T>(_ key: WritableKeyPath<PracticeConfig, T>) -> Binding<T> {
    Binding(get: { s.p.resolvedPractice[keyPath: key] }, set: { value in
      s.edit { project in
        var config = project.resolvedPractice
        config[keyPath: key] = value
        project.practice = config
      }
    })
  }
  var body: some View {
    let mic = s.mic
    let config = s.p.resolvedPractice
    Text("Mic Auto-Restart").font(.headline)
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
    Stepper(String(format: "Dropout %.1f beats", config.holdBeats),
      value: setting(\.holdBeats), in: 0.5...4, step: 0.5)
    Stepper("Restart count-in \(config.countIn)", value: setting(\.countIn), in: 1...4)
  }
}

struct MicToggle: View {
  let s: Session
  var body: some View {
    let mic = s.mic
    Toggle(isOn: Binding(get: { mic.enabled }, set: { _ in s.perform(.microphone) })) {
      HStack(spacing: 5) {
        Image(systemName: mic.signalPresent ? "circle.fill" : "circle")
        Text("Mic Auto-Restart")
      }
    }.toggleStyle(.button)
      .help("Use headphones or direct input (Command-Shift-L)")
      .accessibilityLabel("Mic Auto-Restart")
      .accessibilityValue(mic.signalPresent ? "Signal" : "Quiet")
  }
}

struct MicNotice: View {
  let mic: MicControl
  var body: some View {
    if mic.bluetooth {
      Label("Bluetooth mic may switch playback to mono (HFP). Use a built-in or USB mic.",
        systemImage: "exclamationmark.triangle.fill")
        .padding(8).background(.orange.opacity(0.18), in: RoundedRectangle(cornerRadius: 6))
    } else if !mic.message.isEmpty {
      Text(mic.message)
    }
  }
}
