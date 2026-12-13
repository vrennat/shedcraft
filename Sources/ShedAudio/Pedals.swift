import CoreMIDI
import Foundation
import Synchronization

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
final class PedalReceiver: Sendable {
  private let held = Mutex<Set<Pedal>>([])
  private let onPress: @Sendable (Pedal) -> Void
  init(_ onPress: @escaping @Sendable (Pedal) -> Void) { self.onPress = onPress }
  func read(_ events: UnsafePointer<MIDIEventList>) {
    MIDIEventListForEachEvent(
      events,
      { context, _, message in
        guard message.type.rawValue == 2, let context else { return }
        let v = message.channelVoice1
        let cc = v.status.rawValue == 11
        guard cc || (v.status.rawValue == 9 && v.note.velocity > 0)
        else { return }
        let pedal = Pedal(
          number: cc ? v.controlChange.index : v.note.number, channel: v.channel, cc: cc)
        let receiver = Unmanaged<PedalReceiver>.fromOpaque(context).takeUnretainedValue()
        if cc {
          let press = receiver.held.withLock { held in
            if v.controlChange.data == 0 {
              held.remove(pedal)
              return false
            }
            return held.insert(pedal).inserted
          }
          if !press { return }
        }
        receiver.onPress(pedal)
      }, Unmanaged.passUnretained(self).toOpaque())
  }
}
extension Pedal {
  public func learn(_ action: String, defaults: UserDefaults = .standard) {
    defaults.set(action, forKey: "pedal." + key)
  }
  public func binding(defaults: UserDefaults = .standard) -> String? {
    defaults.string(forKey: "pedal." + key)
  }
}
public final class Pedals {
  private final class Handles {
    var client = MIDIClientRef(), port = MIDIPortRef()
    deinit { if client != 0 { MIDIClientDispose(client) } }
  }
  private let handles: Handles
  private let receiver: PedalReceiver
  public init(onPress: @escaping @Sendable (Pedal) -> Void) throws {
    receiver = PedalReceiver(onPress)
    let h = Handles()
    handles = h
    guard MIDIClientCreateWithBlock("Shedcraft" as CFString, &h.client, nil) == noErr,
      MIDIInputPortCreateWithProtocol(
        h.client, "Pedals" as CFString, ._1_0, &h.port,
        { [receiver] events, _ in
          receiver.read(events)
        }) == noErr
    else { throw CocoaError(.featureUnsupported) }
    for i in 0..<MIDIGetNumberOfSources() { MIDIPortConnectSource(h.port, MIDIGetSource(i), nil) }
  }
}
