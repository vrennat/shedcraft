import MetalKit
import ShedCore
import SwiftUI

struct Wave: NSViewRepresentable {
  let s: Session
  let overview: Bool
  func makeNSView(context: Context) -> WaveView {
    let view = WaveView(frame: .zero, device: MTLCreateSystemDefaultDevice())
    view.configure(s, overview: overview)
    return view
  }
  func updateNSView(_ view: WaveView, context: Context) {
    view.update(frame: s.frame, project: s.p, zoom: s.zoom)
  }
}

final class WaveView: MTKView {
  private weak var session: Session?
  private var overview = false
  private var pipeline: MTLRenderPipelineState?
  private var queue: MTLCommandQueue?
  private var start: Int64 = 0, span: Int64 = 1, playhead: Int64 = 0
  private var dragStart: Int64?
  private var dragEnd: Int64?
  private var scrubbing = false
  private var oldX: CGFloat = 0
  private var draggingHandle = false

  func configure(_ editor: Session, overview: Bool) {
    session = editor
    self.overview = overview
    isPaused = true
    enableSetNeedsDisplay = true
    clearColor = MTLClearColorMake(0.042, 0.083, 0.115, 1)
    setAccessibilityElement(true)
    setAccessibilityLabel(overview ? "Song overview" : "Zoomed waveform")
    setAccessibilityHelp("Click to seek, drag to loop, shift-drag to scrub")
    guard let device else { return }
    queue = device.makeCommandQueue()
    let shader = """
      #include <metal_stdlib>
      using namespace metal;
      struct Point { float4 pos [[position]]; float4 color; };
      vertex Point wave(uint id [[vertex_id]],const device float4 *data [[buffer(0)]]) {
          return {data[id*2],data[id*2+1]};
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
  func update(frame: Int64, project: Project, zoom: Double) {
    playhead = frame
    if dragStart == nil {
      let length = project.primarySource.frameCount
      span = max(1, Int64(Double(length) / (overview ? 1 : zoom)))
      // Page by half a viewport so the waveform stays still while playing.
      let page = max(1, span / 2)
      start = min(length - span, max(0, (frame - span / 4) / page * page))
    }
    needsDisplay = true
  }
  override func draw(_ rect: NSRect) {
    guard let s = session, let device, let pipeline, let drawable = currentDrawable,
      let pass = currentRenderPassDescriptor,
      let command = queue?.makeCommandBuffer(),
      let encoder = command.makeRenderCommandEncoder(descriptor: pass)
    else { return }
    let w = max(1, Int(drawableSize.width))
    var data = [SIMD4<Float>]()
    data.reserveCapacity(w * 4 + 256)
    func x(_ frame: Int64) -> Float { 2 * Float(frame - start) / Float(span) - 1 }
    func line(_ pos: Float, _ height: Float, _ color: SIMD4<Float>, width: Int = 1) {
      for offset in 0..<width {
        let value = pos + Float(offset) * 2 / Float(w)
        data.append([value, -height, 0, 1])
        data.append(color)
        data.append([value, height, 0, 1])
        data.append(color)
      }
    }
    let a = min(dragStart ?? s.p.a, dragEnd ?? s.p.b)
    let b = max(dragStart ?? s.p.a, dragEnd ?? s.p.b)
    let loop = s.p.loop || dragEnd != nil
    let blue: SIMD4<Float> = [0.34, 0.71, 0.91, 1]
    let green: SIMD4<Float> = [0.15, 0.84, 0.65, 1]
    for i in 0..<w {
      let first = start + Int64(i) * span / Int64(w)
      let last = start + Int64(i + 1) * span / Int64(w)
      let pos = 2 * (Float(i) + 0.5) / Float(w) - 1
      let selected = loop && first >= a && first < b
      if selected { line(pos, 1, [0.04, 0.21, 0.23, 1]) }
      var peak: Float = 0
      if last - first < 128 {
        for k in Int(first)..<min(s.track.pcm.left.count, max(Int(last), Int(first) + 1)) {
          peak = max(peak, abs(s.track.pcm.left[k]), abs(s.track.pcm.right[k]))
        }
      } else {
        for k in Int(first / 128)...min(s.track.peaks.count - 1, Int(last / 128)) {
          peak = max(peak, s.track.peaks[k])
        }
      }
      line(pos, min(0.96, max(0.012, peak)), selected ? green : blue)
    }
    if !overview {
      let grid = s.timing
      let first = grid.index(at: start) ?? 0
      let end = (grid.index(at: start + span - 1) ?? -1) + 1
      if end > first && end - first < w / 8 {
        for beat in grid.beats[first..<end] where beat.sourceFrame >= start {
          line(x(beat.sourceFrame), beat.isDownbeat ? 1 : 0.45, [0.31, 0.44, 0.52, 1])
        }
      }
    }
    for m in s.p.markers where m.sourceFrame >= start && m.sourceFrame < start + span {
      line(
        x(m.sourceFrame), m.tier == .section ? 1 : (m.tier == .bar ? 0.82 : 0.55),
        [0.95, 0.52, 0.75, 1], width: 3)
    }
    if loop { for k in [a, b] { line(x(k), 1, [0.98, 0.71, 0.16, 1], width: 4) } }
    line(x(s.p.anchor), 0.32, [1, 0.42, 0.1, 1], width: 4)
    line(x(playhead), 1, [1, 1, 1, 1], width: 3)
    let buffer = data.withUnsafeBytes {
      device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
    }
    encoder.setRenderPipelineState(pipeline)
    encoder.setVertexBuffer(buffer, offset: 0, index: 0)
    encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: data.count / 2)
    encoder.endEncoding()
    command.present(drawable)
    command.commit()
  }
  private func position(_ event: NSEvent) -> Int64 {
    let fraction = min(
      1, max(0, convert(event.locationInWindow, from: nil).x / max(1, bounds.width)))
    return start + Int64(fraction * Double(span))
  }
  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(nil)
    oldX = event.locationInWindow.x
    let k = position(event)
    dragStart = k
    dragEnd = nil
    scrubbing = event.modifierFlags.contains(.shift)
    draggingHandle = false
    if let p = session?.p, p.loop, !scrubbing {
      let tolerance = Double(span) * 6 / max(1, bounds.width)
      if Double(abs(k - p.a)) < tolerance {
        dragStart = p.b
        draggingHandle = true
      } else if Double(abs(k - p.b)) < tolerance {
        dragStart = p.a
        draggingHandle = true
      }
    }
  }
  override func mouseDragged(with event: NSEvent) {
    if scrubbing {
      session?.seek(position(event))
    } else if draggingHandle || abs(event.locationInWindow.x - oldX) > 3 {
      dragEnd = position(event)
      needsDisplay = true
    }
  }
  override func mouseUp(with event: NSEvent) {
    guard let a = dragStart, let s = session else { return }
    if let b = dragEnd, abs(a - b) >= s.p.minimumLoopFrames {
      s.select(min(a, b), max(a, b))
    } else {
      s.seek(position(event))
    }
    dragStart = nil
    dragEnd = nil
    update(frame: s.frame, project: s.p, zoom: s.zoom)
  }
  override func magnify(with event: NSEvent) {
    if let s = session { s.zoom = min(64, max(1, s.zoom * (1 + event.magnification))) }
  }
}
