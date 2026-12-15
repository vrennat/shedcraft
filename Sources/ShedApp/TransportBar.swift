import ShedCore
import SwiftUI

func clockTime(_ frame: SourceFrame, rate: Double) -> String {
  let hundredths = Int((Double(frame) * 100 / rate).rounded())
  return String(
    format: "%02d:%02d.%02d", hundredths / 6000, hundredths / 100 % 60, hundredths % 100)
}

/// The next actual change in playback order, including a return to A inside a chord.
struct ChordCue {
  let now: String?
  let next: String?

  init(_ project: Project, at frame: SourceFrame) {
    let events = project.chords
    func firstEnding(after time: SourceFrame) -> Int {
      var low = 0
      var high = events.count
      while low < high {
        let mid = (low + high) / 2
        if events[mid].endFrame <= time { low = mid + 1 } else { high = mid }
      }
      return low
    }

    let index = firstEnding(after: frame)
    let current =
      index < events.count && events[index].startFrame <= frame
      ? project.chordLabel(events[index]) : nil
    now = current
    func change(from i: Int, before end: SourceFrame) -> String? {
      for chord in events[i...] {
        if chord.startFrame >= end { break }
        let name = project.chordLabel(chord)
        if name != current { return name }
      }
      return nil
    }
    if project.loop {
      next =
        change(from: index, before: project.b)
        ?? change(from: firstEnding(after: project.a), before: min(project.b, frame))
    } else {
      next = change(from: index, before: project.primarySource.frameCount)
    }
  }
}

struct TransportBar: View {
  let s: Session
  var body: some View {
    HStack(spacing: 12) {
      Button {
        s.perform(.play)
      } label: {
        Image(systemName: s.playing ? "stop.fill" : "play.fill")
          .font(.system(size: 17, weight: .bold)).foregroundStyle(.black)
          .frame(width: 42, height: 42).background(Color.signal, in: .rect(cornerRadius: 8))
      }
      .buttonStyle(.plain).accessibilityLabel(s.playing ? "Stop to anchor" : "Play")
      .tip(s.playing ? "Stop" : "Play", "Stopping returns to where you started.", keys: ["Space"])
      PositionReadout(s: s)
      Divider().frame(height: 42)
      if !s.p.chords.isEmpty {
        CueReadout(s: s)
        Divider().frame(height: 42)
      }
      TempoControl(s: s)
      SpeedControl(s: s)
      PitchControl(s: s)
    }
    .padding(.horizontal, 14).frame(height: 74).background(Color.console)
  }
}

private struct PositionReadout: View {
  let s: Session

  var body: some View {
    let beat = s.timing.index(at: s.frame).map { s.timing.beats[$0] }
    let section = s.p.sections.first { $0.startFrame <= s.frame && s.frame < $0.endFrame }
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 5) {
        if let section {
          Text(section.label).foregroundStyle(Color.section(section, in: s.p))
        }
        if let beat, beat.barNumber > 0 {
          Text("\(beat.barNumber).\(beat.beatInBar)").monospacedDigit()
            .accessibilityLabel("Bar \(beat.barNumber) · Beat \(beat.beatInBar)")
            .fixedSize()
        } else {
          Text("Pickup")
        }
      }.lineLimit(1).font(.system(size: 13, weight: .bold))
      Text(clockTime(s.frame, rate: s.rate))
        .font(.system(size: 17, weight: .medium).monospacedDigit()).foregroundStyle(Color.ink)
    }
    .frame(width: 106, alignment: .leading)
    .tip("Position", "Section, bar and beat above elapsed recording time.")
  }
}

private struct CueReadout: View {
  let s: Session

  var body: some View {
    let cue = ChordCue(s.p, at: s.frame)
    HStack(spacing: 4) {
      chord("Now", name: cue.now, active: true)
      Image(systemName: "arrow.right").font(.caption.bold()).foregroundStyle(Color.ink)
      chord("Next", name: cue.next, active: false)
    }.frame(minWidth: 130, maxWidth: 270)
  }

  private func chord(_ title: String, name: String?, active: Bool) -> some View {
    VStack(spacing: 0) {
      caption(title)
      chordText(name ?? "—", size: active ? 32 : 26)
        .lineLimit(1).minimumScaleFactor(0.42)
        .foregroundStyle(active ? Color.cue : .primary)
        .frame(height: 37)
    }
    .frame(maxWidth: .infinity)
    .accessibilityElement(children: .combine)
  }
}

private func caption(_ text: String) -> some View {
  Text(text.uppercased()).font(.system(size: 10, weight: .semibold))
    .tracking(1.1).foregroundStyle(Color.ink)
}

private struct TempoControl: View {
  let s: Session
  @State private var open = false

  var body: some View {
    let manual = s.timing.generatorID == "manual"
    let bpm = manual ? s.p.bpm : s.timing.typicalBPM(rate: s.rate) ?? s.p.bpm
    HStack(spacing: 6) {
      Button {
        open.toggle()
      } label: {
        VStack(spacing: 4) {
          HStack(spacing: 3) {
            caption("BPM")
            Image(systemName: "chevron.down").font(.system(size: 8)).foregroundStyle(Color.ink)
          }
          Text(String(format: "%.1f", bpm * s.speed)).frame(minWidth: 51)
            .font(.system(size: 17, weight: .semibold).monospacedDigit())
        }.contentShape(Rectangle())
      }
      .buttonStyle(.plain).fixedSize()
      .accessibilityLabel("Playback tempo")
      .accessibilityValue(String(format: "%.1f BPM", bpm * s.speed))
      .tip(
        "Playback tempo",
        "Set the recording tempo, meter and count-in. Detected tempo is approximate."
      )
      .popover(isPresented: $open) { tempoSettings(manual, bpm: bpm) }
      Toggle(isOn: s.binding(\.metronome)) {
        Group {
          if s.count > 0 {
            Text("\(s.count)").bold()
          } else {
            Image(systemName: "metronome")
          }
        }.frame(width: 18)
      }
      .toggleStyle(DeckToggle(color: .signal)).accessibilityLabel("Click")
      .tip("Metronome", "Clicks on every beat.", keys: ["K"])
    }
  }

  private func tempoSettings(_ manual: Bool, bpm: Double) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Recording tempo").font(.headline)
      if manual {
        LabeledContent("Tempo") {
          ScrubValue.linear(
            "Tempo", String(format: "%.1f BPM", bpm),
            value: Binding(get: { s.p.bpm }, set: { s.setTempo($0, barOne: s.p.grid) }),
            range: 20...400, step: 0.1, reset: 120, perPoint: 0.5
          ).frame(width: 90)
        }
      } else {
        Text(String(format: "≈ %.1f BPM detected", bpm)).monospacedDigit()
        Button("Manual tempo") { s.setTempo(bpm, barOne: s.p.grid) }
      }
      Button("Tap tempo") { s.tap() }.tip("Tap tempo", "Tap along to set the BPM.")
      Picker("Meter", selection: Binding(get: { s.timing.meter }, set: { s.setMeter($0) })) {
        ForEach(Meter.choices, id: \.self) { meter in
          Text("\(meter.numerator)/\(meter.denominator)").tag(meter)
        }
      }
      Picker("Count-in", selection: s.binding(\.countIn)) {
        Text("Off").tag(0)
        ForEach(1...4, id: \.self) { Text("\($0)").tag($0) }
      }.tip("Count-in", "Bars of clicks before playback starts.", keys: ["⇧K"])
    }.padding(16).frame(width: 230)
  }
}

private struct SpeedControl: View {
  @State private var trainer = false
  let s: Session

  var body: some View {
    VStack(spacing: 4) {
      HStack(spacing: 4) {
        Button {
          trainer.toggle()
        } label: {
          HStack(spacing: 4) {
            caption("Speed")
            Image(systemName: s.p.trainer ? "arrow.up.right.circle.fill" : "chevron.down")
              .foregroundStyle(s.p.trainer ? Color.loopInk : .ink)
            if s.p.trainer { Text("\(s.p.target)%").font(.caption).foregroundStyle(Color.loopInk) }
          }
        }.buttonStyle(.plain).accessibilityLabel("Speed trainer")
          .tip("Speed trainer", "Raise playback speed automatically after repeated loops.")
          .popover(isPresented: $trainer) { SpeedTrainer(s: s) }
        Spacer(minLength: 0)
        Button("\(Int((s.speed * 100).rounded()))%") { s.perform(.normal) }
          .font(.system(size: 13, weight: .bold).monospacedDigit())
          .buttonStyle(.plain).accessibilityLabel("Reset playback speed")
          .tip("Normal speed", "Click for 100%. − and = step slower and faster.", keys: ["0"])
      }
      Fader(
        position: Binding(
          get: { (s.p.speedRatio - 0.25) / 1.75 },
          set: { value in
            let next = (value * 175 + 25).rounded() / 100
            if s.p.speedRatio != next { s.edit { $0.speedRatio = next } }
          }), rest: 75.0 / 175, step: 1.0 / 175
      )
      .accessibilityLabel("Speed")
      .accessibilityValue("\(Int((s.p.speedRatio * 100).rounded())) percent")
      .tip("Playback speed", "Double-click for normal speed.", keys: ["−", "="])
    }.frame(minWidth: 100, maxWidth: .infinity)
  }
}

private struct PitchControl: View {
  @Bindable var s: Session
  @State private var open = false

  var body: some View {
    VStack(spacing: 4) {
      Button {
        open.toggle()
      } label: {
        HStack(spacing: 3) {
          caption("Pitch")
          Image(systemName: "chevron.down").font(.system(size: 8)).foregroundStyle(Color.ink)
        }
      }.buttonStyle(.plain)
        .tip("Tuning", "Fine pitch, concert pitch correction and reference tone.")
        .popover(isPresented: $open) { tuning }
      ScrubValue.integer(
        "Pitch in semitones", "\(s.p.semitones) st",
        value: s.binding(\.semitones), range: -12...12, reset: 0
      )
      .foregroundStyle(s.tone || s.p.snap || s.p.cents != 0 ? Color.cue : .primary)
    }.frame(width: 72)
  }

  private var tuning: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(
        String(format: "A = %.1f Hz", 440 * pow(2, s.p.primarySource.detectedTuningCents / 1200))
      )
      .font(.headline.monospacedDigit())
      Toggle("Snap to A440", isOn: s.binding(\.snap))
        .tip("Snap to A440", "Retunes this recording to concert pitch so your instrument matches.")
      Toggle("440 Hz tone", isOn: $s.tone).onChange(of: s.tone) { s.send() }
        .tip("Reference tone", "Plays A at 440 Hz to tune against.")
      HStack {
        Text(
          String(format: "%+.0f ¢", s.p.snap ? -s.p.primarySource.detectedTuningCents : s.p.cents)
        )
        .monospacedDigit()
        Slider(
          value: Binding(
            get: { s.p.cents },
            set: { value in
              if s.p.cents != value.rounded() { s.edit { $0.cents = value.rounded() } }
            }), in: -50...50
        )
        .disabled(s.p.snap).accessibilityLabel("Fine pitch")
        .accessibilityValue("\(Int(s.p.cents)) cents")
      }
    }.padding(16).frame(width: 240)
  }
}
