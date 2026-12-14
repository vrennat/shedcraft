import ShedCore
import SwiftUI

struct Rack: View {
  @Bindable var s: Session
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        Mixer(s: s)
        Divider()
        PracticeControls(s: s)
        Divider()
        Equalizer(s: s)
        Divider()
        SpeedTrainer(s: s)
        Divider()
        Menu(s.learning == nil ? "MIDI learn…" : "Cancel · press pedal") {
          if s.learning != nil { Button("Cancel") { s.learning = nil } }
          ForEach(Action.allCases, id: \.self) { action in
            Button(action.rawValue) { s.learning = action }
          }
        }
        if let action = s.learning { Text("Press a note or CC for \(action.rawValue).") }
      }.padding(16).tint(Color("AccentColor"))
    }.frame(minWidth: 250, idealWidth: 270)
  }
}

struct Equalizer: View {
  let s: Session
  private static let bands = [
    ("80", "80 hertz"), ("250", "250 hertz"), ("1k", "1 kilohertz"), ("4k", "4 kilohertz"),
    ("12k", "12 kilohertz"),
  ]
  var body: some View {
    SidebarHeader(title: "Equalizer") {
      Button("Flat") { s.edit { $0.eq = Array(repeating: 0, count: 5) } }
        .controlSize(.small).disabled(s.p.eq.allSatisfy { $0 == 0 })
    }
    HStack(spacing: 0) {
      ForEach(Self.bands.indices, id: \.self) { i in
        let gain = Int(s.p.eq[i])
        VStack(spacing: 4) {
          Text(gain == 0 ? "0" : String(format: "%+d", gain)).font(.caption.monospacedDigit())
            .foregroundStyle(gain == 0 ? .secondary : .primary)
          Fader(
            position: Binding(
              get: { Double(s.p.eq[i] + 15) / 30 },
              set: { value in
                let next = Float((value * 30).rounded() - 15)
                if next != s.p.eq[i] { s.edit { $0.eq[i] = next } }
              }), rest: 0.5, vertical: true, step: 1 / 30
          )
          .frame(height: 110)
          .accessibilityLabel(Self.bands[i].1).accessibilityValue("\(gain) decibels")
          Text(Self.bands[i].0).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity)
      }
    }.help("Drag a band. Double-click to reset it.")
    Picker("Channels", selection: s.binding(\.mode)) {
      ForEach(ChannelMode.allCases, id: \.self) { Text($0.title).tag($0) }
    }
  }
}

struct SpeedTrainer: View {
  let s: Session
  var body: some View {
    SidebarHeader(title: "Speed trainer") {
      Toggle("Speed trainer", isOn: s.binding(\.trainer)).labelsHidden().toggleStyle(.switch)
        .controlSize(.small)
    }
    Group {
      StepRow(label: "Speed up by", text: "\(s.p.step)%", value: s.binding(\.step), range: 1...10)
      StepRow(
        label: "Every", text: s.p.passes == 1 ? "1 pass" : "\(s.p.passes) passes",
        value: s.binding(\.passes), range: 1...100)
      StepRow(
        label: "Up to", text: "\(s.p.target)%", value: s.binding(\.target), range: 25...200)
    }.disabled(!s.p.trainer)
    if s.p.trainer && !s.p.loop {
      Text("Turn on Loop to start training.").font(.callout).foregroundStyle(.secondary)
    }
  }
}

struct Deck: View {
  @Bindable var s: Session
  var time: String {
    let seconds = Double(s.frame) / s.rate
    return String(
      format: "%02d:%05.2f", Int(seconds) / 60, seconds.truncatingRemainder(dividingBy: 60))
  }
  /// Rounds without `step:`, which draws a row of tick marks.
  private func snapped(_ key: WritableKeyPath<Project, Double>, to step: Double) -> Binding<Double> {
    Binding(
      get: { s.p[keyPath: key] },
      set: { value in
        let next = (value / step).rounded() * step
        if next != s.p[keyPath: key] { s.edit { $0[keyPath: key] = next } }
      })
  }
  var beat: BeatAnchor? { s.timing.index(at: s.frame).map { s.timing.beats[$0] } }
  var body: some View {
    VStack(alignment: .leading, spacing: (s.chartVisible || s.rollVisible) ? 8 : 14) {
      HStack(spacing: 14) {
        Button {
          s.perform(.play)
        } label: {
          Image(systemName: s.playing ? "stop.fill" : "play.fill").frame(width: 36, height: 28)
        }
        .buttonStyle(.borderedProminent).accessibilityLabel(s.playing ? "Stop to anchor" : "Play")
        VStack(alignment: .leading) {
          Text(time).font(.title.monospacedDigit().bold())
          Text(beat.map { "Bar \($0.barNumber) · Beat \($0.beatInBar)" } ?? "Pickup").foregroundStyle(
            .secondary)
        }
        Divider().frame(height: 36)
        Text("\(Int((s.speed*100).rounded()))%").monospacedDigit().font(.title2.bold()).frame(
          width: 64)
        Slider(value: snapped(\.speedRatio, to: 0.01), in: 0.25...2).accessibilityLabel("Speed")
          .accessibilityValue("\(Int((s.p.speedRatio*100).rounded())) percent")
        Button("100%") { s.perform(.normal) }.accessibilityLabel("Reset playback speed")
        Stepper("\(s.p.semitones) st", value: s.binding(\.semitones), in: -12...12)
          .accessibilityLabel("Pitch in semitones")
          .accessibilityValue(String(s.p.semitones))
      }
      HStack {
        Text(
          String(format: "A = %.1f Hz", 440 * pow(2, s.p.primarySource.detectedTuningCents / 1200))
        ).monospacedDigit()
        Toggle("Snap to A440", isOn: s.binding(\.snap)).toggleStyle(.button)
        Toggle("440 Hz tone", isOn: $s.tone).toggleStyle(.button).onChange(of: s.tone) { s.send() }
        Spacer()
        Text(
          String(format: "%+.0f ¢", s.p.snap ? -s.p.primarySource.detectedTuningCents : s.p.cents))
        Slider(value: snapped(\.cents, to: 1), in: -50...50).frame(width: 140).disabled(
          s.p.snap
        ).accessibilityLabel("Fine pitch").accessibilityValue("\(Int(s.p.cents)) cents")
      }
      VStack(spacing: 2) {
        if !s.p.sections.isEmpty { SectionStrip(s: s) }
        Wave(s: s, overview: true).frame(height: (s.chartVisible || s.rollVisible) ? 34 : 58)
      }.clipShape(.rect(cornerRadius: 7))
      HStack {
        Toggle("Loop", isOn: s.binding(\.loop)).toggleStyle(.button)
          .disabled(!s.p.validLoop(s.p.a, s.p.b))
        Button("Set A") { s.perform(.start) }
        Button("Set B") { s.perform(.end) }
        Text(String(format: "%.2f – %.2f s", Double(s.p.a) / s.rate, Double(s.p.b) / s.rate))
          .monospacedDigit()
        Spacer()
        MicToggle(s: s)
        Image(systemName: "magnifyingglass").accessibilityHidden(true)
        Slider(value: $s.zoom, in: 1...64).frame(width: 120).accessibilityLabel("Zoom")
          .accessibilityValue(String(format: "%.1f times", s.zoom))
      }
      MicNotice(mic: s.mic)
      if !s.message.isEmpty {
        HStack {
          Label(s.message, systemImage: "info.circle")
          Spacer()
          Button("Dismiss", systemImage: "xmark") { s.message = "" }
            .labelStyle(.iconOnly).buttonStyle(.plain)
        }
        .font(.callout).padding(.horizontal, 10).padding(.vertical, 6)
        .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
      }
      VSplitView {
        VStack(spacing: 0) {
          BarRuler(s: s)
          Wave(s: s, overview: false).frame(minHeight: 60)
        }.clipShape(.rect(cornerRadius: 7))
        if s.rollVisible { PianoRoll(s: s).frame(minHeight: 160, idealHeight: 250) }
        if s.chartVisible { ChordChart(s: s).frame(minHeight: 132, idealHeight: 220) }
      }
      HStack {
        Toggle("Chart", isOn: $s.chartVisible).toggleStyle(.button).help("Show or hide chart (C)")
        Toggle("Piano roll", isOn: $s.rollVisible).toggleStyle(.button).help("Show or hide piano roll (P)")
        Text("Shift-drag to scrub").foregroundStyle(.secondary)
        Spacer()
        ForEach([Action.section, .bar, .beat], id: \.self) { a in
          Button("+ " + a.rawValue) { s.perform(a) }
        }
      }
      HStack {
        Button("Tap tempo") { s.tap() }
        if s.timing.generatorID == "manual" {
          Stepper(String(format: "%.1f BPM", s.p.bpm), value: Binding(
            get: { s.p.bpm }, set: { s.setTempo($0, barOne: s.p.grid) }), in: 20...400)
        } else {
          if let bpm = s.timing.typicalBPM(rate: s.rate) {
            Text(String(format: "≈ %.1f BPM detected", bpm)).monospacedDigit()
          }
          Button("Manual tempo") {
            s.setTempo(s.timing.typicalBPM(rate: s.rate) ?? s.p.bpm, barOne: s.p.grid)
          }
        }
        Toggle("Click", isOn: s.binding(\.metronome))
        Picker("Count-in", selection: s.binding(\.countIn)) {
          Text("Off").tag(0)
          ForEach(1...4, id: \.self) { Text("\($0)").tag($0) }
        }.frame(width: 130)
        if s.count > 0 { Text("\(s.count)").font(.title.bold()).foregroundStyle(.orange) }
        Spacer()
        Menu("Jump to marker") {
          ForEach(s.p.markers.sorted { $0.sourceFrame < $1.sourceFrame }) { m in
            Button(m.label) { s.seek(m.sourceFrame) }
          }
        }.frame(width: 145).disabled(s.p.markers.isEmpty)
      }
      Divider()
      HStack {
        TextField("Loop name", text: $s.loopName).frame(width: 150)
        Button("Save loop") {
          s.edit { p in
            p.savedLoops.append(
              SavedLoop(s.loopName.isEmpty ? "Loop \(p.savedLoops.count+1)" : s.loopName, p.a, p.b))
          }
          s.loopName = ""
        }.disabled(!s.p.validLoop(s.p.a, s.p.b))
        ScrollView(.horizontal) {
          HStack {
            ForEach(s.p.savedLoops) { loop in
              Button(loop.name) { s.select(loop.a, loop.b) }
            }
          }
        }
        Button(s.dirty ? "Save project •" : "Save project") { s.save() }
      }
    }.padding(22).frame(minWidth: 740, minHeight: 590).tint(Color("AccentColor"))
  }
}
