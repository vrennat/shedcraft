import ShedCore
import SwiftUI

func clockTime(_ frame: SourceFrame, rate: Double) -> String {
  let hundredths = Int((Double(frame) * 100 / rate).rounded())
  return String(
    format: "%02d:%02d.%02d", hundredths / 6000, hundredths / 100 % 60, hundredths % 100)
}

/// The next actual change in playback order, including a return to A inside a chord.
struct ChordCue: Equatable {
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
      ? project.chordLabel(events[index], at: frame) : nil
    now = current
    func change(from start: SourceFrame, before end: SourceFrame) -> String? {
      for chord in events[firstEnding(after: start)...] {
        if chord.startFrame >= end { break }
        let time = max(chord.startFrame, start)
        let name = project.chordLabel(chord, at: time)
        if name != current { return name }
        if project.chordDisplayMode != .concert {
          for key in project.keys where key.startFrame > time && key.startFrame < min(end, chord.endFrame) {
            let next = project.chordLabel(chord, at: key.startFrame)
            if next != current { return next }
          }
        }
      }
      return nil
    }
    if project.loop {
      next =
        change(from: frame, before: project.b)
        ?? change(from: project.a, before: min(project.b, frame))
    } else {
      next = change(from: frame, before: project.primarySource.frameCount)
    }
  }
}

struct TransportBar: View {
  let s: Session
  var body: some View {
    HStack(spacing: 10) {
      Button {
        s.perform(.play)
      } label: {
        Image(systemName: s.playing ? "stop.fill" : "play.fill")
          .font(.system(size: 15, weight: .bold)).foregroundStyle(.black)
          .frame(width: 36, height: 36).background(Color.signal, in: .rect(cornerRadius: 7))
      }
      .buttonStyle(.plain).accessibilityLabel(s.playing ? "Stop to anchor" : "Play")
      .tip(s.playing ? "Stop" : "Play", "Stopping returns to where you started.", keys: ["Space"])
      PositionReadout(s: s)
      Divider().frame(height: 32)
      if !s.p.chords.isEmpty || s.importProgress != nil {
        CueReadout(s: s)
        Divider().frame(height: 32)
      }
      TempoControl(s: s)
      Spacer(minLength: 0)
      HStack(spacing: 6) {
        SpeedControl(s: s)
        PitchControl(s: s)
      }
    }
    .padding(.horizontal, 12).frame(height: 56).background(Color.console)
  }
}

private struct PositionReadout: View {
  let s: Session

  var body: some View {
    let beat = s.readout.beat
    let section = s.readout.section
    VStack(alignment: .leading, spacing: 1) {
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
      }.lineLimit(1).font(.system(size: 12, weight: .bold))
      ElapsedTime(s: s)
    }
    .frame(width: 96, alignment: .leading)
    .tip("Position", "Section, bar and beat above elapsed recording time.")
  }
}

private struct CueReadout: View {
  let s: Session

  var body: some View {
    let cue = s.readout.cue
    HStack(spacing: 8) {
      chord("Now", name: cue.now, active: true)
      Image(systemName: "arrow.right").font(.caption2.bold()).foregroundStyle(Color.ink)
      chord("Next", name: cue.next, active: false)
    }.frame(minWidth: 140, maxWidth: 210)
  }

  private func chord(_ title: String, name: String?, active: Bool) -> some View {
    VStack(spacing: 0) {
      caption(title)
      chordText(name ?? "—", size: active ? 27 : 22)
        .lineLimit(1).minimumScaleFactor(0.45)
        .foregroundStyle(active ? Color.cue : .primary)
        .frame(height: 30)
    }
    .frame(maxWidth: .infinity)
    .accessibilityElement(children: .combine)
  }
}

private func caption(_ text: String) -> some View {
  Text(text).font(.system(size: 10, weight: .medium)).foregroundStyle(Color.ink)
}

private struct TempoControl: View {
  let s: Session
  @State private var open = false

  var body: some View {
    let manual = s.timing.generatorID == "manual"
    let bpm = manual ? s.p.bpm : s.timing.typicalBPM(rate: s.rate) ?? s.p.bpm
    let steady = s.readout.beat?.isSteady ?? true
    HStack(spacing: 6) {
      // Changing a detected tempo would replace the detected bar lines, so
      // only a manual tempo is dragged and stepped here.
      Dial(
        less: manual ? step("Slower tempo", by: -1, from: bpm) : nil,
        more: manual ? step("Faster tempo", by: 1, from: bpm) : nil
      ) {
        number(manual, bpm: bpm)
      } title: {
        Button {
          open.toggle()
        } label: {
          HStack(spacing: 3) {
            caption("BPM")
            Image(systemName: "chevron.down").font(.system(size: 8)).foregroundStyle(Color.ink)
          }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel("Tempo settings")
        .tip("Recording tempo", "Tap tempo, meter and count-in.")
        .popover(isPresented: $open) { tempoSettings(manual, bpm: bpm) }
      } footer: {
        Text("\(s.timing.meter.numerator)/\(s.timing.meter.denominator) · \(manual ? "manual" : "detected")")
      }
      Toggle(isOn: s.binding(\.metronome)) {
        Group {
          if s.count > 0 {
            Text("\(s.count)").bold()
          } else {
            Image(systemName: "metronome").opacity(steady ? 1 : 0.35)
          }
        }.frame(width: 18)
      }
      .toggleStyle(DeckToggle(color: .signal)).accessibilityLabel("Click")
      .tip(
        "Metronome",
        steady
          ? "Clicks on every beat." : "Silent here: no steady beat. Lock a bar to click around it.",
        keys: ["K"])
    }
  }

  private func step(_ title: String, by amount: Double, from bpm: Double) -> Step {
    let next = min(400, max(20, bpm + amount))
    return Step(title: title, enabled: next != bpm) { s.setTempo(next, barOne: s.p.grid) }
  }

  @ViewBuilder private func number(_ manual: Bool, bpm: Double) -> some View {
    let text = String(format: "%.1f", bpm)
    if manual {
      // Resetting to the current value: there is no detected tempo to go back to.
      ScrubValue.linear(
        "Recording tempo", text,
        value: Binding(get: { s.p.bpm }, set: { s.setTempo($0, barOne: s.p.grid) }),
        range: 20...400, step: 0.1, reset: s.p.bpm, perPoint: 0.5
      ).prominent()
    } else {
      Button {
        open.toggle()
      } label: {
        Text(text).font(.system(size: 15, weight: .semibold).monospacedDigit())
          .frame(maxWidth: .infinity, minHeight: 24).contentShape(Rectangle())
      }
      .buttonStyle(.plain).accessibilityLabel("Recording tempo").accessibilityValue(text)
      .tip("Detected tempo", "Click to double or halve it, tap along or set it by hand.")
    }
  }

  private func beats(
    _ label: String, _ title: String, _ detail: String, bpm: Double, doubling: Bool
  ) -> some View {
    Button(label) { s.scaleBeats(doubling: doubling) }
      .disabled(!(20...400).contains(bpm))
      .accessibilityLabel(title).tip(title, detail)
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
      LabeledContent("Beats") {
        HStack(spacing: 6) {
          beats("÷2", "Half as many beats", "Use this if the click is twice as fast as the song.",
                bpm: bpm / 2, doubling: false)
          beats("×2", "Twice as many beats", "Use this if the click is half as fast as the song.",
                bpm: bpm * 2, doubling: true)
        }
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

private struct Step {
  let title: String
  var detail: String?
  var keys: [String] = []
  let enabled: Bool
  let run: () -> Void
}

/// Tempo, speed and pitch share this shape: a title, a big number with step
/// buttons that appear on hover, a reset once it has changed, and what results.
private struct Dial<Value: View, Title: View, Footer: View>: View {
  var less: Step?
  var more: Step?
  var reset: Step?
  @ViewBuilder let value: Value
  @ViewBuilder let title: Title
  @ViewBuilder let footer: Footer
  @State private var hovered = false

  private var hasSteps: Bool { less != nil || more != nil }

  var body: some View {
    VStack(spacing: 1) {
      HStack(spacing: 4) { title }.lineLimit(1).frame(maxWidth: .infinity, minHeight: 13)
        .overlay(alignment: .trailing) {
          if let reset, reset.enabled {
            button(reset, "arrow.counterclockwise", size: CGSize(width: 16, height: 14))
              .padding(.trailing, hasSteps ? 16 : 0)
          }
        }
      HStack(spacing: 2) {
        if hasSteps { side(less, "minus") }
        value.frame(width: 64)
        if hasSteps { side(more, "plus") }
      }
      footer.lineLimit(1).minimumScaleFactor(0.8).frame(height: 12)
        .font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundStyle(Color.ink)
    }
    .frame(width: hasSteps ? 108 : 76)
    .contentShape(Rectangle())
    .onHover { hovered = $0 }
  }

  @ViewBuilder private func side(_ step: Step?, _ symbol: String) -> some View {
    let size = CGSize(width: 20, height: 24)
    if let step {
      button(step, symbol, size: size).opacity(hovered ? (step.enabled ? 1 : 0.35) : 0)
    } else {
      Color.clear.frame(width: size.width, height: size.height)
    }
  }

  private func button(_ step: Step, _ symbol: String, size: CGSize) -> some View {
    Button(action: step.run) {
      Image(systemName: symbol).font(.system(size: 11, weight: .bold))
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain).disabled(!step.enabled)
    .accessibilityLabel(step.title)
    .tip(step.title, step.detail, keys: step.keys)
  }
}

private struct SpeedControl: View {
  @State private var trainer = false
  let s: Session

  var body: some View {
    // The number is the speed you set. The trainer can be playing a faster one.
    let percent = (s.p.speedRatio * 100).rounded()
    let live = (s.speed * 100).rounded()
    let manual = s.timing.generatorID == "manual"
    let bpm = manual ? s.p.bpm : s.timing.typicalBPM(rate: s.rate) ?? s.p.bpm
    Dial(
      less: Step(
        title: "Slower", detail: "5% slower. Option-click for 1%.", keys: ["−"],
        enabled: percent > 25
      ) { s.perform(.slower, fine: NSEvent.modifierFlags.contains(.option)) },
      more: Step(
        title: "Faster", detail: "5% faster. Option-click for 1%.", keys: ["="],
        enabled: percent < 200
      ) { s.perform(.faster, fine: NSEvent.modifierFlags.contains(.option)) },
      reset: Step(title: "Normal speed", keys: ["0"], enabled: percent != 100) {
        s.perform(.normal)
      }
    ) {
      ScrubValue.linear(
        "Playback speed", "\(Int(percent))%",
        value: Binding(
          get: { percent },
          set: { value in s.edit { $0.speedRatio = value / 100 } }),
        range: 25...200, step: 1, reset: 100, perPoint: 0.5
      ).prominent()
    } title: {
      Button {
        trainer.toggle()
      } label: {
        HStack(spacing: 4) {
          caption("Speed")
          Image(systemName: s.p.trainer ? "arrow.up.right.circle.fill" : "chevron.down")
            .font(.system(size: s.p.trainer ? 11 : 8))
            .foregroundStyle(s.p.trainer ? Color.loopInk : .ink)
          if s.p.trainer { Text("\(s.p.target)%").font(.caption).foregroundStyle(Color.loopInk) }
        }
      }.buttonStyle(.plain).accessibilityLabel("Speed trainer")
        .tip("Speed trainer", "Raise playback speed automatically after repeated loops.")
        .popover(isPresented: $trainer) { SpeedTrainer(s: s) }
    } footer: {
      if s.p.trainer && live != percent {
        Text("now \(Int(live))% · \(Int((bpm * s.speed).rounded())) BPM").foregroundStyle(Color.cue)
      } else {
        Text("\(Int((bpm * s.speed).rounded())) BPM")
      }
    }
  }
}

private struct PitchControl: View {
  @Bindable var s: Session
  @State private var open = false

  var body: some View {
    let tuned = s.tone || s.p.snap || s.p.cents != 0
    Dial(
      less: Step(title: "Pitch down", keys: [";"], enabled: s.p.semitones > -12) {
        s.perform(.down)
      },
      more: Step(title: "Pitch up", keys: ["'"], enabled: s.p.semitones < 12) {
        s.perform(.up)
      },
      reset: Step(
        title: "No transposition", detail: "Fine tuning is kept.",
        enabled: s.p.semitones != 0
      ) { s.edit { $0.semitones = 0 } }
    ) {
      ScrubValue.integer(
        "Pitch in semitones", "\(s.p.semitones > 0 ? "+" : "")\(s.p.semitones) st",
        value: s.binding(\.semitones), range: -12...12, reset: 0
      ).prominent()
    } title: {
      Button {
        open.toggle()
      } label: {
        HStack(spacing: 3) {
          caption("Pitch")
          Image(systemName: "chevron.down").font(.system(size: 8))
        }.foregroundStyle(tuned ? Color.cue : .ink)
      }.buttonStyle(.plain)
        .tip("Tuning", "Fine pitch, concert pitch correction and reference tone.")
        .popover(isPresented: $open) { tuning }
    } footer: {
      if !s.p.keys.isEmpty { KeyReadout(s: s) }
    }
  }

  private var tuning: some View {
    let detected = s.p.primarySource.detectedTuningCents
    return Panel {
      PanelRow(title: "Recording tuned to") {
        Text(String(format: "%.1f Hz", 440 * pow(2, detected / 1200)))
          .monospacedDigit().foregroundStyle(Color.ink)
      }
      PanelRow(title: "Snap to A440") {
        Toggle("Snap to A440", isOn: s.binding(\.snap)).toggleStyle(.switch)
      }
      .tip("Snap to A440", "Retunes this recording to concert pitch so your instrument matches.")
      PanelRow(title: "Fine tune") {
        Text(String(format: "%+.0f ¢", s.p.snap ? -detected : s.p.cents))
          .monospacedDigit().foregroundStyle(s.p.snap ? Color.ink : .primary)
      }
      Slider(
        value: Binding(
          get: { s.p.cents },
          set: { value in
            if s.p.cents != value.rounded() { s.edit { $0.cents = value.rounded() } }
          }), in: -50...50
      )
      .disabled(s.p.snap).accessibilityLabel("Fine pitch")
      .accessibilityValue("\(Int(s.p.cents)) cents")
      Divider()
      PanelRow(title: "440 Hz tone") {
        Toggle("440 Hz tone", isOn: $s.tone).toggleStyle(.switch)
          .onChange(of: s.tone) { s.send() }
      }
      .tip("Reference tone", "Plays A at 440 Hz to tune against.")
    }
  }
}

/// The key being heard, after transposing.
private struct KeyReadout: View {
  let s: Session

  var body: some View {
    // Only a song that changes key needs to follow the playhead.
    let keys = s.p.keys
    let key = keys.first.flatMap {
      keys.count == 1 && $0.startFrame == 0 && $0.endFrame == s.length ? $0 : s.p.key(at: s.frame)
    }
    if let key {
      let name = ChordSymbol.name(key.tonicPitchClass + s.p.semitones)
        .replacingOccurrences(of: "b", with: "♭").replacingOccurrences(of: "#", with: "♯")
      Text(name + (key.isMinor ? " minor" : " major"))
    }
  }
}
