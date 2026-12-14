import MetalKit
import ShedAnalysis
import ShedCore
import SwiftUI

struct Wave: NSViewRepresentable {
  let s: Session
  let overview: Bool
  var roll = false
  var spectrum: Spectrum?
  var notes = [PitchNote]()
  func makeNSView(context: Context) -> WaveView {
    let view = WaveView(frame: .zero, device: MTLCreateSystemDefaultDevice())
    view.configure(s, overview: overview)
    return view
  }
  func updateNSView(_ view: WaveView, context: Context) {
    view.roll = roll
    view.spectrum = spectrum
    view.notes = notes
    view.update(frame: s.frame, project: s.p, zoom: s.zoom, pinned: s.pinnedWave)
  }
}

final class WaveView: MTKView {
  var roll = false
  var spectrum: Spectrum?
  var notes = [PitchNote]()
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
    setAccessibilityHelp("Use brackets to step by bar, I and O to set loop points, L to toggle looping.")
    setAccessibilityCustomActions([
      NSAccessibilityCustomAction(name: "Previous bar") { [weak editor] in
        editor?.perform(.back)
        return editor != nil
      },
      NSAccessibilityCustomAction(name: "Next bar") { [weak editor] in
        editor?.perform(.forward)
        return editor != nil
      }
    ])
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
  func update(frame: Int64, project: Project, zoom: Double, pinned: WavePage? = nil) {
    playhead = frame
    setAccessibilityRole(.image)
    if roll {
      setAccessibilityLabel("Piano roll, A0 to C8")
      let sounding = notes.filter { $0.start <= frame && frame < $0.end }
      let keys = sounding.map {
        ["C", "C sharp", "D", "D sharp", "E", "F", "F sharp", "G", "G sharp", "A", "A sharp", "B"][
          $0.key % 12] + String($0.key / 12 - 1)
      }
      setAccessibilityValue("\(notes.count) notes. " + keys.joined(separator: ", "))
    } else {
      setAccessibilityValue(
        String(
          format: "%.2f seconds, %.1f times zoom", Double(frame) / project.primarySource.sampleRate,
          overview ? 1 : zoom))
    }
    if dragStart == nil {
      let page =
        overview
        ? WavePage(frame, project.primarySource.frameCount, 1)
        : pinned ?? WavePage(frame, project.primarySource.frameCount, zoom)
      start = page.start
      span = page.span
    }
    needsDisplay = true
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
    guard let s = session, let device, let pipeline else { return }
    let w = max(1, Int(size.width))
    var data = [SIMD4<Float>]()
    data.reserveCapacity(w * 4 + 256)
    func x(_ frame: Int64) -> Float { WavePage.metalX(frame, start: start, span: span) }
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
    let blue: SIMD4<Float> = [0.34, 0.62, 0.80, 1]
    let green: SIMD4<Float> = [0.21, 0.75, 0.64, 1]
    if roll {
      if let spectrum {
        for pixel in 0..<w {
          let time = start + Int64(pixel) * span / Int64(w)
          let index = min(spectrum.columns.count - 1, Int((time + spectrum.hop / 2) / spectrum.hop))
          let column = spectrum.columns[index]
          let pos = 2 * (Float(pixel) + 0.5) / Float(w) - 1
          for key in 0..<88 where column[key] > 0.0005 {
            let intensity = min(1, max(0, (log10(column[key]) + 3.3) / 3))
            let color: SIMD4<Float> = [
              0.06 + 0.2 * intensity, 0.1 + 0.6 * intensity, 0.13 + 0.8 * intensity, 1,
            ]
            let y = Float(key) / 44 - 1
            data.append([pos, y, 0, 1])
            data.append(color)
            data.append([pos, y + 1 / 44, 0, 1])
            data.append(color)
          }
        }
      }
      for note in notes where note.end > start && note.start < start + span {
        let count = Int64(note.bends.count)
        for j in note.bends.indices {
          let t = note.start + (note.end - note.start) * Int64(j) / count
          let next = note.start + (note.end - note.start) * Int64(j + 1) / count
          if next < start || t >= start + span { continue }
          let y = (Float(note.key) - 20.5 + Float(note.bends[j]) / 3) / 44 - 1
          for dy: Float in [0, 2 / Float(max(1, size.height))] {
            data.append([x(t), y + dy, 0, 1])
            data.append([1, 0.8, 0.25, 1])
            data.append([x(next), y + dy, 0, 1])
            data.append([1, 0.8, 0.25, 1])
          }
        }
      }
    } else {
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
    }
    if !overview {
      let grid = s.timing
      let first = grid.index(at: start) ?? 0
      let end = (grid.index(at: start + span - 1) ?? -1) + 1
      if end > first {
        for beat in grid.beats[first..<end] where beat.sourceFrame >= start {
          if !beat.isDownbeat && end - first >= w / 8 { continue }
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
    let cursor = x(playhead)
    line(cursor - 4 / Float(w), 1, [0.08, 0.10, 0.12, 1], width: 5)
    line(cursor - 2 / Float(w), 1, [1, 0.59, 0.28, 1], width: 3)
    let buffer = data.withUnsafeBytes {
      device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
    }
    encoder.setRenderPipelineState(pipeline)
    encoder.setVertexBuffer(buffer, offset: 0, index: 0)
    encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: data.count / 2)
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
    if !overview, let s = session { s.pinnedWave = WavePage(playhead, s.length, s.zoom) }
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
    } else if draggingHandle || abs(event.locationInWindow.x - oldX) > 6 {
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
    if !overview { s.pinnedWave = nil }
    dragStart = nil
    dragEnd = nil
    update(frame: s.frame, project: s.p, zoom: s.zoom)
  }
  override func magnify(with event: NSEvent) {
    if let s = session { s.zoom = min(64, max(1, s.zoom * (1 + event.magnification))) }
  }
}

struct WavePage {
  let span, start: SourceFrame
  init(_ frame: SourceFrame, _ length: SourceFrame, _ zoom: Double) {
    span = max(1, Int64(Double(length) / zoom))
    let page = max(1, span / 2)
    start = min(length - span, max(0, (frame - span / 4) / page * page))
  }
  static func metalX(_ frame: Int64, start: Int64, span: Int64) -> Float {
    2 * Float(frame - start) / Float(span) - 1
  }
  func x(_ frame: SourceFrame, _ width: CGFloat) -> CGFloat {
    CGFloat(frame - start) / CGFloat(span) * width
  }
  func position(_ x: CGFloat, _ width: CGFloat) -> SourceFrame {
    start + Int64((min(1, max(0, x / max(1, width))) * CGFloat(span)).rounded())
  }
}

struct SectionStrip: View {
  @Environment(\.colorScheme) private var scheme
  let s: Session
  var body: some View {
    GeometryReader { geo in
      let page = WavePage(0, s.length, 1)
      let width = geo.size.width
      ZStack(alignment: .leading) {
        ForEach(s.p.sections) { section in
          let x = page.x(section.startFrame, width)
          let tint = Color.section(section, in: s.p)
          let current = section.startFrame <= s.frame && s.frame < section.endFrame
          let selected = s.p.loop && s.p.a == section.startFrame && s.p.b == section.endFrame
          Button {
            s.select(section.startFrame, section.endFrame)
          } label: {
            Text(section.label).font(.callout.bold()).lineLimit(1)
              .foregroundStyle(current ? (scheme == .dark ? Color.black : .white) : tint)
              .frame(width: max(0, page.x(section.endFrame, width) - x - 1), height: 24)
              .background(current ? tint : tint.opacity(0.14))
              .overlay(alignment: .bottom) {
                if selected { Rectangle().fill(Color.signal).frame(height: 3) }
              }
              .clipped().contentShape(Rectangle())
          }.buttonStyle(.plain).tip("Section \(section.label)", "Click to loop this part.").offset(x: x)
        }
      }.frame(width: width, alignment: .leading)
    }.frame(height: 24)
  }
}

struct BarRuler: View {
  let s: Session
  @State private var moving: BeatAnchor?
  @State private var preview: SourceFrame = 0
  @GestureState private var dragging = false
  var body: some View {
    GeometryReader { geo in
      let page = s.pinnedWave ?? WavePage(s.frame, s.length, s.zoom)
      let width = geo.size.width
      let bars = s.timing.beats.filter {
        $0.isDownbeat && $0.barNumber > 0 && $0.sourceFrame >= page.start
          && $0.sourceFrame < page.start + page.span
      }
      let cursor = page.x(s.frame, width)
      Canvas { context, _ in
        var right: CGFloat = -1
        for bar in bars where bar != moving {
          let x = page.x(bar.sourceFrame, width)
          let color = bar.isUserLocked ? Color.cue : .ink
          context.fill(Path(CGRect(x: x, y: 3, width: 1, height: 21)), with: .color(color))
          if x > right {
            let label = Text(String(bar.barNumber)).font(.caption.monospacedDigit())
              .foregroundColor(color)
            context.draw(label, at: CGPoint(x: x + 4, y: 12), anchor: .leading)
            right = x + 32
          }
        }
        // Flags that would collide share the first one's label and a count.
        var flags = [(x: CGFloat, label: String, more: Int)]()
        var edge = -CGFloat.infinity
        for m in s.p.markers.sorted(by: { $0.sourceFrame < $1.sourceFrame })
        where m.sourceFrame >= page.start && m.sourceFrame < page.start + page.span {
          let x = page.x(m.sourceFrame, width)
          if x < edge {
            flags[flags.count - 1].more += 1
          } else {
            flags.append((x, m.label, 0))
            let size = context.resolve(Text(m.label).font(.caption.bold()))
              .measure(in: CGSize(width: width, height: 24))
            edge = x + size.width + 36
          }
        }
        for flag in flags {
          let text = flag.more > 0 ? "\(flag.label) +\(flag.more)" : flag.label
          let label = context.resolve(Text(text).font(.caption.bold()).foregroundColor(.black))
          let size = label.measure(in: CGSize(width: width, height: 24))
          context.fill(
            Path(roundedRect: CGRect(x: flag.x, y: 3, width: size.width + 8, height: 18),
              cornerRadius: 3),
            with: .color(Color(red: 0.95, green: 0.52, blue: 0.75)))
          context.draw(label, at: CGPoint(x: flag.x + 4, y: 12), anchor: .leading)
        }
        var needle = Path()
        needle.move(to: CGPoint(x: cursor - 5, y: 18))
        needle.addLine(to: CGPoint(x: cursor + 5, y: 18))
        needle.addLine(to: CGPoint(x: cursor, y: 24))
        needle.closeSubpath()
        context.fill(needle, with: .color(.signal))
        if let moving {
          let x = page.x(preview, width)
          context.fill(Path(CGRect(x: x, y: 0, width: 3, height: 24)), with: .color(.orange))
          context.draw(
            Text("\(moving.barNumber)").bold().foregroundColor(.orange),
            at: CGPoint(x: x + 5, y: 12), anchor: .leading)
        }
      }
      .background(Color.console)
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 2)
          .updating($dragging) { _, active, _ in active = true }
          .onChanged { drag in
            if moving == nil {
              func distance(_ beat: BeatAnchor) -> CGFloat {
                abs(page.x(beat.sourceFrame, width) - drag.startLocation.x)
              }
              guard let bar = bars.min(by: { distance($0) < distance($1) }),
                distance(bar) <= 12
              else { return }
              moving = bar
              s.pinnedWave = page
            }
            preview = min(s.length - 1, page.position(drag.location.x, width))
          }
          .onEnded { drag in
            if let moving, s.timing.beats.contains(moving) {
              s.lockBar(
                moving.barNumber, at: min(s.length - 1, page.position(drag.location.x, width)))
            }
          }
      )
      .onChange(of: dragging) {
        if !dragging {
          moving = nil
          s.pinnedWave = nil
        }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Barlines")
      .accessibilityValue("\(bars.count) visible")
      .accessibilityAction(named: "Lock nearest visible bar at playhead") {
        if let bar = bars.min(by: { abs($0.sourceFrame - s.frame) < abs($1.sourceFrame - s.frame) }) {
          s.lockBar(bar.barNumber, at: s.frame)
        }
      }
      .tip("Bar lines", "Drag one to move and lock it. Zoom in when bars are close together.")
    }.frame(height: 24)
  }
}
