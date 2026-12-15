import AppKit
import SwiftUI

/// What a tooltip says: a name, what it does, its keys, and optionally a live view.
struct Tip {
  var title: String
  var detail: String?
  var keys: [String] = []
  var live: (@MainActor () -> AnyView)?
}

extension View {
  /// The app's own tooltip. Faster than `help`, and able to show more.
  func tip(
    _ title: String, _ detail: String? = nil, keys: [String] = [],
    live: (@MainActor () -> AnyView)? = nil
  ) -> some View {
    modifier(Tipped(tip: Tip(title: title, detail: detail, keys: keys, live: live)))
      .accessibilityHint(detail ?? title)
  }
}

/// The AppKit anchor exists only while the pointer is over its control. A view
/// behind every chord and button made each screen refresh lay out hundreds of them.
private struct Tipped: ViewModifier {
  let tip: Tip
  @State private var hovered = false
  func body(content: Content) -> some View {
    content
      .background { if hovered { TipAnchor(tip: tip) } }
      .onHover { hovered = $0 }
  }
}

private struct TipAnchor: NSViewRepresentable {
  let tip: Tip
  func makeNSView(context: Context) -> TipView { TipView(tip: tip) }
  func updateNSView(_ view: TipView, context: Context) {
    view.tip = tip
    TooltipCenter.shared.refresh(view)
  }
  static func dismantleNSView(_ view: TipView, coordinator: ()) {
    TooltipCenter.shared.exit(view)
  }
}

/// Sits behind the hovered control to say where its tooltip goes. Clicks pass through it.
final class TipView: NSView {
  var tip: Tip
  init(tip: Tip) {
    self.tip = tip
    super.init(frame: .zero)
  }
  required init?(coder: NSCoder) { nil }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { TooltipCenter.shared.enter(self) }
  }
}

enum TipPlacement {
  /// Centered below the control, flipped above it where the bounds end. AppKit coordinates.
  static func origin(anchor: CGRect, size: CGSize, bounds: CGRect) -> CGPoint {
    let gap: CGFloat = 6, margin: CGFloat = 8
    let x = max(
      bounds.minX + margin,
      min(anchor.midX - size.width / 2, bounds.maxX - size.width - margin))
    let below = anchor.minY - gap - size.height
    return CGPoint(x: x, y: below >= bounds.minY + margin ? below : anchor.maxY + gap)
  }
}

/// One floating panel for every tooltip, so nothing clips it.
@MainActor final class TooltipCenter {
  static let shared = TooltipCenter()
  private static let delay = Duration.milliseconds(150)
  /// Moving on to a neighbour inside this window shows its tip at once.
  private static let grace = 0.5

  private weak var owner: TipView?
  private var pending: Task<Void, Never>?
  private var hidden = Date.distantPast
  private var monitor: Any?
  private lazy var panel: NSPanel = {
    let panel = NSPanel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: true)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.ignoresMouseEvents = true
    panel.animationBehavior = .none
    panel.isReleasedWhenClosed = false
    return panel
  }()

  func enter(_ view: TipView) {
    watch()
    pending?.cancel()
    owner = view
    if panel.isVisible || Date().timeIntervalSince(hidden) < Self.grace {
      show()
      return
    }
    pending = Task { [weak self] in
      try? await Task.sleep(for: Self.delay)
      if !Task.isCancelled { self?.show() }
    }
  }

  func exit(_ view: TipView) {
    guard owner === view else { return }
    pending?.cancel()
    owner = nil
    hide()
  }

  /// Keeps an open tip true when its control changes under the pointer.
  func refresh(_ view: TipView) {
    if owner === view && panel.isVisible { show() }
  }

  func dismiss() {
    pending?.cancel()
    owner = nil
    hide()
    hidden = .distantPast
  }

  private func watch() {
    guard monitor == nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(
      matching: [.leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown]
    ) { [weak self] event in
      MainActor.assumeIsolated { self?.dismiss() }
      return event
    }
    NotificationCenter.default.addObserver(
      forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.dismiss() }
    }
  }

  private func show() {
    guard let view = owner, let window = view.window, let screen = window.screen else { return }
    let host = NSHostingView(rootView: TipCard(tip: view.tip))
    let size = host.fittingSize
    let anchor = window.convertToScreen(view.convert(view.bounds, to: nil))
    panel.appearance = window.effectiveAppearance
    panel.contentView = host
    panel.setFrame(
      CGRect(
        origin: TipPlacement.origin(
          anchor: anchor, size: size, bounds: window.frame.intersection(screen.visibleFrame)),
        size: size), display: true)
    if panel.parent !== window {
      panel.parent?.removeChildWindow(panel)
      window.addChildWindow(panel, ordered: .above)
    }
    panel.orderFront(nil)
  }

  private func hide() {
    guard panel.isVisible else { return }
    hidden = Date()
    panel.parent?.removeChildWindow(panel)
    panel.orderOut(nil)
  }
}

private struct TipCard: View {
  let tip: Tip
  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 8) {
        Text(tip.title).font(.callout.weight(.semibold))
        if !tip.keys.isEmpty {
          HStack(spacing: 3) {
            ForEach(tip.keys, id: \.self) { key in
              Text(key).font(.caption.weight(.medium)).monospaced()
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(.primary.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
            }
          }
        }
      }
      if let detail = tip.detail {
        Text(detail).font(.callout).foregroundStyle(.secondary)
          .frame(width: detail.count > 36 ? 232 : nil, alignment: .leading)
          .fixedSize(horizontal: false, vertical: true)
      }
      if let live = tip.live { live() }
    }
    .padding(.horizontal, 10).padding(.vertical, 8)
    .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.primary.opacity(0.16)))
    .fixedSize()
  }
}
