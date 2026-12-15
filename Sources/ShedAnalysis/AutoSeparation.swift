import Accelerate
import Foundation
import ShedAudio
import ShedCore

/// Auto can use a bundled instrument model or an existing, verified model archive.
public enum InstrumentModel: Sendable {
  case mega(URL)
  case archive(Model, Data)
  case hybrid(URL, Model, Data)

  /// Consult only local archives. A single-instrument request need not run
  /// both networks when one of them supplies that instrument unchanged.
  public static func automatic(
    package: URL?, target: StemKind? = nil,
    installed: (ModelID) async throws -> (model: Model, archive: Data)?
  ) async rethrows -> InstrumentModel? {
    if let target, let package, !SeparationModel.six.sources.contains(target) {
      return .mega(package)
    }
    if let detail = try await installed(.roformer) {
      if let package, target == nil { return .hybrid(package, detail.model, detail.archive) }
      return .archive(detail.model, detail.archive)
    }
    guard let package else { return nil }
    if target == nil || target == .drums || target == .bass {
      for id in [ModelID.demucs, .demucs6] {
        if let local = try await installed(id) { return .hybrid(package, local.model, local.archive) }
      }
    }
    return .mega(package)
  }

  public var instruments: [StemKind] {
    switch self {
    case .mega, .hybrid: MegaSeparator.heads.map(\.1)
    case .archive(let model, _):
      SeparationModel(rawValue: model.id)?.slots.filter { $0 != .other } ?? []
    }
  }

  /// Inputs already share the recording's sample clock. Interpolate estimates
  /// of the same source once, then calculate Other from the selected parts.
  @discardableResult
  static func combine(
    _ estimates: inout [StemKind: PCM], with companion: [StemKind: PCM], model: SeparationModel
  ) throws -> [StemKind: String] {
    var providers = [StemKind: String]()
    for kind in model.sources where kind != .other {
      if model != .detailed && kind != .drums && kind != .bass { continue }
      try Task.checkCancellation()
      guard let fixed = companion[kind], let mega = estimates[kind],
        fixed.rate == mega.rate, fixed.left.count == mega.left.count
      else { throw CocoaError(.fileReadCorruptFile) }
      // Keep Detailed's shared parts intact. Mega sometimes misses entire
      // kits, so use the HTDemucs kit alone when their waveforms disagree.
      if let id = model.blendID(for: kind), shouldBlend(kind, fixed: fixed, mega: mega) {
        let weight: Float = kind == .bass ? 0.4 : 0.7
        estimates[kind] = PCM(
          rate: fixed.rate, left: vDSP.linearInterpolate(mega.left, fixed.left, using: weight),
          right: vDSP.linearInterpolate(mega.right, fixed.right, using: weight))
        providers[kind] = id
      } else {
        estimates[kind] = fixed
        providers[kind] = model.rawValue
      }
    }
    return providers
  }

  private static func shouldBlend(_ kind: StemKind, fixed: PCM, mega: PCM) -> Bool {
    func dot(_ x: PCM, _ y: PCM) -> Double {
      Double(vDSP.dot(x.left, y.left)) + Double(vDSP.dot(x.right, y.right))
    }
    let power = dot(fixed, fixed), other = dot(mega, mega)
    // A missing line would attenuate the fixed model by up to 8 dB.
    guard power > 0, other >= power * 0.5 else { return false }
    // Never cancel an out-of-phase estimate against the fixed part.
    let minimum = kind == .bass ? 0.0 : 0.9
    return dot(fixed, mega) > minimum * sqrt(power * other)
  }

  private func estimates(_ pcm: PCM, source: AudioSourceRef, progress: ProgressHandler) async throws
    -> (parts: [StemKind: PCM], providers: [StemKind: String])
  {
    switch self {
    case .mega(let url):
      return (try await MegaSeparator.separate(pcm, package: url, progress: progress), [:])
    case .hybrid(let url, let model, let data):
      guard let fixed = SeparationModel(rawValue: model.id) else {
        throw CocoaError(.fileReadCorruptFile)
      }
      var estimates = try await MegaSeparator.separate(pcm, package: url) { progress(0.5 * $0) }
      try Task.checkCancellation()
      let companion = try await InstrumentModel.archive(model, data).estimates(pcm, source: source) {
        progress(0.5 + 0.5 * $0)
      }
      let providers = try Self.combine(&estimates, with: companion.parts, model: fixed)
      return (estimates, providers)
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
      let parts = Dictionary(uniqueKeysWithValues: zip(fixed.sources, raw))
      return (parts, parts.mapValues { _ in model.id })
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
    return try Self.assemble(raw.parts, mix: pcm, source: source, providers: raw.providers,
                             isolating: target, progress: progress)
  }

  static func assemble(
    _ raw: [StemKind: PCM], mix: PCM, source: AudioSourceRef,
    providers: [StemKind: String] = [:], isolating target: StemKind? = nil, progress: ProgressHandler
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
      let provider = providers[kind] ?? StemTrack.megaID
      let origin = kind == .other ? StemTrack.residualID : provider
      result.append(try StemAsset(output[index], kind: kind, generator: origin, source: source))
      progress(0.9 + 0.1 * Double(index + 1) / Double(order.count))
    }
    try Task.checkCancellation()
    return result
  }
}

public enum InstrumentError: LocalizedError {
  case noSignal, changed, imported, missingEditedPart(StemKind)
  public var errorDescription: String? {
    switch self {
    case .noSignal: "No clear part found. Try isolating another instrument."
    case .changed: "The mix changed during separation. Try again."
    case .missingEditedPart(let kind):
      "Auto missed \(kind.rawValue.capitalized). Kept your mix to preserve that part."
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
      let relative: Double = switch kind {
      case .drums, .bass: 0.001
      case .piano: 0.004
      case .organ, .synth: 0.025
      default: 0.0063
      }
      for i in windows.indices {
        let floor = mean * Double(windows[i].count)
        // Use a per-instrument phrase floor and require -34 dB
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
    // A louder synth estimate can contain the entire bass or drum line.
    // Give the rhythm section 6 dB of priority. A faint copy of a lead
    // must still lose to the lead itself.
    func priority(_ kind: StemKind) -> Double { kind == .drums || kind == .bass ? 4 : 1 }
    candidates.sort {
      let lhs = priority($0.kind) * $0.energy, rhs = priority($1.kind) * $1.energy
      return lhs == rhs ? $0.kind.slot < $1.kind.slot : lhs > rhs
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
      // Reject bleed when selected parts already account for most
      // of this estimate's contribution to the mix.
      if !duplicate && (target != nil || explained < dot(mix) * 0.55) { accepted.append(value) }
    }
    return accepted.map(\.kind).sorted { $0.slot < $1.slot }
  }
}
