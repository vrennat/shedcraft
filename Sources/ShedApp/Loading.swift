import AppKit
import ShedCore
import SwiftUI

/// A band of light that slides across a view while something is being worked out.
/// Core Animation moves it, so it costs the main thread nothing.
final class GlowView: NSView {
  enum Style {
    /// A placeholder block, shimmering where a result will land.
    case block
    /// A line that sweeps across a waveform.
    case scan
  }
  let style: Style
  private let band = CAGradientLayer()

  init(_ style: Style, radius: CGFloat = 0) {
    self.style = style
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = radius
    layer?.masksToBounds = true
    band.startPoint = CGPoint(x: 0, y: 0.5)
    band.endPoint = CGPoint(x: 1, y: 0.5)
    layer?.addSublayer(band)
  }
  required init?(coder: NSCoder) { nil }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  // Drawn rather than set on the layer, so it shows in offscreen renders too.
  override func draw(_ dirtyRect: NSRect) {
    guard style == .block else { return }
    NSColor.textColor.withAlphaComponent(0.08).setFill()
    bounds.fill()
  }

  private func tint() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let color = style == .scan ? NSColor(Color.signal) : NSColor.textColor
      let strengths: [CGFloat] = style == .scan ? [0, 0.18, 0.95] : [0, 0.11, 0]
      band.colors = strengths.map { color.withAlphaComponent($0).cgColor }
      band.locations = style == .scan ? [0, 0.97, 1] : nil
    }
  }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    tint()
    needsDisplay = true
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
    let width = style == .scan ? 110 : max(60, bounds.width * 0.6)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    band.frame = CGRect(x: -width, y: 0, width: width, height: bounds.height)
    CATransaction.commit()
    let move = CABasicAnimation(keyPath: "position.x")
    move.fromValue = -width / 2
    move.toValue = bounds.width + width / 2
    move.duration = style == .scan ? 1.8 : 1.3
    move.repeatCount = .infinity
    move.isRemovedOnCompletion = false
    // A start in the past keeps every band on screen in step.
    move.beginTime = 1
    band.add(move, forKey: "slide")
  }
}

struct Glow: NSViewRepresentable {
  let style: GlowView.Style
  var radius: CGFloat = 4
  func makeNSView(context: Context) -> GlowView { GlowView(style, radius: radius) }
  func updateNSView(_ view: GlowView, context: Context) {}
}

/// Sweeps the waveform while the beats are being found.
struct BeatScan: View {
  let s: Session
  var body: some View {
    if let active = s.importProgress?.active, active.rawValue <= ImportProgress.Stage.beats.rawValue
    {
      Glow(style: .scan, radius: 0).allowsHitTesting(false).accessibilityHidden(true)
    }
  }
}

/// The chart's shape before it has chords: the song's bars, four to a line.
/// Bar numbers appear once the beats are found.
struct ChartPlaceholder: View {
  let s: Session

  var body: some View {
    let project = s.chart.project
    let numbered = project.beatGrid != nil
    let lines = ChartLine.lines(ChartBar.bars(project), perLine: 4)
    ScrollView {
      LazyVStack(spacing: 0) {
        ForEach(lines) { line in
          HStack(spacing: 0) {
            ForEach(line.bars) { bar in measure(bar.number, numbered: numbered) }
            ForEach(line.bars.count..<4, id: \.self) { _ in
              Color.clear.frame(maxWidth: .infinity)
            }
          }.frame(height: 55)
        }
      }
      .padding(.horizontal, 18).padding(.vertical, 6)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Chord chart, still being read")
  }

  private func measure(_ number: Int, numbered: Bool) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(number == 0 ? "Pickup" : String(number))
        .font(.system(size: 11, weight: .medium).monospacedDigit())
        .foregroundStyle(Color.ink).opacity(numbered ? 1 : 0)
      Glow(style: .block).frame(height: 22).padding(.trailing, 36)
    }
    .padding(.leading, 9)
    .frame(maxWidth: .infinity, alignment: .leading).frame(height: 49)
    .overlay(alignment: .leading) {
      Rectangle().fill(Color.ink.opacity(0.35)).frame(width: 1, height: 30)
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
    Glow(style: .block, radius: 5)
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
    VStack(spacing: 14) {
      Text("Opening \(name)").font(.title3.weight(.medium)).lineLimit(1).truncationMode(.middle)
      Glow(style: .block, radius: 3).frame(width: 260, height: 6)
    }
    .padding(40).frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
