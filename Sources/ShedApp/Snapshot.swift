import AppKit
import CoreImage
import MetalKit

enum SnapshotError: Error { case failed }

private func need<T>(_ value: T?) throws -> T {
  guard let value else { throw SnapshotError.failed }
  return value
}

// cacheDisplay omits CAMetalLayers. Reuse the live encoder with a texture target.
@MainActor func captureWaves(in view: NSView, root: NSView, into bitmap: NSBitmapImageRep)
  throws
{
  if let trace = view as? SpectrumTraceView, let layer = trace.layer,
    let graphics = NSGraphicsContext(bitmapImageRep: bitmap)
  {
    var rect = trace.convert(trace.bounds, to: root)
    if root.isFlipped { rect.origin.y = root.bounds.height - rect.maxY }
    graphics.cgContext.translateBy(x: rect.minX, y: rect.minY)
    layer.render(in: graphics.cgContext)
  }
  guard let wave = view as? WaveView else {
    for child in view.subviews { try captureWaves(in: child, root: root, into: bitmap) }
    return
  }
  let device = try need(wave.device)
  let size = wave.bounds.size
  let desc = MTLTextureDescriptor.texture2DDescriptor(
    pixelFormat: wave.colorPixelFormat,
    width: Int(size.width), height: Int(size.height), mipmapped: false)
  desc.usage = [.renderTarget, .shaderRead]
  let texture = try need(device.makeTexture(descriptor: desc))
  let pass = MTLRenderPassDescriptor()
  pass.colorAttachments[0].texture = texture
  pass.colorAttachments[0].clearColor = wave.clearColor
  pass.colorAttachments[0].loadAction = .clear
  pass.colorAttachments[0].storeAction = .store
  let command = try need(device.makeCommandQueue()?.makeCommandBuffer())
  let encoder = try need(command.makeRenderCommandEncoder(descriptor: pass))
  wave.encode(encoder, size: size)
  encoder.endEncoding()
  command.commit()
  command.waitUntilCompleted()
  if command.status != .completed { throw SnapshotError.failed }
  let image = try need(
    CIImage(mtlTexture: texture, options: [.colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!]))
  let context = CIContext(mtlDevice: device)
  let cgImage = try need(context.createCGImage(image, from: image.extent))
  var rect = wave.convert(wave.bounds, to: root)
  if root.isFlipped { rect.origin.y = root.bounds.height - rect.maxY }
  let graphics = try need(NSGraphicsContext(bitmapImageRep: bitmap))
  graphics.cgContext.draw(cgImage, in: rect)
  // The cursor is a view above the Metal layer, which the image above covered.
  guard !wave.cursor.isHidden else { return }
  var cursor = wave.cursor.convert(wave.cursor.bounds, to: root)
  if root.isFlipped { cursor.origin.y = root.bounds.height - cursor.maxY }
  graphics.cgContext.setFillColor(red: 1, green: 0.59, blue: 0.28, alpha: 1)
  graphics.cgContext.fill(cursor)
}

