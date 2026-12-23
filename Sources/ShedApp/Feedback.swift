import AppKit
import Foundation
import ShedCore

/// Gathers what a feedback message carries. Nothing here reads a file name or path.
enum FeedbackContext {
  static func screen(song: Bool, chart: Bool, roll: Bool) -> FeedbackScreen {
    guard song else { return .home }
    return chart ? .chart : roll ? .pianoRoll : .song
  }

  /// Length, tempo and the key at the start of the song.
  static func song(_ project: Project) -> FeedbackSong {
    let rate = project.primarySource.sampleRate
    let seconds = rate > 0 ? Int((Double(project.primarySource.frameCount) / rate).rounded()) : 0
    let key = project.keys.first.map {
      FeedbackSong.keyName(tonic: $0.tonicPitchClass, isMinor: $0.isMinor)
    }
    // The feedback service accepts only 20–400 BPM, even for irregular detected grids.
    var bpm = project.bpm
    if let grid = project.beatGrid, grid.generatorID != "manual",
      let detected = grid.typicalBPM(rate: rate), (20...400).contains(detected)
    {
      bpm = detected
    }
    return FeedbackSong(seconds: seconds, bpm: bpm, key: key)
  }

  @MainActor static func metadata(of session: Session?) -> FeedbackMetadata {
    let info = Bundle.main.infoDictionary
    let version = ProcessInfo.processInfo.operatingSystemVersion
    return FeedbackMetadata(
      appVersion: info?["CFBundleShortVersionString"] as? String ?? "0.0",
      build: info?["CFBundleVersion"] as? String ?? "0",
      osVersion: "\(version.majorVersion).\(version.minorVersion)"
        + (version.patchVersion > 0 ? ".\(version.patchVersion)" : ""),
      hardwareModel: hardwareModel(),
      screen: screen(
        song: session != nil, chart: session?.chartVisible ?? false,
        roll: session?.rollVisible ?? false),
      song: session.map { song($0.p) })
  }

  static func hardwareModel() -> String {
    var size = 0
    sysctlbyname("hw.model", nil, &size, nil, 0)
    var bytes = [CChar](repeating: 0, count: size)
    guard size > 0, sysctlbyname("hw.model", &bytes, &size, nil, 0) == 0 else { return "Mac0,0" }
    return String(decoding: bytes.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
  }

  /// The configured feedback address. Empty in builds with no server.
  static var endpoint: URL? {
    let text = Bundle.main.object(forInfoDictionaryKey: "ShedFeedbackURL") as? String ?? ""
    return text.isEmpty ? nil : URL(string: text)
  }
}

/// A picture of this app's own window content, taken before the sheet opens.
/// Metal views are drawn separately because `cacheDisplay` skips them.
enum FeedbackCapture {
  @MainActor static func screenshot(of window: NSWindow) -> (FeedbackScreenshot, NSImage)? {
    guard let view = window.contentView,
      let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
    else { return nil }
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try? captureWaves(in: view, root: view, into: bitmap)
    guard let shot = encode(bitmap), let image = NSImage(data: shot.data) else { return nil }
    return (shot, image)
  }

  /// PNG when it fits, else a smaller JPEG.
  static func encode(_ bitmap: NSBitmapImageRep, limit: Int = FeedbackLimits.screenshotBytes)
    -> FeedbackScreenshot?
  {
    if let png = bitmap.representation(using: .png, properties: [:]), png.count <= limit {
      return FeedbackScreenshot(type: .png, data: png)
    }
    var scale = 1.0
    while scale > 0.2 {
      if let scaled = resized(bitmap, by: scale),
        let jpeg = scaled.representation(using: .jpeg, properties: [.compressionFactor: 0.7]),
        jpeg.count <= limit
      {
        return FeedbackScreenshot(type: .jpeg, data: jpeg)
      }
      scale *= 0.7
    }
    return nil
  }

  private static func resized(_ bitmap: NSBitmapImageRep, by scale: Double) -> NSBitmapImageRep? {
    let width = max(1, Int(Double(bitmap.pixelsWide) * scale))
    let height = max(1, Int(Double(bitmap.pixelsHigh) * scale))
    guard
      let out = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0),
      let context = NSGraphicsContext(bitmapImageRep: out), let image = bitmap.cgImage
    else { return nil }
    context.cgContext.interpolationQuality = .high
    context.cgContext.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return out
  }
}

@MainActor @Observable final class FeedbackModel {
  enum Phase: Equatable { case editing, sending, sent, failed(String) }

  var text = ""
  private var screenshotSelected = false
  var includeScreenshot: Bool {
    get { screenshotSelected }
    set {
      guard canEdit, screenshot != nil else { return }
      screenshotSelected = newValue
    }
  }
  private(set) var phase = Phase.editing
  let metadata: FeedbackMetadata
  let screenshot: FeedbackScreenshot?
  let preview: NSImage?
  private let installation: UUID
  private let transport: any FeedbackTransport

  init(
    metadata: FeedbackMetadata, capture: (FeedbackScreenshot, NSImage)?, installation: UUID,
    transport: any FeedbackTransport
  ) {
    self.metadata = metadata
    screenshot = capture?.0
    preview = capture?.1
    self.installation = installation
    self.transport = transport
  }

  var payload: FeedbackPayload {
    FeedbackPayload(
      installId: installation, text: text, screenshot: includeScreenshot ? screenshot : nil,
      metadata: metadata)
  }
  var canEdit: Bool { phase != .sending && phase != .sent }
  var canSend: Bool { canEdit && !payload.isEmpty }

  func send() async {
    guard canSend else { return }
    phase = .sending
    do {
      try await transport.send(payload.body())
      phase = .sent
    } catch let error as FeedbackError {
      // The text stays, so a retry loses nothing.
      phase = .failed(error.message)
    } catch {
      phase = .failed(FeedbackError.rejected.message)
    }
  }
}
