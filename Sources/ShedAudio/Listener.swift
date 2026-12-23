import Foundation
import ShedCore
import ShedDSP
import Synchronization

/// Works out how loud the player is every 20 ms, away from the main thread, so a
/// busy window never holds up a loop restart. It takes the graph's levels, and
/// hands them back with what it knows about the song in them.
final class Listener: Sendable {
  /// About 20 seconds.
  private static let kept = 1024
  /// Used only while `echo` is locked.
  private nonisolated(unsafe) let graph: OpaquePointer
  /// Nil once the listener has stopped.
  private let echo = Mutex<SpeakerEcho?>(SpeakerEcho())
  private let levels = Mutex([InputLevel]())
  private let timer: any DispatchSourceTimer

  /// The graph must outlive the call to `stop`, and has one listener at a time.
  init(graph: OpaquePointer) {
    self.graph = graph
    // Whatever was heard before is not for this listener.
    drain(graph)
    timer = DispatchSource.makeTimerSource(
      flags: .strict, queue: DispatchQueue(label: "org.shedcraft.listener", qos: .userInteractive))
    timer.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(2))
    timer.setEventHandler { [weak self] in self?.listen() }
    timer.activate()
  }
  deinit { timer.cancel() }

  /// Returns when the graph is no longer in use.
  func stop() {
    timer.cancel()
    echo.withLock { $0 = nil }
  }

  /// The levels since the last call.
  func take() -> [InputLevel] {
    levels.withLock { levels in
      defer { levels = [] }
      return levels
    }
  }

  private func listen() {
    let new = echo.withLock { echo in echo.map { hear(graph, $0) } ?? [] }.map(\.input)
    levels.withLock { $0 = ($0 + new).suffix(Self.kept) }
  }
}

private func drain(_ graph: OpaquePointer) {
  var slice = ShedSlice()
  var level = ShedLevel()
  while shedOutputSlice(graph, &slice) || shedInputSlice(graph, &slice) {}
  while shedInputLevels(graph, &level, 1) > 0 {}
}

/// Takes the song out of everything the graph has heard since the last call.
func hear(_ graph: OpaquePointer, _ echo: SpeakerEcho) -> [SpeakerEcho.Level] {
  var slice = ShedSlice()
  while shedOutputSlice(graph, &slice) { echo.play(slice) }
  while shedInputSlice(graph, &slice) { echo.hear(slice) }
  var level = ShedLevel()
  var new = [ShedLevel]()
  while shedInputLevels(graph, &level, 1) > 0 { new.append(level) }
  let levels = echo.levels(new)
  for level in levels { shedHear(graph, level.heard) }
  return levels
}
