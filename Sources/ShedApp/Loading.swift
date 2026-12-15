import AppKit
import ShedCore
import SwiftUI

/// A line that sweeps across the waveform while the beats are found. Core
/// Animation moves it, so it costs the main thread nothing.
final class ScanView: NSView {
  private static let width: CGFloat = 110
  private let band = CAGradientLayer()

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = true
    band.startPoint = CGPoint(x: 0, y: 0.5)
    band.endPoint = CGPoint(x: 1, y: 0.5)
    band.locations = [0, 0.97, 1]
    layer?.addSublayer(band)
  }
  required init?(coder: NSCoder) { nil }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  private func tint() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let color = NSColor(Color.signal)
      band.colors = [0, 0.14, 0.8].map { color.withAlphaComponent($0).cgColor }
    }
  }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    tint()
  }
  override func layout() {
    super.layout()
    slide()
  }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    tint()
    needsLayout = true
  }

  private func slide() {
    band.removeAllAnimations()
    band.isHidden = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    guard bounds.width > 0, !band.isHidden else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    band.frame = CGRect(x: -Self.width, y: 0, width: Self.width, height: bounds.height)
    CATransaction.commit()
    let move = CABasicAnimation(keyPath: "position.x")
    move.fromValue = -Self.width / 2
    move.toValue = bounds.width + Self.width / 2
    move.duration = 2.4
    move.repeatCount = .infinity
    move.isRemovedOnCompletion = false
    // A start in the past keeps both waveforms in step.
    move.beginTime = 1
    band.add(move, forKey: "slide")
  }
}

private struct Scan: NSViewRepresentable {
  func makeNSView(context: Context) -> ScanView { ScanView() }
  func updateNSView(_ view: ScanView, context: Context) {}
}

/// Sweeps the waveform while the beats are being found.
struct BeatScan: View {
  let s: Session
  var body: some View {
    if let active = s.importProgress?.active, active.rawValue <= ImportProgress.Stage.beats.rawValue
    {
      Scan().allowsHitTesting(false).accessibilityHidden(true)
    }
  }
}

/// Stands where the four stem strips will, filling as the stems are separated.
struct StemPlaceholders: View {
  let s: Session
  var body: some View {
    HStack(spacing: 10) {
      ForEach(StemKind.allCases, id: \.self) { StemPlaceholder(s: s, kind: $0) }
    }
  }
}

private struct StemPlaceholder: View {
  let s: Session
  let kind: StemKind

  var body: some View {
    let amount = s.importProgress?.active == .stems ? s.fraction : 0
    RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06))
      .overlay {
        GeometryReader { geo in
          Rectangle().fill(kind.color.opacity(0.35)).frame(width: geo.size.width * amount)
        }.clipShape(.rect(cornerRadius: 5))
      }
      .overlay(alignment: .leading) {
        Text(kind.rawValue.capitalized).font(.system(size: 11, weight: .bold))
          .foregroundStyle(Color.ink).padding(.horizontal, 6)
      }
      .frame(height: 28).frame(maxWidth: .infinity)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("\(kind.rawValue.capitalized) stem, still being separated")
  }
}

/// What an empty window shows between choosing a recording and its workspace.
struct OpeningView: View {
  let name: String
  var body: some View {
    VStack(spacing: 12) {
      ProgressView().controlSize(.small)
      Text("Opening \(name)").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
    }
    .padding(40).frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
