import CoreGraphics
import Foundation
import Observation
import ShedAnalysis
import ShedAudio
import ShedCore

struct RollInput: Hashable, Sendable {
  let id: UUID?
  let offset: Int64
  let kind: StemKind?

  init(_ stem: StemTrack? = nil) {
    id = stem?.id
    offset = stem?.alignmentOffsetFrames ?? 0
    kind = stem?.kind
  }
}

@MainActor @Observable final class RollData {
  var notes: [PitchNote]?
  var spectrum: RollImage?
  var noteError: String?
  var spectrumError: String?
}

/// One note worker and one CQT worker per document, independent of foreground analysis.
/// Keep only the current alignment of each asset. Results for a replaced slot die with it.
@MainActor @Observable final class RollCache {
  private(set) var entries = [RollInput: RollData]()
  private(set) var missingModel = false
  @ObservationIgnored private var sources = [(RollInput, PCM)]()
  @ObservationIgnored private var tuning = 0.0
  @ObservationIgnored private var detect: Detector?
  @ObservationIgnored private(set) var notesTask: Task<Void, Never>?
  @ObservationIgnored private(set) var imageTask: Task<Void, Never>?
  @ObservationIgnored private var detecting: RollInput?
  @ObservationIgnored private var imaging: RollInput?

  typealias Detector = @Sendable (PCM, RollInput) async throws -> [PitchNote]

  func use(_ detector: Detector?) {
    detect = detector
    missingModel = detector == nil
    prepare()
  }

  func use(_ model: Model, _ archive: Data) {
    use { pcm, input in
      try await BasicPitch.notes(
        pcm, offset: input.offset, bass: input.kind == .bass,
        model: model, archive: archive
      ) { _ in }
    }
  }

  func update(_ inputs: [(RollInput, PCM)], tuning: Double) {
    self.tuning = tuning
    sources = inputs
    var next = [RollInput: RollData]()
    for (input, _) in inputs { next[input] = entries[input] ?? RollData() }
    entries = next
    if let detecting, next[detecting] == nil {
      notesTask?.cancel()
      clearNoteTask()
    }
    if let imaging, next[imaging] == nil {
      imageTask?.cancel()
      clearImageTask()
    }
    prepare()
  }

  func prioritize(_ input: RollInput) {
    if let i = sources.firstIndex(where: { $0.0 == input }), i != 0 {
      sources.insert(sources.remove(at: i), at: 0)
    }
  }

  func retry(_ input: RollInput) {
    entries[input]?.noteError = nil
    entries[input]?.spectrumError = nil
    prioritize(input)
    prepare()
  }

  private func clearNoteTask() {
    detecting = nil
    notesTask = nil
  }

  private func clearImageTask() {
    imaging = nil
    imageTask = nil
  }

  private func prepare() {
    for (input, pcm) in sources {
      guard let data = entries[input] else { continue }
      if let detect, notesTask == nil, data.notes == nil, data.noteError == nil {
        detecting = input
        notesTask = Task.detached(priority: .utility) { [weak self] in
          do {
            let notes = try await detect(pcm, input)
            await self?.finishNotes(input, notes, nil)
          } catch { await self?.finishNotes(input, nil, error.localizedDescription) }
        }
      }
      if imageTask == nil, data.spectrum == nil, data.spectrumError == nil {
        imaging = input
        imageTask = Task.detached(priority: .background) { [weak self, tuning] in
          do {
            let value = try await RollImage.make(pcm, offset: input.offset, tuning: tuning)
            await self?.finishImage(input, value, nil)
          } catch { await self?.finishImage(input, nil, error.localizedDescription) }
        }
      }
    }
  }

  private func finishNotes(_ input: RollInput, _ notes: [PitchNote]?, _ error: String?) {
    guard !Task.isCancelled, detecting == input else { return }
    entries[input]?.notes = notes
    entries[input]?.noteError = error
    clearNoteTask()
    prepare()
  }

  private func finishImage(_ input: RollInput, _ image: RollImage?, _ error: String?) {
    guard !Task.isCancelled, imaging == input else { return }
    entries[input]?.spectrum = image
    entries[input]?.spectrumError = error
    clearImageTask()
    prepare()
  }

  func close() {
    update([], tuning: 0)
    detect = nil
  }
}

extension Session {
  var rollInput: RollInput {
    rollSources.first { $0.kind == rollStem } ?? RollInput()
  }

  func refreshRollSources() {
    let next = [RollInput()] + p.stems.filter { assets[$0.id] != nil }.map { RollInput($0) }
    guard next != rollSources else { return }
    rollSources = next
    if rollInput.id == nil { rollStem = nil }
    let inputs = next.map { ($0, $0.id.flatMap { assets[$0]?.pcm } ?? track.pcm) }
    rollCache.update(inputs, tuning: p.primarySource.detectedTuningCents)
    rollCache.prioritize(rollInput)
  }

  func prepareRoll() {
    refreshRollSources()
    pitchCheck = Task(priority: .utility) { [weak self] in
      guard let self else { return }
      let pitch = try? await downloaded(.pitch)
      guard !Task.isCancelled else { return }
      if let pitch { rollCache.use(pitch.model, pitch.archive) } else { rollCache.use(nil) }
    }
  }
}

struct RollImage: Sendable {
  let image: CGImage
  let hop: Int64
  static func make(_ pcm: ShedAudio.PCM, offset: Int64, tuning: Double)
    async throws -> RollImage
  {
    let data = try await Spectrum.compute(pcm.delayed(by: offset), tuning: tuning)
    let width = data.columns.count
    var pixels = [UInt8](repeating: 0, count: width * 88 * 4)
    for (i, column) in data.columns.enumerated() {
      if i % 256 == 0 { try Task.checkCancellation() }
      for (j, energy) in column.enumerated() where energy > 0.005 {
        let k = ((87 - j) * width + i) * 4
        let intensity = min(1, max(0, (log10(energy) + 2.3) / 2))
        pixels[k] = UInt8(75 * intensity)
        pixels[k + 1] = UInt8(175 * intensity)
        pixels[k + 2] = UInt8(255 * intensity)
        pixels[k + 3] = UInt8(255 * intensity)
      }
    }
    guard let provider = CGDataProvider(data: Data(pixels) as CFData),
      let image = CGImage(
        width: width, height: 88, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    else { throw CocoaError(.fileReadCorruptFile) }
    return RollImage(image: image, hop: data.hop)
  }
}
