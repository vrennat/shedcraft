import Accelerate
import Foundation
import ShedAudio
import ShedCore

/// Auto can use a bundled instrument model or an existing, verified model archive.
public enum InstrumentModel: Sendable {
  case mega(URL)
  case archive(Model, Data)
  case hybrid(URL, Model, Data)

  /// Detailed improved these parts on the local reference set. Each part has
  /// exactly one provider. Never add two estimates of the same instrument.
  static let detailedParts: Set<StemKind> = [.piano, .drums, .bass]

  public static func automatic(
    package: URL?, detailed: (model: Model, archive: Data)?, target: StemKind? = nil
  ) -> InstrumentModel? {
    if let detailed {
      if let package {
        guard let target else { return .hybrid(package, detailed.model, detailed.archive) }
        if !detailedParts.contains(target) { return .mega(package) }
      }
      return .archive(detailed.model, detailed.archive)
    }
    return package.map { .mega($0) }
  }

  public var instruments: [StemKind] {
    switch self {
    case .mega, .hybrid: MegaSeparator.heads.map(\.1)
    case .archive(let model, _):
      SeparationModel(rawValue: model.id)?.slots.filter { $0 != .other } ?? []
    }
  }

  private var id: String {
    switch self {
    case .mega, .hybrid: StemTrack.megaID
    case .archive(let model, _): model.id
    }
  }

  private func estimates(_ pcm: PCM, source: AudioSourceRef, progress: ProgressHandler) async throws
    -> [StemKind: PCM]
  {
    switch self {
    case .mega(let url):
      return try await MegaSeparator.separate(pcm, package: url, progress: progress)
    case .hybrid(let url, let model, let data):
      guard model.id == SeparationModel.detailed.rawValue else { throw CocoaError(.fileReadCorruptFile) }
      var estimates = try await MegaSeparator.separate(pcm, package: url) { progress(0.5 * $0) }
      try Task.checkCancellation()
      let specialist = try await InstrumentModel.archive(model, data).estimates(pcm, source: source) {
        progress(0.5 + 0.5 * $0)
      }
      for kind in Self.detailedParts { estimates[kind] = specialist[kind] }
      return estimates
    case .archive(let model, let data):
      guard let fixed = SeparationModel(rawValue: model.id) else {
        throw CocoaError(.fileReadCorruptFile)
      }
      let raw: [PCM]
      if fixed == .detailed {
        raw = try await RoFormer(model: model, archive: data)
          .rawStems(pcm, source: source, progress: progress)
      } else {
        raw = try await Demucs(model: model, archive: data)
          .rawStems(pcm, source: source, progress: progress, predictionTime: { _ in })
      }
      return Dictionary(uniqueKeysWithValues: zip(fixed.sources, raw))
    }
  }

  /// For an additional instrument the input is the existing Other track. No other
  /// part is re-separated and the two new signals still sum to the original Other.
  public func split(
    _ pcm: PCM, source: AudioSourceRef, isolating target: StemKind? = nil,
    progress: ProgressHandler
  ) async throws -> [StemAsset] {
    guard pcm.rate == source.sampleRate, pcm.left.count == source.frameCount,
      target.map(instruments.contains) != false else { throw CocoaError(.fileReadCorruptFile) }
    let raw = try await estimates(pcm, source: source) { progress($0 * 0.9) }
    let detailed: Set<StemKind>
    if case .hybrid = self { detailed = Self.detailedParts } else { detailed = [] }
    return try Self.assemble(raw, mix: pcm, source: source, generator: id, detailed: detailed,
                             isolating: target, progress: progress)
  }

  static func assemble(
    _ raw: [StemKind: PCM], mix: PCM, source: AudioSourceRef, generator: String,
    detailed: Set<StemKind> = [], isolating target: StemKind? = nil, progress: ProgressHandler
  ) throws -> [StemAsset] {
    let active = try InstrumentSelection.choose(raw, in: mix, isolating: target)
    guard !active.isEmpty else { throw InstrumentError.noSignal }
    let order = active + [.other]
    let stems = try active.map { kind -> PCM in
      guard let pcm = raw[kind] else { throw CocoaError(.fileReadCorruptFile) }
      return pcm
    }
    let output = SegmentPipeline.balanced(stems + [mix], against: mix, order: order)
    var result = [StemAsset]()
    for (index, kind) in order.enumerated() {
      try Task.checkCancellation()
      let provider = detailed.contains(kind) ? SeparationModel.detailed.rawValue : generator
      let origin = kind == .other ? StemTrack.residualID : provider
      result.append(try StemAsset(output[index], kind: kind, generator: origin, source: source))
      progress(0.9 + 0.1 * Double(index + 1) / Double(order.count))
    }
    try Task.checkCancellation()
    return result
  }
}

public enum InstrumentError: LocalizedError {
  case noSignal, changed, imported
  public var errorDescription: String? {
    switch self {
    case .noSignal: "No clear part found. Try another instrument or separation model."
    case .changed: "The mix changed during separation. Try again."
    case .imported: "This mix contains imported parts. Isolate another instrument from Other."
    }
  }
}

enum InstrumentSelection {
  /// Measure sustained local activity, so an entrance late in a long song can
  /// qualify. Ignore low-level tails, isolated clicks and quiet copies of a lead.
  static func choose(_ raw: [StemKind: PCM], in mix: PCM, isolating target: StemKind? = nil)
    throws -> [StemKind]
  {
    let length = mix.left.count
    let width = max(1, Int(mix.rate / 2))
    let windows = stride(from: 0, to: length, by: width).map { $0..<min(length, $0 + width) }
    func power(_ pcm: PCM) throws -> [Double] {
      guard pcm.rate == mix.rate, pcm.left.count == length else { throw CocoaError(.fileReadCorruptFile) }
      return try windows.map { range in
        let energy = Double(vDSP.sumOfSquares(pcm.left[range]) + vDSP.sumOfSquares(pcm.right[range]))
        guard energy.isFinite else { throw CocoaError(.fileReadCorruptFile) }
        return energy
      }
    }
    let reference = try power(mix)
    let mean = reference.reduce(0, +) / Double(length)
    guard mean > 1e-12 else { return [] }
    var candidates: [(kind: StemKind, pcm: PCM, energy: Double)] = []
    for (kind, pcm) in raw where kind != .other && (target == nil || kind == target) {
      try Task.checkCancellation()
      let energy = try power(pcm)
      var run = 0, longest = 0, accents = 0
      // Synth and organ frequently share harmonics with guitar or keys.
      let relative = (kind == .organ || kind == .synth) ? 0.025 : 0.0063
      for i in windows.indices {
        let floor = mean * Double(windows[i].count)
        // Require -22 dB within a phrase (-16 for synth/organ) and -34 dB
        // relative to the song. Keep two distinct strong stabs even across rests.
        if energy[i] > max(reference[i] * 0.1, floor * 0.01) { accents += 1 }
        let threshold = target == nil ? max(reference[i] * relative, floor * 0.0004) : floor * 0.00001
        run = energy[i] > threshold ? run + windows[i].count : 0
        longest = max(longest, run)
      }
      if accents >= 2 || longest >= min(length, width * (target == nil ? 2 : 1)) {
        candidates.append((kind, pcm, energy.reduce(0, +)))
      }
    }
    candidates.sort {
      $0.energy == $1.energy ? $0.kind.slot < $1.kind.slot : $0.energy > $1.energy
    }
    var accepted: [(kind: StemKind, pcm: PCM, energy: Double)] = []
    for value in candidates {
      try Task.checkCancellation()
      func dot(_ other: PCM) -> Double {
        Double(vDSP.dot(other.left, value.pcm.left)) + Double(vDSP.dot(other.right, value.pcm.right))
      }
      var explained = 0.0
      let duplicate = accepted.contains { previous in
        let cross = dot(previous.pcm)
        explained += cross
        return abs(cross) > 0.72 * sqrt(value.energy * previous.energy)
      }
      // Reject bleed when louder selected parts already account for most
      // of this estimate's contribution to the mix.
      if !duplicate && (target != nil || explained < dot(mix) * 0.55) { accepted.append(value) }
    }
    return accepted.map(\.kind).sorted { $0.slot < $1.slot }
  }
}
