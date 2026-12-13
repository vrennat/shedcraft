import CoreMIDI
import Foundation

public struct Pedal: Sendable, Hashable {
  public var number: UInt8, channel: UInt8
  public var cc: Bool
  public init(number: UInt8, channel: UInt8, cc: Bool) {
    self.number = number
    self.channel = channel
    self.cc = cc
  }
  public var key: String { "\(cc ? "CC":"Note") \(number) · Ch \(channel+1)" }
}
public final class Pedals: @unchecked Sendable {
  private final class Handles {
    var client = MIDIClientRef(), port = MIDIPortRef()
    deinit { if client != 0 { MIDIClientDispose(client) } }
  }
  private let handles: Handles
  private let onPress: @Sendable (Pedal) -> Void
  public init(onPress: @escaping @Sendable (Pedal) -> Void) throws {
    self.onPress = onPress
    let h = Handles()
    handles = h
    guard MIDIClientCreateWithBlock("Shedcraft" as CFString, &h.client, nil) == noErr,
      MIDIInputPortCreateWithProtocol(
        h.client, "Pedals" as CFString, ._1_0, &h.port,
        { [weak self] events, _ in
          guard let self else { return }
          MIDIEventListForEachEvent(
            events,
            { context, _, message in
              guard message.type.rawValue == 2, let context else { return }
              let v = message.channelVoice1
              let cc = v.status.rawValue == 11
              guard cc || v.status.rawValue == 9, (cc ? v.controlChange.data : v.note.velocity) > 0
              else { return }
              let pedal = Pedal(
                number: cc ? v.controlChange.index : v.note.number, channel: v.channel, cc: cc)
              Unmanaged<Pedals>.fromOpaque(context).takeUnretainedValue().onPress(pedal)
            }, Unmanaged.passUnretained(self).toOpaque())
        }) == noErr
    else { throw CocoaError(.featureUnsupported) }
    for i in 0..<MIDIGetNumberOfSources() { MIDIPortConnectSource(h.port, MIDIGetSource(i), nil) }
  }
}
