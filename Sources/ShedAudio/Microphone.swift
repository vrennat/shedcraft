import AVFoundation
import CoreAudio
import ShedDSP

protocol InputProcessing {
  var isVoiceProcessingEnabled: Bool { get }
  func setVoiceProcessingEnabled(_ enabled: Bool) throws
}
extension AVAudioInputNode: InputProcessing {}

func requireRawInput(_ input: any InputProcessing) throws {
  try input.setVoiceProcessingEnabled(false)
  guard !input.isVoiceProcessingEnabled else { throw CocoaError(.featureUnsupported) }
}

func bluetoothInput(_ transport: UInt32) -> Bool {
  transport == kAudioDeviceTransportTypeBluetooth ||
    transport == kAudioDeviceTransportTypeBluetoothLE
}

private func isBluetooth(_ input: AVAudioInputNode) -> Bool {
  guard let unit = input.audioUnit else { return false }
  var device = AudioDeviceID(kAudioObjectUnknown)
  var size = UInt32(MemoryLayout<AudioDeviceID>.size)
  guard AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
    kAudioUnitScope_Global, 0, &device, &size) == noErr else { return false }
  var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
    mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
  var transport: UInt32 = 0
  size = UInt32(MemoryLayout<UInt32>.size)
  guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &transport) == noErr
  else { return false }
  return bluetoothInput(transport)
}

// Separate input clock so stopping the mic releases the device without
// interrupting the output graph. The sink has no output or recording path.
final class Microphone {
  private let engine = AVAudioEngine()
  private let sink: AVAudioSinkNode
  let bluetooth: Bool
  var running: Bool { engine.isRunning }

  init(graph: OpaquePointer) throws {
    let input = engine.inputNode
    try requireRawInput(input)
    let format = input.outputFormat(forBus: 0)
    guard format.channelCount > 0, (8000...384000).contains(format.sampleRate),
      format.commonFormat == .pcmFormatFloat32, !format.isInterleaved,
      let receiver = shedSinkNode(graph, format.sampleRate)
    else { throw CocoaError(.featureUnsupported) }
    sink = receiver
    engine.attach(sink)
    engine.connect(input, to: sink, format: format)
    try engine.start()
    bluetooth = isBluetooth(input)
  }
  deinit {
    engine.stop()
    engine.detach(sink)
  }
}
