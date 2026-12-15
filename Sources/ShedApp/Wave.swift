import MetalKit
import ShedAudio
import ShedCore
import SwiftUI

struct Wave: NSViewRepresentable {
  let s: Session
  let overview: Bool
  func makeNSView(context: Context) -> WaveView {
    let view = WaveView(frame: .zero, device: MTLCreateSystemDefaultDevice())
    view.configure(s, overview: overview)
    s.playheads.add(view)
    return view
  }
  func updateNSView(_ view: WaveView, context: Context) {
    let geometry = WaveGeometry(
      visible: s.timeline.visible, loop: s.loopBounds,
      anchor: s.timelineAnchor, markers: s.timelineMarkers, grid: overview ? nil : s.timing)
    view.update(geometry, playhead: s.frame)
  }
}

struct WaveGeometry: Equatable {
  let visible: TimeWindow
  let loop: ClosedRange<Int64>?
  let anchor: Int64
  let markers: [Marker]
  let grid: BeatGrid?
}

final class WaveView: MTKView, PlayheadFollower {
  private var pcm: PCM?
  private var peaks = [Float]()
  /// A view over the Metal picture, so moving it draws nothing.
  let cursor = MarkerView { bounds in
    NSColor(srgbRed: 0.08, green: 0.10, blue: 0.12, alpha: 1).setFill()
    bounds.fill()
    NSColor(srgbRed: 1, green: 0.59, blue: 0.28, alpha: 1).setFill()
    bounds.insetBy(dx: bounds.width / 5, dy: 0).fill()
  }
  private var geometry: WaveGeometry?
  private(set) var backgroundBuffer: MTLBuffer?
  private var renderedSize = CGSize.zero
  private var overview = false
  private var pipeline: MTLRenderPipelineState?
  private var queue: MTLCommandQueue?
  private var page = TimeWindow(start: 0, span: 1)
  private var playhead: Int64 = 0

  func configure(_ editor: Session, overview: Bool) {
    pcm = editor.track.pcm
    peaks = editor.track.peaks
    page = editor.timeline.song
    setAccessibilityRole(.image)
    self.overview = overview
    isPaused = true
    enableSetNeedsDisplay = true
    clearColor = MTLClearColorMake(0.042, 0.083, 0.115, 1)
    addSubview(cursor)
    setAccessibilityElement(true)
    setAccessibilityLabel(overview ? "Song overview" : "Zoomed waveform")
    setAccessibilityHelp(
      "Use brackets to step by bar, I and O to set loop points, L to toggle looping.")
    setAccessibilityCustomActions([
      NSAccessibilityCustomAction(name: "Previous bar") { [weak editor] in
        editor?.perform(.back)
        return editor != nil
      },
      NSAccessibilityCustomAction(name: "Next bar") { [weak editor] in
        editor?.perform(.forward)
        return editor != nil
      },
    ])
    guard let device else { return }
    queue = device.makeCommandQueue()
    let shader = """
      #include <metal_stdlib>
      using namespace metal;
      struct Point { float4 pos [[position]]; float4 color; };
      vertex Point wave(uint id [[vertex_id]], const device float4 *data [[buffer(0)]]) {
          return {data[id*2], data[id*2+1]};
      }
      fragment float4 tint(Point p [[stage_in]]) {return p.color;}
      """
    do {
      let library = try device.makeLibrary(source: shader, options: nil)
      let descriptor = MTLRenderPipelineDescriptor()
      descriptor.vertexFunction = library.makeFunction(name: "wave")
      descriptor.fragmentFunction = library.makeFunction(name: "tint")
      descriptor.colorAttachments[0].pixelFormat = colorPixelFormat
      pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    } catch { editor.message = "Waveform unavailable · \(error.localizedDescription)" }
  }
  func update(_ next: WaveGeometry, playhead: Int64) {
    if geometry != next {
      geometry = next
      if !overview { page = next.visible }
      backgroundBuffer = nil
    }
    if backgroundBuffer == nil { needsDisplay = true }
    show(playhead)
  }

  func show(_ frame: Int64) {
    playhead = frame
    placeCursor()
  }

  private func placeCursor() {
    let offset = page.metalX(playhead)
    let hidden = abs(offset) > 1
    if cursor.isHidden != hidden { cursor.isHidden = hidden }
    // Five device pixels: orange with a dark edge on each side.
    let scale = window?.backingScaleFactor ?? 2
    let size = NSSize(width: 5 / scale, height: bounds.height)
    if cursor.frame.size != size {
      cursor.setFrameSize(size)
      cursor.needsDisplay = true
    }
    let pixel = (CGFloat(offset + 1) / 2 * bounds.width * scale).rounded(.down)
    cursor.setFrameOrigin(NSPoint(x: (pixel - 2) / scale, y: 0))
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    placeCursor()
  }

  override func accessibilityValue() -> Any? {
    guard let pcm, let geometry else { return nil }
    return String(
      format: "%.2f seconds, %.1f times zoom",
      Double(playhead) / pcm.rate, Double(pcm.left.count) / Double(geometry.visible.span))
  }

  override func draw(_ rect: NSRect) {
    guard let drawable = currentDrawable,
      let pass = currentRenderPassDescriptor,
      let command = queue?.makeCommandBuffer(),
      let encoder = command.makeRenderCommandEncoder(descriptor: pass)
    else { return }
    encode(encoder, size: drawableSize)
    encoder.endEncoding()
    command.present(drawable)
    command.commit()
  }

  func encode(_ encoder: MTLRenderCommandEncoder, size: CGSize) {
    guard let pcm, let pipeline, let geometry else { return }
    if renderedSize != size || backgroundBuffer == nil {
      renderedSize = size
      backgroundBuffer = background(pcm, geometry, size)
    }
    guard let backgroundBuffer else { return }
    encoder.setRenderPipelineState(pipeline)
    encoder.setVertexBuffer(backgroundBuffer, offset: 0, index: 0)
    let count = backgroundBuffer.length / (2 * MemoryLayout<SIMD4<Float>>.stride)
    encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: count)
  }

  private func background(_ pcm: PCM, _ geometry: WaveGeometry, _ size: CGSize) -> MTLBuffer? {
    guard let device else { return nil }
    let visible = geometry.visible
    let loop = geometry.loop
    let w = max(1, Int(size.width))
    var data = [SIMD4<Float>]()
    data.reserveCapacity(w * 4 + 256)
    func x(_ frame: Int64) -> Float { page.metalX(frame) }
    func line(_ pos: Float, _ height: Float, _ color: SIMD4<Float>, width: Int = 1) {
      for offset in 0..<width {
        let value = pos + Float(offset) * 2 / Float(w)
        data.append([value, -height, 0, 1])
        data.append(color)
        data.append([value, height, 0, 1])
        data.append(color)
      }
    }
    let start = page.start
    let span = page.span
    let blue: SIMD4<Float> = [0.34, 0.62, 0.80, 1]
    let green: SIMD4<Float> = [0.21, 0.75, 0.64, 1]
    for i in 0..<w {
      let first = start + Int64(i) * span / Int64(w)
      let last = start + Int64(i + 1) * span / Int64(w)
      let pos = 2 * (Float(i) + 0.5) / Float(w) - 1
      let selected = loop?.contains(first) == true
      if selected { line(pos, 1, [0.04, 0.21, 0.23, 1]) }
      var peak: Float = 0
      if last - first < 128 {
        for k in Int(first)..<min(pcm.left.count, max(Int(last), Int(first) + 1)) {
          peak = max(peak, abs(pcm.left[k]), abs(pcm.right[k]))
        }
      } else {
        for k in Int(first / 128)...min(peaks.count - 1, Int(last / 128)) {
          peak = max(peak, peaks[k])
        }
      }
      let dim = overview && (first < visible.start || first >= visible.end)
      let color = selected ? green : blue
      line(pos, min(0.96, max(0.012, peak)), dim ? color * [0.46, 0.46, 0.46, 1] : color)
    }
    if let grid = geometry.grid {
      let beats = page.beats(in: grid)
      for beat in beats {
        if !beat.isDownbeat && beats.count >= w / 8 { continue }
        line(x(beat.sourceFrame), beat.isDownbeat ? 1 : 0.45, [0.31, 0.44, 0.52, 1])
      }
    }
    for m in geometry.markers where m.sourceFrame >= start && m.sourceFrame < start + span {
      line(
        x(m.sourceFrame), m.tier == .section ? 1 : (m.tier == .bar ? 0.82 : 0.55),
        [0.95, 0.52, 0.75, 1], width: 3)
    }
    if let loop {
      for k in [loop.lowerBound, loop.upperBound] {
        line(x(k), 1, [0.98, 0.71, 0.16, 1], width: 4)
      }
    }
    line(x(geometry.anchor), 0.32, [1, 0.42, 0.1, 1], width: 4)
    if overview {
      let border: SIMD4<Float> = [0.88, 0.94, 1, 1]
      let left = x(visible.start)
      let right = x(visible.end)
      let stroke = max(1, Int(size.width / max(1, bounds.width) * 1.5))
      line(left + 1 / Float(w), 1, border, width: stroke)
      line(right - Float(2 * stroke - 1) / Float(w), 1, border, width: stroke)
      if right - left > 24 / Float(w) {
        let grip = 3 * stroke
        line(left + 1 / Float(w), 0.45, border, width: grip)
        line(right - Float(2 * grip - 1) / Float(w), 0.45, border, width: grip)
      }
      for j in 0..<stroke {
        let y = 1 - Float(2 * j + 1) / Float(max(1, size.height))
        for edge in [-y, y] {
          data.append([left, edge, 0, 1])
          data.append(border)
          data.append([right, edge, 0, 1])
          data.append(border)
        }
      }
    }
    return data.withUnsafeBytes {
      device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
    }
  }
}

struct SectionStrip: View {
  let s: Session
  let sections: [SongSection]
  let song: TimeWindow
  let selected: ClosedRange<Int64>?

  var body: some View {
    GeometryReader { geo in
      let width = geo.size.width
      ZStack(alignment: .leading) {
        ForEach(sections) { section in
          let x = song.x(section.startFrame, width)
          let span = max(0, song.x(section.endFrame, width) - x - 1)
          let tint = Color.section(section, in: sections)
          Button {
            s.practise(section.startFrame, section.endFrame)
          } label: {
            SectionName(label: section.label)
              .foregroundStyle(tint).frame(width: span, height: 20)
              .background(tint.opacity(0.14))
              .overlay(alignment: .bottom) {
                if selected == section.startFrame...section.endFrame {
                  Rectangle().fill(Color.signal).frame(height: 2.5)
                }
              }
              .clipped().contentShape(Rectangle())
          }.buttonStyle(.plain).tip("Section \(section.label)", "Click to loop this part and zoom to it.").offset(
            x: x)
        }
      }.frame(width: width, alignment: .leading)
        .overlay { TimeNeedle(s: s, page: song) }
    }.frame(height: 20)
  }
}

/// "Part K" shortens to "K" where the whole name would be cut off.
private struct SectionName: View {
  let label: String

  var body: some View {
    ViewThatFits(in: .horizontal) {
      Text(label).fixedSize()
      if label.hasPrefix("Part ") {
        Text(label.dropFirst(5)).fixedSize()
      }
      Text(label).minimumScaleFactor(0.72).allowsTightening(true)
    }
    .font(.caption.bold()).lineLimit(1)
  }
}

struct BarRuler: View {
  let s: Session
  var body: some View {
    GeometryReader { geo in
      let page = s.timeline.visible
      let width = geo.size.width
      let moving = s.barPreview
      let bars = page.beats(in: s.timing).filter { $0.isDownbeat && $0.barNumber > 0 }
      let markers = s.timelineMarkers.sorted { $0.sourceFrame < $1.sourceFrame }
      Canvas { context, _ in
        var right: CGFloat = -1
        for bar in bars where bar != moving?.bar {
          let x = page.x(bar.sourceFrame, width)
          let color = bar.isUserLocked ? Color.cue : .ink
          context.fill(Path(CGRect(x: x, y: 2, width: 1, height: 18)), with: .color(color))
          if x > right {
            let label = Text(String(bar.barNumber)).font(.caption.monospacedDigit())
              .foregroundColor(color)
            context.draw(label, at: CGPoint(x: x + 4, y: 10), anchor: .leading)
            right = x + 32
          }
        }
        // Flags that would collide share the first one's label and a count.
        var flags = [(x: CGFloat, label: String, more: Int)]()
        var edge = -CGFloat.infinity
        for m in markers
        where m.sourceFrame >= page.start && m.sourceFrame < page.start + page.span {
          let x = page.x(m.sourceFrame, width)
          if x < edge {
            flags[flags.count - 1].more += 1
          } else {
            flags.append((x, m.label, 0))
            let size = context.resolve(Text(m.label).font(.caption.bold()))
              .measure(in: CGSize(width: width, height: 20))
            edge = x + size.width + 36
          }
        }
        for flag in flags {
          let text = flag.more > 0 ? "\(flag.label) +\(flag.more)" : flag.label
          let label = context.resolve(Text(text).font(.caption.bold()).foregroundColor(.black))
          let size = label.measure(in: CGSize(width: width, height: 20))
          context.fill(
            Path(
              roundedRect: CGRect(x: flag.x, y: 2, width: size.width + 8, height: 16),
              cornerRadius: 3),
            with: .color(Color(red: 0.95, green: 0.52, blue: 0.75)))
          context.draw(label, at: CGPoint(x: flag.x + 4, y: 10), anchor: .leading)
        }
        if let moving {
          let x = page.x(moving.frame, width)
          context.fill(Path(CGRect(x: x, y: 0, width: 3, height: 20)), with: .color(.orange))
          context.draw(
            Text("\(moving.bar.barNumber)").bold().foregroundColor(.orange),
            at: CGPoint(x: x + 5, y: 10), anchor: .leading)
        }
      }
      .background(Color.console)
      .overlay { TimeNeedle(s: s, page: page) }
      .overlay { TimelineInput(s: s, lane: .ruler) }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Barlines")
      .accessibilityValue("\(bars.count) visible")
      .accessibilityAction(named: "Lock nearest visible bar at playhead") {
        if let bar = bars.min(by: { abs($0.sourceFrame - s.frame) < abs($1.sourceFrame - s.frame) })
        {
          s.lockBar(bar.barNumber, at: s.frame)
        }
      }
      .tip(
        "Time ruler",
        "Drag down to zoom in, up to zoom out, and sideways to pan. Shift-drag a barline to lock it. Click to seek."
      )
    }.frame(height: 20)
  }
}
