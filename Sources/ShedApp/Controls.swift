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
        Text("Monitor").font(.title2.bold())
        Picker("Channels", selection: s.binding(\.mode)) {
          ForEach(ChannelMode.allCases, id: \.self) { Text($0.title).tag($0) }
        }.labelsHidden()
        HStack {
          Text("Equalizer").font(.headline)
          Spacer()
          Button("Flat") { s.edit { $0.eq = Array(repeating: 0, count: 5) } }
        }
        ForEach(0..<5, id: \.self) { i in
          HStack {
            Text(["80", "250", "1k", "4k", "12k"][i]).frame(width: 32, alignment: .leading)
            Slider(value: s.binding(\.eq[i]), in: -15...15, step: 1).accessibilityLabel(
              ["80 hertz", "250 hertz", "1 kilohertz", "4 kilohertz", "12 kilohertz"][i])
              .accessibilityValue("\(Int(s.p.eq[i])) decibels")
            Text(String(format: "%+.0f", s.p.eq[i])).monospacedDigit().frame(width: 28)
          }
        }
        Divider()
        Toggle("Speed trainer", isOn: s.binding(\.trainer)).font(.headline)
        Stepper("Add \(s.p.step)%", value: s.binding(\.step), in: 1...10)
        Stepper("Every \(s.p.passes) passes", value: s.binding(\.passes), in: 1...100)
        Stepper("Target \(s.p.target)%", value: s.binding(\.target), in: 25...200)
        Divider()
        Menu(s.learning == nil ? "MIDI learn…" : "Cancel · press pedal") {
          if s.learning != nil { Button("Cancel") { s.learning = nil } }
          ForEach(Action.allCases, id: \.self) { action in
            Button(action.rawValue) { s.learning = action }
          }
        }
        if let action = s.learning { Text("Press a note or CC for \(action.rawValue).") }
        Text(s.message).font(.callout).foregroundStyle(.secondary)
      }.padding(18).tint(Color("AccentColor"))
    }.frame(minWidth: 230, idealWidth: 255)
  }
}

struct Deck: View {
  @Bindable var s: Session
  var time: String {
    let seconds = Double(s.frame) / s.rate
    return String(
      format: "%02d:%05.2f", Int(seconds) / 60, seconds.truncatingRemainder(dividingBy: 60))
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
        Slider(value: s.binding(\.speedRatio), in: 0.25...2, step: 0.01).accessibilityLabel("Speed")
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
        Slider(value: s.binding(\.cents), in: -50...50, step: 1).frame(width: 140).disabled(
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
          Button("Manual tempo") { s.setTempo(s.p.bpm, barOne: s.p.grid) }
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
