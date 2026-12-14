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
  control.checkInput()
  #expect(!control.enabled && !control.bluetooth && !control.message.isEmpty)
  control.toggle(device) { true }
  await control.pending?.value
  control.toggle(device) { true }
  #expect(!control.enabled && !device.inputRunning && device.starts == 2)
  #expect(Action.allCases.contains(.microphone))
}

@Test func practiceProject() async throws {
  let dir = try temporary()
  defer { try? FileManager.default.removeItem(at: dir) }
  var p = try await makeProject(dir, fixture())
  let decoder = JSONDecoder()
  let legacy = try decoder.decode(Project.self, from: JSONEncoder().encode(p))
  #expect(legacy.practice == nil)
  #expect(legacy.settings().holdBeats == 1.5 && legacy.settings().restartBeats == 2)
  #expect(legacy.settings().targetStem == 0)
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

@Test @MainActor func oneMicrophoneUser() async {
  let device = DeviceProbe()
  let control = MicControl()
  control.toggle(device) { true }
  await control.pending?.value
  #expect(device.inputRunning)
  let other = NSObject()
  var released = 0
  MicLease.shared.claim(other) { released += 1 }
  #expect(!control.enabled && !device.inputRunning)
  MicLease.shared.claim(other) { released += 1 }
  #expect(released == 0)
  control.toggle(device) { true }
  await control.pending?.value
  #expect(released == 1 && control.enabled)
  control.stop()
}
