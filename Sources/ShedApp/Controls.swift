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

struct SpeedTrainer: View {
  let s: Session
  @AppStorage("sidebar.trainer") private var open = false
  var body: some View {
    SidebarHeader(title: "Speed trainer", open: $open) {
      Toggle(
        "Speed trainer",
        isOn: Binding(
          get: { s.p.trainer },
          set: { on in
            if on { open = true }
            s.binding(\.trainer).wrappedValue = on
          })
      ).labelsHidden().toggleStyle(.switch).controlSize(.small)
        .tip("Speed trainer", "Speeds up a loop step by step after a set number of passes.")
    }
    if open { steps }
  }

  @ViewBuilder private var steps: some View {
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
        .tip(s.playing ? "Stop" : "Play", "Stopping returns to where you started.", keys: ["Space"])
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
          .tip("Normal speed", "− and = step slower and faster.", keys: ["0"])
        Stepper("\(s.p.semitones) st", value: s.binding(\.semitones), in: -12...12)
          .accessibilityLabel("Pitch in semitones")
          .accessibilityValue(String(s.p.semitones))
      }
      HStack {
        Text(
          String(format: "A = %.1f Hz", 440 * pow(2, s.p.primarySource.detectedTuningCents / 1200))
        ).monospacedDigit()
        Toggle("Snap to A440", isOn: s.binding(\.snap)).toggleStyle(.button)
          .tip("Snap to A440", "Retunes this recording to concert pitch so your instrument matches.")
        Toggle("440 Hz tone", isOn: $s.tone).toggleStyle(.button).onChange(of: s.tone) { s.send() }
          .tip("Reference tone", "Plays A at 440 Hz to tune against.")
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
          .tip("Loop", "Repeats from A to B.", keys: ["L"])
        Button("Set A") { s.perform(.start) }.tip("Loop start", "Sets A at the playhead.", keys: ["I"])
        Button("Set B") { s.perform(.end) }.tip("Loop end", "Sets B at the playhead.", keys: ["O"])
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
          // Leave the chart and notes room to breathe when they are open.
          Wave(s: s, overview: false)
            .frame(
              minHeight: 60, idealHeight: 150,
              maxHeight: s.chartVisible || s.rollVisible ? 220 : .infinity)
        }.clipShape(.rect(cornerRadius: 7))
        if s.rollVisible { PianoRoll(s: s).frame(minHeight: 160, idealHeight: 250) }
        if s.chartVisible {
          ChordChart(s: s).frame(minHeight: 160, idealHeight: 460, maxHeight: .infinity)
        }
      }
      HStack {
        Toggle("Chart", isOn: $s.chartVisible).toggleStyle(.button)
          .tip("Chord chart", "Show or hide the chart.", keys: ["C"])
        Toggle("Piano roll", isOn: $s.rollVisible).toggleStyle(.button)
          .tip("Piano roll", "Show or hide detected notes.", keys: ["P"])
        Text("Shift-drag to scrub").foregroundStyle(.secondary)
        Spacer()
        Button("+ " + Action.section.rawValue) { s.perform(.section) }
          .tip("Mark a section", "Adds a song part at the playhead.", keys: ["⇧M"])
        Button("+ " + Action.bar.rawValue) { s.perform(.bar) }
          .tip("Mark a bar", "Adds a bar line at the playhead.", keys: ["M"])
        Button("+ " + Action.beat.rawValue) { s.perform(.beat) }
          .tip("Mark a beat", "Adds a beat at the playhead.", keys: ["B"])
      }
      HStack {
        Button("Tap tempo") { s.tap() }.tip("Tap tempo", "Tap along to set the BPM.")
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
          .tip("Metronome", "Clicks on every beat.", keys: ["K"])
        Picker("Count-in", selection: s.binding(\.countIn)) {
          Text("Off").tag(0)
          ForEach(1...4, id: \.self) { Text("\($0)").tag($0) }
        }.frame(width: 130)
          .tip("Count-in", "Bars of clicks before playback starts.", keys: ["⇧K"])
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
