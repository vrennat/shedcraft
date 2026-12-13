import AppKit
import ShedAnalysis
import ShedAudio
import ShedCore
import SwiftUI
import UniformTypeIdentifiers

struct EnginePicker: View {
  let label: String
  @Binding var selection: StretchEngine
  var body: some View {
    Picker(label, selection: $selection) {
      ForEach(StretchEngine.allCases, id: \.self) { Text($0.rawValue).tag($0) }
    }
  }
}

extension Session {
  var monitor: Project {
    var result = p
    if p.originalMix == true || missingStems { result.stems = [] }
    return result
  }
  var missingStems: Bool { p.stems.contains { assets[$0.id] == nil } }
  var audio: StemAudio {
    var current = StemAudio()
    for stem in p.stems { current[stem.id] = assets[stem.id]?.pcm }
    return current
  }

  func change(_ kind: StemKind, _ body: (inout StemTrack) -> Void) {
    edit { project in
      guard let index = project.stems.firstIndex(where: { $0.kind == kind }) else { return }
      body(&project.stems[index])
    }
  }

  func separate() {
    guard job == nil, let url = Bundle.main.url(forResource: "registry", withExtension: "json")
    else { return }
    do {
      let manager = try ModelDownloadManager(registry: url)
      run("Checking model") { session in
        let data = await Task.detached(priority: .utility) { try? manager.installed() }.value
        try Task.checkCancellation()
        let archive: Data
        if let data {
          archive = data
        } else {
          guard !session.suspended, let window = NSApp.keyWindow else { return }
          let sheet = NSAlert()
          let m = manager.model
          sheet.messageText = "Download \(m.displayName)?"
          sheet.informativeText = """
            \(m.weightsLicenseSummary)

            Code license · \(m.codeLicense)
            \(m.upstreamURL.absoluteString)

            \(m.sizeBytes / 1_000_000) MB from Hugging Face. The model stays in Application Support until you remove it.
            """
          sheet.addButton(withTitle: "Download and Separate")
          sheet.addButton(withTitle: "Cancel")
          guard await sheet.beginSheetModal(for: window) == .alertFirstButtonReturn else { return }
          try Task.checkCancellation()
          archive = try await manager.download(progress: session.report("Downloading"))
        }
        try Task.checkCancellation()
        session.phase = "Preparing HTDemucs"
        session.fraction = 0
        let separator = try Demucs(model: manager.model, archive: archive)
        let result = try await separator.split(
          session.track.pcm, source: session.p.primarySource,
          progress: session.report("Separating"))
        try Task.checkCancellation()
        session.install(result)
      }
    } catch { stemMessage = error.localizedDescription }
  }

  private func install(_ additions: [StemAsset]) {
    guard !suspended else { return }
    for asset in additions { assets[asset.track.id] = asset }
    edit { project in
      project.originalMix = nil
      for asset in additions {
        var next = asset.track
        if let old = project.stems.first(where: { $0.kind == next.kind }) {
          next.gainDB = old.gainDB
          next.isMuted = old.isMuted
          next.isSoloed = old.isSoloed
          next.followsGlobalPitch = old.followsGlobalPitch
          next.octaveUpMonitor = old.octaveUpMonitor
          if old.external?.sha256 == next.external?.sha256 {
            next.alignmentOffsetFrames = old.alignmentOffsetFrames
          }
        }
        project.stems.removeAll { $0.kind == next.kind }
        project.stems.append(next)
      }
      project.stems.sort { $0.kind.slot < $1.kind.slot }
    }
  }
  func importFile(_ kind: StemKind) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.audio, .movie]
    guard panel.runModal() == .OK, let file = panel.url else { return }
    run("Importing \(kind.rawValue)") { session in
      let asset = try await ExternalStem.load(file, kind: kind, source: session.p.primarySource)
      try Task.checkCancellation()
      session.install([asset])
    }
  }
  func align(_ stem: StemTrack) {
    guard let asset = assets[stem.id] else { return }
    run("Matching timing") { session in
      let mix = session.track.pcm
      let lag = try await Task.detached { try ExternalStem.offset(mix: mix, stem: asset.pcm) }.value
      try Task.checkCancellation()
      session.change(stem.kind) { if $0.id == stem.id { $0.alignmentOffsetFrames = lag } }
    }
  }
  private func run(_ title: String, _ work: @escaping @MainActor (Session) async throws -> Void) {
    guard job == nil, !suspended else { return }
    phase = title
    stemMessage = ""
    fraction = 0
    job = Task {
      defer {
        job = nil
        phase = ""
      }
      do { try await work(self) } catch {
        stemMessage = Task.isCancelled ? "Cancelled" : error.localizedDescription
      }
    }
  }
  private func report(_ title: String) -> ProgressHandler {
    { [weak self] value in
      Task { @MainActor in
        guard let self, self.job != nil else { return }
        self.phase = title
        self.fraction = value
      }
    }
  }
}

struct Mixer: View {
  @Bindable var s: Session
  var body: some View {
    EnginePicker(label: "Engine", selection: s.binding(\.engine))
    Divider()
    Text("Stems").font(.headline)
    if s.job != nil {
      ProgressView(value: s.fraction > 0 ? s.fraction : nil) { Text(s.phase) }
      Button("Cancel") { s.job?.cancel() }
    } else {
      Button("Separate Stems…") { s.separate() }
      Menu("Import stem…") {
        ForEach(StemKind.allCases, id: \.self) { kind in
          Button(kind.rawValue.capitalized) { s.importFile(kind) }
        }
      }
    }
    if !s.stemMessage.isEmpty { Text(s.stemMessage).font(.callout) }
    if s.missingStems {
      Text(
        "Stem cache missing or damaged. Playing the original. Separate again or reimport the missing tracks."
      )
    } else if !s.p.stems.isEmpty {
      Toggle(
        "Play original mix",
        isOn: Binding(
          get: { s.p.originalMix == true }, set: { value in s.edit { $0.originalMix = value } }))
    }
    ForEach(s.p.stems) { stem in
      Strip(s: s, stem: stem).disabled(s.assets[stem.id] == nil || s.p.originalMix == true)
    }
  }
}

private struct Strip: View {
  let s: Session
  let stem: StemTrack
  private func binding<T>(_ key: WritableKeyPath<StemTrack, T>) -> Binding<T> {
    Binding(
      get: { stem[keyPath: key] },
      set: { value in s.change(stem.kind) { $0[keyPath: key] = value } })
  }
  var body: some View {
    let title = stem.kind.rawValue.capitalized
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(title).bold()
        Spacer()
        Toggle("M", isOn: binding(\.isMuted)).accessibilityLabel("Mute \(title)")
        Toggle("S", isOn: binding(\.isSoloed)).accessibilityLabel("Solo \(title)")
        if stem.kind == .bass { Toggle("+8va", isOn: binding(\.octaveUpMonitor)) }
      }.toggleStyle(.button)
      HStack {
        Slider(value: binding(\.gainDB), in: -96...12, step: 0.5).accessibilityLabel(
          "\(title) gain")
        Text(String(format: "%+.1f dB", stem.gainDB)).monospacedDigit()
      }
      Toggle("Follow Global Pitch", isOn: binding(\.followsGlobalPitch)).accessibilityLabel(
        "\(title) follows global pitch")
      if let external = stem.external {
        Text(external.name).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
        HStack {
          TextField("Frames", value: binding(\.alignmentOffsetFrames), format: .number)
            .accessibilityLabel("Offset in frames, positive delays playback")
          Button("Auto-align") { s.align(stem) }.disabled(s.job != nil)
        }
      }
    }.controlSize(.small)
  }
}
