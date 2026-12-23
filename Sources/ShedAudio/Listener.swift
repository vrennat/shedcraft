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
  /// Used only while `ear` is locked.
  private nonisolated(unsafe) let graph: OpaquePointer
  private struct Ear {
    let echo = SpeakerEcho()
    /// How many of the next levels to keep to itself, see `forget`.
    var skip = 0
  }
  /// Nil once the listener has stopped.
  private let ear = Mutex<Ear?>(Ear())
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
    ear.withLock { $0 = nil }
  }

  /// The levels since the last call.
  func take() -> [InputLevel] {
    levels.withLock { levels in
      defer { levels = [] }
      return levels
    }
  }

  /// Leaves out everything heard before this call, including what still waits to have
  /// the song taken out. The loop restart hears it all the same.
  func forget() {
    ear.withLock { ear in
      guard let echo = ear?.echo else { return }
      _ = hear(graph, echo)
      ear?.skip = echo.waiting.count
      levels.withLock { $0 = [] }
    }
  }

  private func listen() {
    ear.withLock { ear in
      guard let echo = ear?.echo, let skip = ear?.skip else { return }
      let new = hear(graph, echo).map(\.input)
      ear?.skip = max(0, skip - new.count)
      levels.withLock { $0 = ($0 + new.dropFirst(skip)).suffix(Self.kept) }
    }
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
