import ShedCore
import SwiftUI

extension Color {
  // Okabe-Ito, so stems stay distinct with colour-vision deficiencies.
  static let drums = Color(red: 0.34, green: 0.71, blue: 0.91)
  static let bass = Color(red: 0, green: 0.62, blue: 0.45)
  static let vocals = Color(red: 0.80, green: 0.47, blue: 0.65)
  static let other = Color(red: 0.90, green: 0.62, blue: 0)
  static let mute = Color(red: 0.84, green: 0.37, blue: 0)
  static let solo = Color(red: 0.94, green: 0.89, blue: 0.26)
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

/// A slider without tick marks that fills from its resting point. Double-click resets it.
struct Fader: View {
  @Binding var position: Double
  let rest: Double
  var vertical = false
  var color = Color.signal
  var step = 0.02
  @Environment(\.isEnabled) private var enabled
  private let knob: CGFloat = 14

  private func point(_ p: Double, in size: CGSize) -> CGPoint {
    let length = max(1, (vertical ? size.height : size.width) - knob)
    return vertical
      ? CGPoint(x: size.width / 2, y: knob / 2 + (1 - p) * length)
      : CGPoint(x: knob / 2 + p * length, y: size.height / 2)
  }

  private func length(_ size: CGSize) -> CGFloat {
    max(1, (vertical ? size.height : size.width) - knob)
  }

  private func drag(to location: CGPoint, in size: CGSize) {
    let offset: CGFloat = (vertical ? location.y : location.x) - knob / 2
    let fraction = Double(offset / length(size))
    position = min(1, max(0, vertical ? 1 - fraction : fraction))
  }

  // Kept apart from `body`: Xcode 26 cannot type-check it as one expression.
  private func rail(_ size: CGSize) -> some View {
    let from: CGPoint = point(rest, in: size)
    let to: CGPoint = point(position, in: size)
    var fill = Path()
    fill.move(to: from)
    fill.addLine(to: to)
    let groove = Capsule().fill(Color.primary.opacity(0.12))
      .frame(width: vertical ? 4 : nil, height: vertical ? nil : 4)
    let notch = Capsule().fill(Color.primary.opacity(0.35))
      .frame(width: vertical ? 12 : 2, height: vertical ? 2 : 12)
      .position(from)
    let level = fill.stroke(color, style: StrokeStyle(lineWidth: 4, lineCap: .round))
    let thumb = Circle().fill(Color.white)
      .shadow(color: Color.black.opacity(0.35), radius: 1.5, y: 1)
      .frame(width: knob, height: knob)
      .position(to)
    return ZStack {
      groove
      notch
      level
      thumb
    }
  }

  var body: some View {
    GeometryReader { geo in
      rail(geo.size)
        .contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 0).onChanged { drag(to: $0.location, in: geo.size) }
        )
        .simultaneousGesture(TapGesture(count: 2).onEnded { position = rest })
    }
    .frame(width: vertical ? 24 : nil, height: vertical ? nil : 18)
    .opacity(enabled ? 1 : 0.4)
    .focusable(enabled, interactions: .activate)
    .onMoveCommand { move in
      switch move {
      case .up, .right: position = min(1, position + step)
      case .down, .left: position = max(0, position - step)
      @unknown default: break
      }
    }
    .accessibilityAdjustableAction {
      position = min(1, max(0, position + ($0 == .increment ? step : -step)))
    }
  }
}

/// A compact on/off button that fills with colour when on.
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

struct ConsoleView: View {
  let s: Session
  let short: Bool
  private var compact: Bool { s.console == .compact }
  private var showEQ: Bool { !compact && (!short || s.console == .eq) }

  var body: some View {
    Group {
      if compact {
        compactBar
      } else {
        VStack(spacing: 6) {
          header
          HStack(spacing: 12) {
            if !short || !showEQ {
              strips(vertical: true)
                .frame(width: short ? nil : 352)
            }
            OutputMeter(meters: s.meters, vertical: true).frame(width: 36)
            if showEQ { Equalizer(s: s) }
          }
        }
      }
    }
    .padding(.horizontal, 12).padding(.vertical, 7)
    .frame(height: compact ? 60 : (short ? 164 : 202))
    .background(Color.console).controlSize(.small)
    .onChange(of: short) { _, small in
      if !small && s.console == .stems { s.console = .eq }
    }
  }

  private var compactBar: some View {
    HStack(spacing: 10) {
      VStack(spacing: 4) {
        Button {
          s.console = short ? .stems : .eq
        } label: {
          Label("Stems", systemImage: "slider.vertical.3")
        }.buttonStyle(.plain).font(.callout.bold())
          .tip("Expand console", "Open the mixer and output controls.")
        source
      }.frame(width: 78)
      strips(vertical: false)
      VStack(spacing: 3) {
        if s.p.mode != .stereo { channelAlert }
        OutputMeter(meters: s.meters)
      }.frame(width: 92)
      Button {
        s.toggleEQ()
      } label: {
        Label("EQ", systemImage: "chevron.up")
      }.accessibilityLabel("Open equalizer")
        .tip("Equalizer", "Show the spectrum and edit bands.", keys: ["E"])
    }
  }

  private var header: some View {
    HStack(spacing: 10) {
      if short {
        Picker("Console", selection: Binding(get: { s.console }, set: { s.console = $0 })) {
          Text("Stems").tag(Session.Console.stems)
          Text("EQ").tag(Session.Console.eq)
        }.labelsHidden().pickerStyle(.segmented).fixedSize()
          .tip("Console", "Switch between the stem mixer and equalizer.", keys: ["E"])
      } else {
        Label("Stems", systemImage: "slider.vertical.3").font(.headline)
      }
      source.fixedSize()
      Spacer(minLength: 2)
      Picker("Channels", selection: s.binding(\.mode)) {
        ForEach(ChannelMode.allCases, id: \.self) { mode in
          Text(mode.title).tag(mode)
        }
      }.pickerStyle(.segmented).fixedSize()
        .tip("Channels", "Monitor stereo, sum to mono, isolate one side or cancel the center.")
      Spacer(minLength: 2)
      Button {
        s.console = .compact
      } label: {
        Label("Collapse", systemImage: "chevron.down")
      }.tip("Collapse console", "Keep the mixer and output meter in a compact strip.")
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
    Menu {
      if !s.p.stems.isEmpty && !s.missingStems {
        Picker("Playback source", selection: s.binding(\.originalMix)) {
          Text("Stems").tag(false)
          Text("Original mix").tag(true)
        }
        Divider()
      }
      Button(s.p.stems.isEmpty ? "Separate Stems…" : "Separate Again…") { s.separate() }
        .disabled(s.job != nil)
      Menu("Import Stem…") {
        ForEach(StemKind.allCases, id: \.self) { kind in
          Button(kind.rawValue.capitalized) { s.importFile(kind) }
        }
      }.disabled(s.job != nil)
    } label: {
      Text(s.p.originalMix || s.p.stems.isEmpty || s.missingStems ? "Original" : "Mix")
    }.accessibilityLabel("Playback source and stem options")
      .tip("Playback source", "Switch between the original and stems, separate or import parts.")
  }

  @ViewBuilder private func strips(vertical: Bool) -> some View {
    if s.missingStems || s.p.stems.isEmpty {
      Text(
        s.missingStems
          ? "Stem cache missing or damaged. Playing the original. Separate again or reimport."
          : "Playing the original recording"
      )
      .font(.callout).foregroundStyle(Color.ink).frame(maxWidth: .infinity)
    } else {
      Strips(s: s, vertical: vertical)
    }
  }
}

/// Reads the mix itself, so a dragged fader reruns the strips and not the console.
private struct Strips: View {
  let s: Session
  let vertical: Bool

  var body: some View {
    HStack(spacing: vertical ? 4 : 10) {
      ForEach(s.mix.stems) { stem in
        Strip(s: s, stem: stem, vertical: vertical)
          .equatable()
          .modifier(
            ResultArrival(animate: s.importProgress != nil, delay: Double(stem.kind.slot) * 0.055)
          )
          .frame(maxWidth: .infinity)
      }
    }
  }
}

/// Equal while its stem is unchanged, so dragging one fader leaves the other strips be.
private struct Strip: View, @MainActor Equatable {
  let s: Session
  let stem: StemTrack
  private func binding<T>(_ key: WritableKeyPath<StemTrack, T>) -> Binding<T> {
    Binding(
      get: { stem[keyPath: key] },
      set: { value in s.change(stem.kind) { $0[keyPath: key] = value } })
  }
  private var color: Color {
    switch stem.kind {
    case .drums: .drums
    case .bass: .bass
    case .vocals: .vocals
    case .other: .other
    }
  }
  let vertical: Bool
  @State private var aligning = false
  static func == (a: Strip, b: Strip) -> Bool { a.stem == b.stem && a.vertical == b.vertical }
  private var title: String { stem.kind.rawValue.capitalized }
  private var slot: Int { stem.kind.slot }

  var body: some View {
    VStack(spacing: 3) {
      if vertical {
        name
        HStack(spacing: 6) {
          meter
          VStack(spacing: 4) {
            pitch
            gain
          }
        }
        switches
      } else {
        HStack(spacing: 3) {
          name
          Spacer(minLength: 0)
          pitch
          switches
        }
        HStack(spacing: 4) {
          meter
          gain
        }
      }
    }
  }

  private var name: some View {
    HStack(spacing: 3) {
      Circle().fill(color).frame(width: 7, height: 7)
      Text(title).font(.system(size: 11, weight: .bold))
      if let external = stem.external {
        Button {
          aligning.toggle()
        } label: {
          Image(systemName: "arrow.left.and.right")
        }
        .font(.caption).buttonStyle(.plain).accessibilityLabel("Align \(title)")
        .tip("Stem timing", external.name)
        .popover(isPresented: $aligning) {
          VStack(alignment: .leading) {
            Text(external.name).font(.headline)
            LabeledContent("Frames") {
              TextField("Frames", value: binding(\.alignmentOffsetFrames), format: .number)
                .accessibilityLabel("Offset in frames, positive delays playback")
            }
            Button("Auto-align") { s.align(stem) }.disabled(s.job != nil)
          }.padding(14).frame(width: 240)
        }
      }
    }.fixedSize()
  }

  private var pitch: some View {
    let layout =
      vertical ? AnyLayout(VStackLayout(spacing: 3)) : AnyLayout(HStackLayout(spacing: 3))
    return layout {
      if stem.kind == .bass {
        Chip(title: "8va", isOn: binding(\.octaveUpMonitor))
          .tip(
            "Octave up", "Hear the bass an octave higher to pick out notes. The file is unchanged.",
            keys: ["⌘8"]
          )
          .accessibilityLabel("Bass up one octave")
      }
      Chip(title: "♯♭", isOn: binding(\.followsGlobalPitch))
        .tip(
          "Follow pitch shift",
          "When on, this stem moves with the song's semitone and fine tuning controls."
        )
        .accessibilityLabel("\(title) follows global pitch")
    }
  }

  private var switches: some View {
    HStack(spacing: 3) {
      Chip(title: "M", isOn: binding(\.isMuted), color: .mute)
        .tip("Mute \(title.lowercased())", keys: ["⌥\(slot + 1)"])
        .accessibilityLabel("Mute \(title)")
      Chip(title: "S", isOn: binding(\.isSoloed), color: .solo)
        .tip("Solo \(title.lowercased())", keys: ["⌘\(slot + 1)"])
        .accessibilityLabel("Solo \(title)")
    }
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
        }), color: color, vertical: vertical
    )
    .tip("\(title) level", "Drag to set the volume. Double-click for 0 dB.") {
      AnyView(StemReadout(meters: meters, slot: slot, gain: gain))
    }
    .accessibilityLabel("\(title) gain")
    .accessibilityValue(String(format: "%.1f decibels", stem.gainDB))
  }

  private var gain: some View {
    ScrubValue.linear(
      "\(title) gain in dB",
      stem.gainDB <= -96 ? "Off" : String(format: "%+.1f", stem.gainDB),
      value: binding(\.gainDB), range: -96...12, step: 0.1, reset: 0, perPoint: 0.25
    )
    .frame(width: 42)
  }
}
