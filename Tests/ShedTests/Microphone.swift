import CoreAudio
import Foundation
import ShedCore
import Testing

@testable import ShedApp
@testable import ShedAudio

private final class ProcessingProbe: InputProcessing {
  var isVoiceProcessingEnabled = true
  var stuck = false
  var requests = [Bool]()
  func setVoiceProcessingEnabled(_ enabled: Bool) throws {
    requests.append(enabled)
    if !stuck { isVoiceProcessingEnabled = enabled }
  }
}

@Test func rawInputAndRoute() throws {
  let input = ProcessingProbe()
  try requireRawInput(input)
  #expect(input.requests == [false])
  #expect(!input.isVoiceProcessingEnabled)
  input.isVoiceProcessingEnabled = true
  input.stuck = true
  #expect(throws: Error.self) { try requireRawInput(input) }
  #expect(bluetoothInput(kAudioDeviceTransportTypeBluetooth))
  #expect(bluetoothInput(kAudioDeviceTransportTypeBluetoothLE))
  #expect(!bluetoothInput(kAudioDeviceTransportTypeUSB))
  #expect(!bluetoothInput(kAudioDeviceTransportTypeBuiltIn))
}

private final class DeviceProbe: PracticeInput {
  var inputRunning = false
  var starts = 0
  var fails = false
  func startInput() throws -> Bool {
    if fails { throw CocoaError(.featureUnsupported) }
    starts += 1
    inputRunning = true
    return true
  }
  func stopInput() { inputRunning = false }
  var restarts = false
  var levels = [InputLevel]()
  func restartOnDropout(_ enabled: Bool) { restarts = enabled }
  func inputLevels() -> [InputLevel] {
    defer { levels = [] }
    return levels
  }
  func forgetInput() { levels = [] }
}

private func levels(_ level: Float, _ count: Int) -> [InputLevel] {
  [InputLevel](repeating: InputLevel(rest: level), count: count)
}

@Test @MainActor func microphoneLifecycle() async {
  let device = DeviceProbe()
  let control = MicControl()
  #expect(!control.enabled)
  control.toggle(device) { false }
  await control.pending?.value
  #expect(!control.enabled && !control.message.isEmpty)
  control.toggle(device) { true }
  let request = control.pending
  control.stop()
  await request?.value
  #expect(!control.enabled && device.starts == 0)
  device.fails = true
  control.toggle(device) { true }
  await control.pending?.value
  #expect(!control.enabled && !control.message.isEmpty)
  device.fails = false
  control.toggle(device) { true }
  await control.pending?.value
  #expect(control.enabled && device.inputRunning && control.bluetooth)
  device.inputRunning = false
  control.update()
  #expect(!control.enabled && !control.bluetooth && !control.message.isEmpty)
  control.toggle(device) { true }
  await control.pending?.value
  control.toggle(device) { true }
  #expect(!control.enabled && !device.inputRunning && device.starts == 2)
  #expect(Action.allCases.contains(.microphone))
}

@Test @MainActor func microphoneIsShared() async {
  let device = DeviceProbe()
  let control = MicControl()
  control.idleMinutes = { 1 }
  var alerts = 0
  control.alert = { alerts += 1 }
  control.toggle(device, for: .timing) { true }
  await control.pending?.value
  #expect(control.timing && !control.enabled && device.inputRunning && !device.restarts)
  device.levels = levels(0, 1) + levels(0.1, 499)
  control.update()
  #expect(control.summary == .init(elapsed: 10, playing: 9, percent: 100))
  // The second feature joins the running input.
  control.toggle(device) { true }
  #expect(control.enabled && device.restarts && device.starts == 1)
  device.levels = levels(0, 50 * 61)
  control.update()
  control.update()
  #expect(alerts == 1)
  control.toggle(device) { true }
  #expect(control.timing && !control.enabled && device.inputRunning && !device.restarts)

  // Another song has its own input, and the session goes on.
  let other = DeviceProbe()
  let next = MicControl()
  next.idleMinutes = { 0 }
  next.continueTiming(from: control, on: other)
  await next.pending?.value
  #expect(!control.timing && !device.inputRunning && next.timing && other.inputRunning)
  // The first two seconds are left out as the alert’s own sound.
  other.levels = levels(0.1, 50 * 29)
  next.update()
  #expect(next.summary?.elapsed == 100 && next.summary?.playing == 36)
  next.toggle(other, for: .timing) { true }
  #expect(!next.timing && !other.inputRunning && next.summary?.playing == 36)
  // A finished session is still there to read, and a new one starts over.
  let last = MicControl()
  last.continueTiming(from: next, on: device)
  #expect(!last.timing && last.summary?.playing == 36)
  last.toggle(device, for: .timing) { false }
  #expect(last.summary == nil)
  await last.pending?.value
  #expect(!last.timing && !last.message.isEmpty)
}

@Test func practiceProject() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await makeProject(dir, fixture())
  let decoder = JSONDecoder()
  #expect(p.practice == nil)
  #expect(p.settings().holdBeats == 1.5 && p.settings().restartBeats == 2)
  #expect(p.settings().targetStem == 0)
  var practice = PracticeConfig()
  practice.target = .bass
  practice.holdBeats = 2.5
  practice.countIn = 4
  p.practice = practice
  #expect(p.settings().targetStem == 0)
  var bass = StemTrack(kind: .bass, generator: "test", source: p.primarySource.sha256,
    hash: p.primarySource.sha256)
  bass.isMuted = true
  bass.alignmentOffsetFrames = 42
  p.stems = [bass]
  p.originalMix = false
  var automatic = p
  automatic.practice = nil
  #expect(automatic.settings().targetStem == 2)
  automatic.practice = PracticeConfig()
  #expect(automatic.settings().targetStem == 0)
  let restored = try decoder.decode(Project.self, from: JSONEncoder().encode(p))
  try restored.validate()
  #expect(restored == p)
  let settings = restored.settings()
  #expect(settings.targetStem == 2 && settings.voices.1.offset == 42)
  #expect(settings.voices.1.gain == 0 && settings.mask == 2)
  #expect(settings.holdBeats == 2.5 && settings.restartBeats == 4)
  #expect(settings.countIn == 0)
  p.originalMix = true
  #expect(p.settings().targetStem == 2 && p.settings().mask == 0)
  p.practice?.countIn = 0
  #expect(throws: Error.self) { try p.validate() }
  p.practice?.countIn = 1
  p.practice?.holdBeats = -1
  #expect(throws: Error.self) { try p.validate() }
}
