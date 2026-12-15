import ShedCore
import SwiftUI

extension Color {
  // Okabe-Ito, so stems stay distinct with color-vision deficiencies.
  static let drums = Color(red: 0.34, green: 0.71, blue: 0.91)
  static let bass = Color(red: 0, green: 0.62, blue: 0.45)
  static let vocals = Color(red: 0.80, green: 0.47, blue: 0.65)
  static let other = Color(red: 0.90, green: 0.62, blue: 0)
  static let mute = Color(red: 0.84, green: 0.37, blue: 0)
  static let solo = Color(red: 0.94, green: 0.89, blue: 0.26)
}

extension StemKind {
  var color: Color {
    switch self {
    case .drums: .drums
    case .bass: .bass
    case .vocals: .vocals
    case .other: .other
    case .guitar: Color(red: 0.84, green: 0.37, blue: 0)
    case .piano: Color(red: 0.38, green: 0.42, blue: 0.86)
    case .horns: Color(red: 0.88, green: 0.72, blue: 0.22)
    case .strings: Color(red: 0.67, green: 0.47, blue: 0.88)
    case .organ: Color(red: 0.37, green: 0.77, blue: 0.71)
    case .synth: Color(red: 0.82, green: 0.41, blue: 0.45)
    }
  }
}

/// Mixing-desk travel: most of the fader covers the range you can hear.
enum GainTaper {
  private static let points: [(position: Double, decibels: Double)] =
    [(0, -96), (0.25, -24), (0.75, 0), (1, 12)]
  static func decibels(at position: Double) -> Double {
    let p = min(1, max(0, position))
    let i = points.dropFirst().firstIndex { p <= $0.position }!
    let a = points[i - 1]
    let b = points[i]
    let value =
      a.decibels + (p - a.position) / (b.position - a.position) * (b.decibels - a.decibels)
    return (value * 2).rounded() / 2
  }
  static func position(of decibels: Double) -> Double {
    let db = min(12, max(-96, decibels))
    let i = points.dropFirst().firstIndex { db <= $0.decibels }!
    let a = points[i - 1]
    let b = points[i]
    return a.position + (db - a.decibels) / (b.decibels - a.decibels) * (b.position - a.position)
  }
}

/// A compact on/off button that fills with color when on.
struct Chip: View {
  let title: String
  @Binding var isOn: Bool
  var color = Color.signal
  @Environment(\.isEnabled) private var enabled

  var body: some View {
    Button {
      isOn.toggle()
    } label: {
      Text(title).font(.system(size: 11, weight: .bold))
        .foregroundStyle(isOn ? Color.black : .ink)
        .frame(minWidth: 16).padding(.horizontal, 4).frame(height: 20)
        .background(
          isOn ? AnyShapeStyle(color) : AnyShapeStyle(.primary.opacity(0.1)),
          in: RoundedRectangle(cornerRadius: 5)
        )
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain).opacity(enabled ? 1 : 0.4)
    .accessibilityAddTraits(.isToggle).accessibilityValue(isOn ? "On" : "Off")
  }
}

/// The console holds at most two rows, leaving room for the chart at minimum height.
struct ConsoleView: View {
  let s: Session
  let equalizer: CGFloat
  let range: ClosedRange<CGFloat>
  let resize: (CGFloat) -> Void
  @State private var choosingSource = false

  private var twoRows: Bool {
    if !s.p.usesAuto && s.p.stems.isEmpty && s.importProgress?.awaitingStems == true {
      return s.p.separationModel.sources.count > 4
    }
    return s.hasStems && s.p.stems.count > 4
  }

  var body: some View {
    VStack(spacing: 5) {
      if s.eqOpen { Equalizer(s: s).frame(height: equalizer) }
      HStack(spacing: 10) {
        source.fixedSize()
        if s.p.mode != .stereo { channelAlert.fixedSize() }
        strips.frame(maxWidth: .infinity)
        OutputMeter(meters: s.meters).frame(width: 74)
        Button {
          s.toggleEQ()
        } label: {
          Label("EQ", systemImage: s.eqOpen ? "chevron.down" : "chevron.up")
        }.accessibilityLabel(s.eqOpen ? "Close equalizer" : "Open equalizer")
          .tip("Equalizer", "Show the spectrum and edit bands.", keys: ["E"])
      }.frame(height: twoRows ? 60 : 28)
    }
    .padding(.horizontal, 12).padding(.vertical, 5)
    .background(Color.console).controlSize(.small)
    .overlay(alignment: .top) {
      if s.eqOpen {
        SplitHandle(value: equalizer, range: range, direction: -1, set: resize).offset(y: -5)
      }
    }
  }

  private var channelAlert: some View {
    Button {
      s.edit { $0.mode = .stereo }
    } label: {
      Text(s.p.mode.title).font(.caption.bold()).foregroundStyle(.black)
        .padding(.horizontal, 6).frame(height: 17)
        .background(Color(red: 1, green: 0.74, blue: 0.27), in: .capsule)
    }.buttonStyle(.plain).accessibilityLabel("\(s.p.mode.title), restore stereo")
      .tip(s.p.mode.title, "Click to return to stereo.")
  }

  private var source: some View {
    Button {
      choosingSource.toggle()
    } label: {
      HStack(spacing: 4) {
        Text(s.p.originalMix || !s.hasStems ? "Original" : "Mix")
        Image(systemName: "chevron.up").font(.system(size: 8, weight: .bold))
      }
    }.accessibilityLabel("Playback source, channels and stem options")
      .tip("Mix", "Play the stems or the original, choose channels, or separate and import parts.")
      .popover(isPresented: $choosingSource, arrowEdge: .top) {
        SourcePanel(s: s) { choosingSource = false }
      }
  }

  @ViewBuilder private var strips: some View {
    if !s.p.usesAuto && s.p.stems.isEmpty && s.importProgress?.awaitingStems == true {
      StemPlaceholders(s: s)
    } else if s.missingStems {
      Text("Missing stems. Separate again or replace the missing files.")
        .font(.callout).foregroundStyle(Color.ink).lineLimit(1)
    } else if !s.hasStems {
      Spacer()
    } else {
      Strips(s: s)
    }
  }
}

/// Reads the mix itself, so a dragged fader reruns the strips and not the console.
private struct Strips: View {
  let s: Session

  var body: some View {
    let stems = s.mix.stems
    if stems.count > 4 {
      VStack(spacing: 4) {
        let count = (stems.count + 1) / 2
        row(stems.prefix(count))
        row(stems.dropFirst(count))
      }
    } else {
      row(stems[...])
    }
  }

  private func row(_ stems: ArraySlice<StemTrack>) -> some View {
    GeometryReader { proxy in
      let compact = proxy.size.width < CGFloat(stems.count) * 192
      HStack(spacing: compact ? 6 : 10) {
        ForEach(stems) { stem in
          Strip(s: s, stem: stem, compact: compact)
            .equatable()
            .modifier(
              ResultArrival(animate: s.importProgress != nil, delay: Double(stem.kind.slot) * 0.055)
            )
            .frame(maxWidth: .infinity).frame(height: 28)
        }
      }
    }.frame(height: 28)
  }
}

private extension Session {
  func binding<T>(_ stem: StemTrack, _ key: WritableKeyPath<StemTrack, T>) -> Binding<T> {
    Binding(
      get: { stem[keyPath: key] },
      set: { value in self.change(stem.kind) { $0[keyPath: key] = value } })
  }
}

/// One stem: a bar that is its name, level meter and fader, then mute and solo,
/// and a button for the options that rarely change. The name is only a label, so
/// the whole bar is the fader.
/// Equal while its stem is unchanged, so dragging one fader leaves the other strips be.
private struct Strip: View, @MainActor Equatable {
  let s: Session
  let stem: StemTrack
  @State private var open = false
  let compact: Bool
  static func == (a: Strip, b: Strip) -> Bool { a.stem == b.stem && a.compact == b.compact }
  private var title: String { stem.kind.rawValue.capitalized }
  private var slot: Int { stem.kind.slot }
  private var level: String { stem.gainDB <= -96 ? "Off" : String(format: "%+.1f", stem.gainDB) }

  var body: some View {
    HStack(spacing: 3) {
      meter.overlay(alignment: .leading) { name }
      if !compact { gain.frame(width: 36) }
      Chip(title: "M", isOn: s.binding(stem, \.isMuted), color: .mute)
        .tip("Mute \(title.lowercased())", keys: slot < Action.mutes.count ? ["⌥\(slot + 1)"] : [])
        .accessibilityLabel("Mute \(title)")
      Chip(title: "S", isOn: s.binding(stem, \.isSoloed), color: .solo)
        .tip("Solo \(title.lowercased())", keys: slot < Action.solos.count ? ["⌘\(slot + 1)"] : [])
        .accessibilityLabel("Solo \(title)")
      options
    }
  }

  private var name: some View {
    HStack(spacing: 3) {
      Text(title).font(.system(size: compact ? 10 : 11, weight: .bold)).fixedSize()
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 3) {
          if stem.octaveUpMonitor { tag("8va") }
          if let equalizer = stem.equalizer, equalizer.shapesSound {
            tag("EQ").opacity(equalizer.bypassed ? 0.4 : 1)
          }
        }
        Color.clear.frame(width: 0, height: 0)
      }
    }
    .shadow(color: .console, radius: 2)
    .padding(.horizontal, 5).frame(maxHeight: .infinity).lineLimit(1)
    .allowsHitTesting(false)
  }

  private var options: some View {
    Button {
      open.toggle()
    } label: {
      Image(systemName: "ellipsis").font(.system(size: 11, weight: .bold))
        .foregroundStyle(Color.ink).frame(width: 18, height: 28).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("\(title) options")
    .tip("\(title) options", "Listen then play, pitch, equalizer and file replacement.")
    .popover(isPresented: $open, arrowEdge: .top) {
      StemPanel(s: s, stem: stem) { open = false }
    }
  }

  private func tag(_ text: String) -> some View {
    Text(text).font(.system(size: 9, weight: .bold)).foregroundStyle(.black)
      .padding(.horizontal, 3).background(Color.signal, in: .capsule)
  }

  private var meter: some View {
    let meters = s.meters
    let gain = stem.gainDB
    return MeterFader(
      meters: meters, slot: slot,
      position: Binding(
        get: { GainTaper.position(of: stem.gainDB) },
        set: { value in
          let next = GainTaper.decibels(at: value)
          if next != stem.gainDB { s.change(stem.kind) { $0.gainDB = next } }
        }), color: stem.kind.color
    )
    .tip("\(title) level", "Drag to set the volume. Double-click for 0 dB.") {
      AnyView(StemReadout(meters: meters, slot: slot, gain: gain))
    }
    .accessibilityLabel("\(title) gain")
    .accessibilityValue(String(format: "%.1f decibels", stem.gainDB))
  }

  private var gain: some View {
    ScrubValue.linear(
      "\(title) gain in dB", level,
      value: s.binding(stem, \.gainDB), range: -96...12, step: 0.1, reset: 0, perPoint: 0.25)
  }
}

/// The frame the console's popovers share. Solid, so the timeline behind stays out of it.
struct Panel<Content: View>: View {
  @ViewBuilder let content: Content
  var body: some View {
    VStack(alignment: .leading, spacing: 10) { content }
      .padding(14).frame(width: 250)
      .controlSize(.small).tint(Color.signal)
      .presentationBackground(Color.console)
  }
}

/// A setting's name on the left and its control on the right.
struct PanelRow<Control: View>: View {
  let title: String
  @ViewBuilder let control: Control
  var body: some View {
    HStack {
      Text(title)
      Spacer()
      control.labelsHidden().fixedSize()
    }
  }
}

struct SourcePanel: View {
  let s: Session
  let close: () -> Void

  var body: some View {
    Panel {
      if s.hasStems {
        PanelRow(title: "Play") {
          Picker("Playback source", selection: s.binding(\.originalMix)) {
            Text("Stems").tag(false)
            Text("Original").tag(true)
          }.pickerStyle(.segmented)
        }
      }
      PanelRow(title: "Channels") {
        Picker("Channels", selection: s.binding(\.mode)) {
          ForEach(ChannelMode.allCases, id: \.self) { Text($0.title).tag($0) }
        }
      }
      Divider()
      StemChoices(s: s, close: close).disabled(s.job != nil)
    }
  }
}

struct StemPanel: View {
  let s: Session
  let stem: StemTrack
  let close: () -> Void

  var body: some View {
    Panel {
      HStack(spacing: 6) {
        Circle().fill(stem.kind.color).frame(width: 8, height: 8)
        Text(stem.external?.name ?? stem.kind.rawValue.capitalized)
          .font(.headline).lineLimit(1).truncationMode(.middle)
      }
      if s.p.stems.count > 1 {
        Button {
          s.alternate(s.alternating == stem.kind ? nil : stem.kind)
          close()
        } label: {
          Text(s.alternating == stem.kind ? "Stop alternating" : "Listen, then play")
            .frame(maxWidth: .infinity)
        }
        .disabled(!s.canAlternate)
        .tip("Listen, then play", s.canAlternate
          ? "Hear this part solo, then play it with the rest of the band. Repeats until stopped."
          : "Loop a phrase and select Stems in Mix first.")
      }
      PanelRow(title: "Follow pitch shift") {
        Toggle("Follow pitch shift", isOn: s.binding(stem, \.followsGlobalPitch))
          .toggleStyle(.switch)
      }
      .tip(
        "Follow pitch shift",
        "When on, this stem moves with the song's semitone and fine tuning controls.")
      if stem.kind == .bass {
        PanelRow(title: "Octave up") {
          Toggle("Octave up", isOn: s.binding(stem, \.octaveUpMonitor)).toggleStyle(.switch)
        }
        .tip(
          "Octave up", "Hear the bass an octave higher to pick out notes. The file is unchanged.",
          keys: ["⌘8"])
      }
      if stem.external != nil {
        PanelRow(title: "Offset in frames") {
          TextField("Frames", value: s.binding(stem, \.alignmentOffsetFrames), format: .number)
            .frame(width: 80)
            .accessibilityLabel("Offset in frames, positive delays playback")
        }
        Button {
          s.align(stem)
        } label: {
          Text("Auto-align").frame(maxWidth: .infinity)
        }.disabled(s.job != nil)
      }
      Button {
        close()
        s.editEQ(of: stem.kind)
      } label: {
        Text("Edit equalizer").frame(maxWidth: .infinity)
      }
      .tip("Edit equalizer", "Shape this stem alone, before the stems are summed.")
      Divider()
      Button {
        close()
        s.importFile(stem.kind)
      } label: {
        Text("Replace with a File…").frame(maxWidth: .infinity)
      }.disabled(s.job != nil)
    }
  }
}
