import SwiftUI
import WebKit

final class VideoWindow: NSWindow {
  private let practice = VideoPractice()
  init() {
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 720),
      styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false
    )
    title = "Shedcraft · YouTube"
    isReleasedWhenClosed = false
    minSize = NSSize(width: 800, height: 560)
    contentView = NSHostingView(rootView: VideoDeck(video: practice))
    center()
  }
  override func close() {
    practice.close()
    super.close()
  }
}

private struct PlayerView: NSViewRepresentable {
  let web: WKWebView
  func makeNSView(context: Context) -> WKWebView { web }
  func updateNSView(_ view: WKWebView, context: Context) {}
}

private struct VideoDeck: View {
  @Bindable var video: VideoPractice
  var body: some View {
    VStack(spacing: 12) {
      HStack {
        TextField("YouTube link", text: $video.link).onSubmit { video.load() }
        Button("Load video") { video.load() }.buttonStyle(.borderedProminent)
      }
      if !video.message.isEmpty { Text(video.message) }
      PlayerView(web: video.web).frame(minWidth: 480, minHeight: 270)
      VStack(spacing: 10) {
        transport
        HStack {
          Button("Set A") { video.loop.a = video.time }.keyboardShortcut("i", modifiers: [])
          Button("Set B") { video.loop.b = video.time }.keyboardShortcut("o", modifiers: [])
          Text(String(format: "%.2f – %.2f s", video.loop.a, video.loop.b)).monospacedDigit()
          Toggle("Loop", isOn: $video.loop.enabled).disabled(!video.loop.valid)
            .keyboardShortcut("l", modifiers: [])
          Spacer()
          Button("Add marker") { video.markers.append(video.time) }.keyboardShortcut(
            "m", modifiers: [])
          Menu("Jump to marker") {
            ForEach(video.markers.indices, id: \.self) { i in
              Button(String(format: "%d · %.2f s", i + 1, video.markers[i])) {
                video.seek(video.markers[i])
              }
            }
          }.disabled(video.markers.isEmpty).frame(width: 150)
        }
        HStack {
          Button("Restart") { video.restart() }.keyboardShortcut(.delete, modifiers: [])
          Picker("Count-in", selection: $video.beats) {
            Text("Off").tag(0)
            ForEach(1...4, id: \.self) { Text("\($0)").tag($0) }
          }.frame(width: 130)
          Stepper("\(video.bpm) BPM", value: $video.bpm, in: 30...300)
          Text(video.count > 0 ? "\(video.count)" : "").font(.title.bold()).frame(width: 34)
          Spacer()
          Toggle(
            "Mic auto-restart",
            isOn: Binding(
              get: { video.microphone },
              set: { enabled in
                if enabled { video.arm() } else { video.disarm() }
              })
          ).keyboardShortcut("l", modifiers: [.command, .shift]).disabled(!video.loop.enabled)
        }
        Text(
          "Use headphones with mic restart. It listens for a pause after two attacks, without stem gating."
        )
        .font(.callout)
      }.disabled(!video.ready)
      Divider()
      HStack {
        Text(
          "Pitch shift, stems, drum lock, beats, chords and waveforms require a local recording.")
        if let helper = URL(string: "https://github.com/yt-dlp/yt-dlp") {
          Link("yt-dlp helper", destination: helper)
        }
      }.font(.callout)
    }.padding(18)
      .onChange(of: video.loop.valid) { if !video.loop.valid { video.loop.enabled = false } }
      .onChange(of: video.loop.enabled) { if !video.loop.enabled { video.disarm() } }
  }

  private var transport: some View {
    HStack {
      Button(video.playing || video.buffering || video.count > 0 ? "Pause" : "Play") { video.toggle() }
        .keyboardShortcut(.space, modifiers: [])
      Slider(
        value: Binding(get: { video.time }, set: { video.seek($0) }), in: 0...max(1, video.duration)
      )
      .accessibilityLabel("Video position").accessibilityValue("\(Int(video.time)) seconds")
      Text(String(format: "%.1f s", video.time)).monospacedDigit()
      Picker("Speed", selection: Binding(get: { video.speed }, set: { video.changeSpeed($0) })) {
        ForEach(video.rates, id: \.self) { speed in
          Text(String(format: "%g×", speed)).tag(speed)
        }
      }.frame(width: 145)
    }
  }
}
