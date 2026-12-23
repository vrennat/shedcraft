import AppKit
import Foundation
import ShedCore
import SwiftUI
import Testing

@testable import ShedApp

private actor Outbox: FeedbackTransport {
  var bodies = [Data]()
  var failure: FeedbackError?
  func fail(with error: FeedbackError?) { failure = error }
  func send(_ body: Data) async throws(FeedbackError) {
    if let failure { throw failure }
    bodies.append(body)
  }
}

private func secretProject() throws -> (Project, URL) {
  let dir = FileManager.default.temporaryDirectory.appending(path: "Private Folder \(UUID())")
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  let file = dir.appending(path: "Secret Song Title.wav")
  try Data().write(to: file)
  let source = try AudioSourceRef(
    url: file, hash: String(repeating: "b", count: 64), rate: 48000, frames: 48000 * 215,
    tuning: 0)
  var project = Project(source)
  project.setKey(tonic: 9, minor: true)
  project.bpm = 120.46
  return (project, dir)
}

private let example = FeedbackMetadata(
  appVersion: "0.1.0", build: "7", osVersion: "26.1", hardwareModel: "Mac16,1", screen: .song,
  song: FeedbackSong(seconds: 215, bpm: 120.5, key: "A minor"))

@Test func songDetailsCarryNoNameOrPath() throws {
  let (project, dir) = try secretProject()
  defer { try? FileManager.default.removeItem(at: dir) }
  let song = FeedbackContext.song(project)
  #expect(song == FeedbackSong(seconds: 215, bpm: 120.5, key: "A minor"))
  let metadata = FeedbackMetadata(
    appVersion: "0.1.0", build: "1", osVersion: "26.0", hardwareModel: "Mac16,1", screen: .song,
    song: song)
  let json = try FeedbackPayload(
    installId: UUID(), text: "hi", screenshot: nil, metadata: metadata
  ).preview()
  for leak in ["Secret", "Song Title", "Private Folder", ".wav", "/var", "/Users", dir.path] {
    #expect(!json.contains(leak), "\(leak)")
  }
}

@Test func feedbackUsesDetectedTempo() throws {
  let (original, dir) = try secretProject()
  defer { try? FileManager.default.removeItem(at: dir) }
  var project = original
  let frames = (0..<20).map { Int64($0 * 28_800) }
  try project.replaceGrid(BeatGrid.detected(
    frames, downbeats: [], generator: "beat_this_final0", source: project.primarySource))
  #expect(FeedbackContext.song(project).bpm == 100)
  try project.replaceGrid(BeatGrid.detected(
    [0], downbeats: [], generator: "beat_this_final0", source: project.primarySource))
  #expect(FeedbackContext.song(project).bpm == 120.5)
  try project.replaceGrid(BeatGrid.detected(
    [0, 4800], downbeats: [], generator: "beat_this_final0", source: project.primarySource))
  #expect(FeedbackContext.song(project).bpm == 120.5)
}

@Test func payloadHasTheFieldsTheServerExpects() throws {
  let id = UUID()
  let shot = FeedbackScreenshot(type: .png, data: Data([0x89, 0x50, 0x4e, 0x47]))
  let payload = FeedbackPayload(
    installId: id, text: "  The loop is late.\n ", screenshot: shot, metadata: example)
  let object = try #require(
    try JSONSerialization.jsonObject(with: payload.body()) as? [String: Any])
  #expect(Set(object.keys) == ["schemaVersion", "installId", "text", "screenshot", "metadata"])
  #expect(object["schemaVersion"] as? Int == 1)
  #expect(object["installId"] as? String == id.uuidString.lowercased())
  #expect(object["text"] as? String == "The loop is late.")
  let image = try #require(object["screenshot"] as? [String: Any])
  #expect(image["type"] as? String == "image/png")
  #expect(image["data"] as? String == shot.data.base64EncodedString())
  let meta = try #require(object["metadata"] as? [String: Any])
  #expect(
    Set(meta.keys) == ["appVersion", "build", "osVersion", "hardwareModel", "screen", "song"])
  #expect(meta["screen"] as? String == "song")
  let song = try #require(meta["song"] as? [String: Any])
  #expect(Set(song.keys) == ["seconds", "bpm", "key"])
}

@Test func missingScreenshotAndSongAreNull() throws {
  var home = example
  home.screen = .home
  home.song = nil
  let payload = FeedbackPayload(installId: UUID(), text: "x", screenshot: nil, metadata: home)
  let object = try #require(
    try JSONSerialization.jsonObject(with: payload.body()) as? [String: Any])
  #expect(object["screenshot"] is NSNull)
  #expect((object["metadata"] as? [String: Any])?["song"] is NSNull)
  #expect(home.lines.last?.value == "None open")
}

@Test func feedbackIncludesNullKeyWhenAnalysisHasNotFinished() throws {
  var metadata = example
  metadata.song?.key = nil
  let payload = FeedbackPayload(installId: UUID(), text: "x", screenshot: nil, metadata: metadata)
  let body = try #require(try JSONSerialization.jsonObject(with: payload.body()) as? [String: Any])
  let details = try #require(body["metadata"] as? [String: Any])
  let song = try #require(details["song"] as? [String: Any])
  #expect(song["key"] is NSNull)
}

@Test func previewNamesTheScreenshotInsteadOfSpellingItOut() throws {
  let shot = FeedbackScreenshot(type: .jpeg, data: Data(count: 5000))
  let text = try FeedbackPayload(
    installId: UUID(), text: "x", screenshot: shot, metadata: example
  ).preview()
  #expect(text.contains("<5000 bytes>"))
  #expect(!text.contains(shot.data.base64EncodedString()))
}

@Test func textIsTrimmedAndCapped() {
  let long = String(repeating: "a", count: 6000)
  let payload = FeedbackPayload(installId: UUID(), text: long, screenshot: nil, metadata: example)
  #expect(payload.text.count == FeedbackLimits.textLength)
  #expect(FeedbackPayload(installId: UUID(), text: " \n", screenshot: nil, metadata: example).isEmpty)
}

@Test func screenIsChosenFromWhatShows() {
  #expect(FeedbackContext.screen(song: false, chart: true, roll: true) == .home)
  #expect(FeedbackContext.screen(song: true, chart: true, roll: false) == .chart)
  #expect(FeedbackContext.screen(song: true, chart: false, roll: true) == .pianoRoll)
  #expect(FeedbackContext.screen(song: true, chart: false, roll: false) == .song)
}

@Test func keyNamesWrapAndUseAmericanSpelling() {
  #expect(FeedbackSong.keyName(tonic: 3, isMinor: false) == "Eb major")
  #expect(FeedbackSong.keyName(tonic: -3, isMinor: true) == "A minor")
  #expect(FeedbackSong.keyName(tonic: 14, isMinor: false) == "D major")
}

@Test func theHardwareModelFitsWhatTheServerAccepts() {
  let model = FeedbackContext.hardwareModel()
  #expect(model.wholeMatch(of: /(?:Virtual)?(?:Mac|MacBookAir|MacBookPro|Macmini|MacPro|iMac)\d{1,2},\d{1,2}/) != nil)
}

@Test func statusCodesMapToPlainMessages() {
  #expect(FeedbackError.from(status: 204) == nil)
  #expect(FeedbackError.from(status: 429) == .rateLimited)
  #expect(FeedbackError.from(status: 503) == .rejected)
  #expect(FeedbackError.offline.message == "Couldn't send. Check your connection and try again.")
}

@Test @MainActor func aFailedSendKeepsTheTextAndARetrySucceeds() async throws {
  let outbox = Outbox()
  let model = FeedbackModel(
    metadata: example, capture: nil, installation: UUID(), transport: outbox)
  await model.send()
  #expect(model.phase == .editing)  // nothing to send yet
  model.text = "Please add a metronome volume."
  await outbox.fail(with: .offline)
  await model.send()
  #expect(model.phase == .failed(FeedbackError.offline.message))
  #expect(model.canEdit)
  #expect(model.text == "Please add a metronome volume.")
  await outbox.fail(with: nil)
  await model.send()
  #expect(model.phase == .sent)
  #expect(await outbox.bodies.count == 1)
}

@Test @MainActor func feedbackRequiresExplicitScreenshotOptIn() async throws {
  let outbox = Outbox()
  let shot = FeedbackScreenshot(type: .png, data: Data([1, 2, 3]))
  let model = FeedbackModel(
    metadata: example, capture: (shot, NSImage(size: NSSize(width: 1, height: 1))),
    installation: UUID(), transport: outbox)
  model.text = "x"
  #expect(!model.includeScreenshot)
  await model.send()
  let body = try #require(await outbox.bodies.first)
  let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
  #expect(object["screenshot"] is NSNull)
}

@Test @MainActor func feedbackKeepsTheChosenScreenshotWhileSending() async throws {
  @MainActor final class InFlight: FeedbackTransport {
    weak var form: FeedbackModel?

    func send(_ body: Data) async {
      guard let form else {
        Issue.record("Missing feedback form")
        return
      }
      #expect(form.phase == .sending)
      #expect(!form.canEdit)
      #expect(!form.canSend)
      form.includeScreenshot = false
      #expect(form.includeScreenshot)
      #expect((try? form.payload.body()) == body)
      if let path = ProcessInfo.processInfo.environment["SHED_UI_RENDERS"] {
        let url = URL(fileURLWithPath: path).appending(path: "feedback-sending.png")
        do {
          try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
          try render(FeedbackView(model: form) {}, to: url)
        } catch { Issue.record(error) }
      }
    }
  }

  let transport = InFlight()
  let shot = FeedbackScreenshot(type: .png, data: Data([1, 2, 3]))
  let model = FeedbackModel(
    metadata: example, capture: (shot, NSImage(size: NSSize(width: 1, height: 1))),
    installation: UUID(), transport: transport)
  transport.form = model
  model.text = "The loop handles feel late."
  model.includeScreenshot = true
  await model.send()
  #expect(model.phase == .sent)
}

@Test @MainActor func leavingTheScreenshotOutSendsNone() async throws {
  let outbox = Outbox()
  let shot = FeedbackScreenshot(type: .png, data: Data([1, 2, 3]))
  let model = FeedbackModel(
    metadata: example, capture: (shot, NSImage(size: NSSize(width: 1, height: 1))),
    installation: UUID(), transport: outbox)
  model.text = "x"
  model.includeScreenshot = true
  #expect(model.payload.screenshot == shot)
  model.includeScreenshot = false
  await model.send()
  let body = try #require(await outbox.bodies.first)
  let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
  #expect(object["screenshot"] is NSNull)
}

@Test @MainActor func aLargeCaptureFallsBackToASmallerJpeg() throws {
  let width = 1600, height = 1000
  let bitmap = try #require(
    NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0))
  var seed: UInt64 = 5
  let data = try #require(bitmap.bitmapData)
  for i in 0..<(bitmap.bytesPerRow * height) {
    seed = 6_364_136_223_846_793_005 &* seed &+ 1
    data[i] = UInt8(truncatingIfNeeded: seed >> 56)
  }
  let shot = try #require(FeedbackCapture.encode(bitmap, limit: 300_000))
  #expect(shot.type == .jpeg && shot.data.count <= 300_000)
  #expect(shot.data.starts(with: [0xff, 0xd8, 0xff]))
  let small = try #require(FeedbackCapture.encode(bitmap, limit: 20_000_000))
  #expect(small.type == .png && small.data.starts(with: [0x89, 0x50]))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SHED_UI_RENDERS"] != nil))
@MainActor func feedbackSheetRender() async throws {
  _ = NSApplication.shared
  let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SHED_UI_RENDERS"]))
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  let image = NSImage(size: NSSize(width: 1160, height: 740), flipped: false) { rect in
    NSColor.darkGray.setFill()
    rect.fill()
    return true
  }
  let shot = FeedbackScreenshot(type: .png, data: Data([0x89]))
  for (name, text, failed) in [("empty", "", false), ("filled", "The loop handles feel late.", true)] {
    let model = FeedbackModel(
      metadata: example, capture: (shot, image), installation: UUID(), transport: Outbox())
    model.text = text
    if failed {
      let outbox = Outbox()
      await outbox.fail(with: .offline)
      let failing = FeedbackModel(
        metadata: example, capture: (shot, image), installation: UUID(), transport: outbox)
      failing.text = text
      failing.includeScreenshot = true
      await failing.send()
      try render(FeedbackView(model: failing) {}, to: folder.appending(path: "feedback-\(name).png"))
    } else {
      try render(FeedbackView(model: model) {}, to: folder.appending(path: "feedback-\(name).png"))
    }
  }
}

@MainActor private func render(_ view: some View, to url: URL) throws {
  let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
  host.appearance = NSAppearance(named: .darkAqua)
  let size = host.fittingSize
  host.frame = NSRect(origin: .zero, size: size)
  let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
  window.appearance = host.appearance
  window.contentView = host
  host.layoutSubtreeIfNeeded()
  let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
  host.cacheDisplay(in: host.bounds, to: bitmap)
  try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
}
