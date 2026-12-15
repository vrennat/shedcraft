import AppKit
import SwiftUI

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

/// Drives the session at the refresh rate of the screen its window is on, whatever
/// that is. Like `liveTimer`, it keeps firing while the mouse is tracked. The
/// system stops it while the window is off screen.
struct DisplayRefresh: NSViewRepresentable {
  let s: Session

  func makeNSView(context: Context) -> RefreshView { RefreshView(s) }
  func updateNSView(_ view: RefreshView, context: Context) { view.s = s }
  static func dismantleNSView(_ view: RefreshView, coordinator: ()) { view.stop() }

  final class RefreshView: NSView {
    weak var s: Session?
    private var link: CADisplayLink?
    private var playing: Bool?
    /// Holds the rate below the screen's, so a test can stand in for a slower one.
    @objc var ceiling = Float.greatestFiniteMagnitude
    init(_ s: Session) {
      self.s = s
      super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
      stop()
      guard window != nil else { return }
      let link = displayLink(target: self, selector: #selector(tick))
      link.add(to: .main, forMode: .common)
      self.link = link
    }
    /// The link retains this view until it is invalidated.
    func stop() {
      link?.invalidate()
      link = nil
      playing = nil
    }
    @objc private func tick(_ link: CADisplayLink) {
      guard let s else { return }
      s.display(at: link.targetTimestamp)
      // A still playhead does not need the screen's full rate.
      guard playing != s.playing, let screen = window?.screen else { return }
      playing = s.playing
      let full = min(ceiling, Float(screen.maximumFramesPerSecond))
      link.preferredFrameRateRange = s.playing
        ? CAFrameRateRange(minimum: min(80, full), maximum: full, preferred: full)
        : CAFrameRateRange(minimum: 30, maximum: 30, preferred: 30)
    }
  }
}
