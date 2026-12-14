import AVFoundation
import CoreAudio
import SwiftUI
import WebKit

struct VideoLink {
  let id: String
  init?(_ text: String) {
    guard let url = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
      url.scheme == "https", url.user == nil, url.password == nil, url.port == nil,
      let host = url.host?.lowercased()
    else { return nil }
    let parts = url.path.split(separator: "/")
    let candidate: String?
    switch host {
    case "youtu.be" where parts.count == 1:
      candidate = String(parts[0])
    case "youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com":
      if url.path == "/watch" {
        candidate = url.queryItems?.first { $0.name == "v" }?.value
      } else if parts.count == 2 && ["shorts", "embed", "live"].contains(String(parts[0])) {
        candidate = String(parts[1])
      } else {
        return nil
      }
    default: return nil
    }
    guard let candidate, candidate.wholeMatch(of: /[a-zA-Z0-9_-]{11}/) != nil else { return nil }
    id = candidate
  }

  var html: String {
    """
    <!doctype html><style>body{margin:0;background:black}iframe{display:block;width:100%;height:100vh}</style>
    <div id="player"></div>
    <script>
    let player, ready=false, failure=0;
    function onYouTubeIframeAPIReady(){
      player=new YT.Player('player',{videoId:'\(id)',events:{
        onReady:()=>ready=true,onError:e=>failure=e.data
      }});
    }
    function statusReport(){
      if(failure) return [failure];
      if(!ready) return [];
      return [0,player.getPlayerState(),player.getCurrentTime(),player.getDuration(),
              player.getPlaybackRate(),player.getAvailablePlaybackRates()];
    }
    </script><script src="https://www.youtube.com/iframe_api"></script>
    """
  }
}

struct VideoLoop: Equatable {
  var a = 0.0, b = 0.0
  var enabled = false
  var valid: Bool { b - a >= 0.25 }
  func shouldWrap(time: Double, state: Int) -> Bool {
    enabled && valid && (state == 1 || state == 0) && time >= b - 0.001
  }
}

struct SilenceDetector {
  private var previous: VideoLoop?
  mutating func sample(_ db: Float, now: Double, time: Double, loop: VideoLoop) -> Bool {
    if loop != previous || !loop.enabled || time < loop.a || time >= loop.b {
      self = SilenceDetector()
      previous = loop
    }
    guard loop.enabled, time >= loop.a, time < loop.b else { return false }
    return update(db: db, now: now)
  }
  private var attacks = 0
  private var loud = false
  private var quietSince: Double?
  mutating func update(db: Float, now: Double) -> Bool {
    if db > -32 {
      if !loud { attacks += 1 }
      loud = true
      quietSince = nil
    } else if db < -42 {
      loud = false
      if quietSince == nil { quietSince = now }
      if attacks >= 2, let since = quietSince, now - since >= 0.8 {
        self = SilenceDetector()
        return true
      }
    }
    return false
  }
}

// Poll only hardware microphone channel levels. No sample delegate,
// playback tap, file output or system audio input.
actor VideoMeter {
  private let capture = AVCaptureSession()
  private let output = AVCaptureAudioDataOutput()
  func start() throws {
    guard let device = AVCaptureDevice.default(for: .audio),
      [
        kAudioDeviceTransportTypeBuiltIn, kAudioDeviceTransportTypeUSB,
        kAudioDeviceTransportTypeThunderbolt, kAudioDeviceTransportTypeBluetooth,
        kAudioDeviceTransportTypeBluetoothLE,
      ].contains(UInt32(bitPattern: device.transportType))
    else { throw CocoaError(.featureUnsupported) }
    let input = try AVCaptureDeviceInput(device: device)
    guard capture.canAddInput(input) else { throw CocoaError(.featureUnsupported) }
    capture.addInput(input)
    guard capture.canAddOutput(output) else { throw CocoaError(.featureUnsupported) }
    capture.addOutput(output)
    capture.startRunning()
    guard capture.isRunning, level() != nil else {
      capture.stopRunning()
      throw CocoaError(.featureUnsupported)
    }
  }
  func level() -> Float? {
    output.connection(with: .audio)?.audioChannels.map(\.averagePowerLevel).max()
  }
  func stop() { capture.stopRunning() }
}

/// The embedded page never gets the microphone or camera.
private final class DenyCapture: NSObject, WKUIDelegate {
  func webView(
    _ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
    initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType
  ) async -> WKPermissionDecision { .deny }
}

@MainActor @Observable final class VideoPractice {
  let web: WKWebView
  @ObservationIgnored private let denyCapture = DenyCapture()
  var link = ""
  var message = "Paste a YouTube link to load the official player."
  var ready = false
  var playing = false
  var buffering = false
  var time = 0.0
  var duration = 0.0
  var speed = 1.0
  var rates = [1.0]
  var loop = VideoLoop()
  var markers = [Double]()
  var bpm = 100
  var beats = 0
  var count = 0
  var microphone = false
  @ObservationIgnored private var polling: Task<Void, Never>?
  @ObservationIgnored private var counting: Task<Void, Never>?
  @ObservationIgnored private var metering: Task<Void, Never>?
  @ObservationIgnored private var detector = SilenceDetector()
  @ObservationIgnored private var wrapping = false

  init() {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    web = WKWebView(frame: .zero, configuration: config)
    web.uiDelegate = denyCapture
  }
  func close() {
    polling?.cancel()
    cancelCount()
    disarm()
    web.stopLoading()
    web.loadHTMLString("", baseURL: nil)
    ready = false
    playing = false
    buffering = false
  }
  func load() {
    guard let video = VideoLink(link) else {
      message = "Use an HTTPS YouTube video link."
      return
    }
    close()
    loop = VideoLoop()
    markers = []
    time = 0
    duration = 0
    wrapping = false
    message = "Loading YouTube…"
    let identifier = Bundle.main.bundleIdentifier ?? "org.shedcraft.macos"
    web.loadHTMLString(video.html, baseURL: URL(string: "https://\(identifier)/"))
    polling = Task { [weak self] in
      var attempts = 0
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(80))
        guard let self, !Task.isCancelled else { return }
        let result = try? await web.evaluateJavaScript("statusReport()")
        guard !Task.isCancelled else { return }
        guard let status = result as? [Any], let error = status.first as? Int else {
          attempts += 1
          if attempts >= 250 {
            close()
            message = "Player unavailable. Check your connection and reload."
            return
          }
          continue
        }
        attempts = 0
        guard error == 0 else {
          message = "YouTube player error \(error). Try another video."
          ready = false
          disarm()
          cancelCount()
          return
        }
        guard status.count == 6, let state = status[1] as? Int,
          let current = status[2] as? Double, let length = status[3] as? Double,
          let rate = status[4] as? Double, let available = status[5] as? [Double]
        else { continue }
        if !ready {
          message = ""
          ready = true
        }
        time = current
        duration = length
        speed = rate
        rates = available.filter { (0.25...2).contains($0) }
        playing = state == 1
        buffering = state == 3
        if state != 1 || time < loop.a || time >= loop.b { detector = SilenceDetector() }
        if time < loop.b { wrapping = false }
        if !wrapping && count == 0 && loop.shouldWrap(time: time, state: state) {
          wrapping = true
          restart()
        }
      }
    }
  }
  private func command(_ script: String) {
    guard ready else { return }
    web.evaluateJavaScript("player." + script, completionHandler: nil)
  }
  func seek(_ position: Double) {
    guard position.isFinite else { return }
    cancelCount()
    detector = SilenceDetector()
    command("seekTo(\(max(0,min(duration,position))),true)")
  }
  func changeSpeed(_ value: Double) {
    if rates.contains(value) { command("setPlaybackRate(\(value))") }
  }
  func toggle() {
    if playing || buffering || count > 0 {
      cancelCount()
      command("pauseVideo()")
    } else {
      command("playVideo()")
    }
  }
  private func cancelCount() {
    counting?.cancel()
    count = 0
  }
  func restart() {
    command("pauseVideo()")
    seek(loop.enabled ? loop.a : 0)
    guard beats > 0 else {
      command("playVideo()")
      return
    }
    count = beats
    counting = Task {
      while count > 0 {
        NSSound.beep()
        try? await Task.sleep(for: .seconds(60.0 / Double(bpm)))
        guard !Task.isCancelled else { return }
        count -= 1
      }
      command("playVideo()")
    }
  }
  func disarm() {
    metering?.cancel()
    microphone = false
    detector = SilenceDetector()
  }
  func arm() {
    guard loop.enabled, loop.valid, !microphone else { return }
    MicLease.shared.claim(self) { [weak self] in self?.disarm() }
    microphone = true
    metering = Task {
      let meter = VideoMeter()
      do {
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
          throw CocoaError(.fileReadNoPermission)
        }
        try Task.checkCancellation()
        try await meter.start()
        while !Task.isCancelled {
          try await Task.sleep(for: .milliseconds(40))
          guard let db = await meter.level() else { throw CocoaError(.featureUnsupported) }
          if !Task.isCancelled, playing, count == 0,
            detector.sample(db, now: ProcessInfo.processInfo.systemUptime, time: time, loop: loop)
          {
            restart()
          }
        }
      } catch {
        if !Task.isCancelled {
          message = "Choose a hardware microphone and allow microphone access."
          microphone = false
        }
      }
      await meter.stop()
    }
  }
}
