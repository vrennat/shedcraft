import Foundation

/// The only way the app makes a repeating timer. It keeps firing while a drag,
/// slider or menu is tracking the mouse. `Timer.scheduledTimer` runs only in the
/// default run loop mode, so whatever it draws freezes until the button is up.
@MainActor func liveTimer(
  every interval: TimeInterval, _ tick: @escaping @MainActor () -> Void
) -> Timer {
  let timer = Timer(timeInterval: interval, repeats: true) { _ in
    MainActor.assumeIsolated { tick() }
  }
  RunLoop.main.add(timer, forMode: .common)
  return timer
}
