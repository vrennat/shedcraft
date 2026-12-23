import AVFoundation
import ShedCore
import ShedDSP
import Synchronization

extension Project {
  func settings(tone: Bool = false, alternating: StemKind? = nil) -> ShedSettings {
    var s = ShedSettings()
    if loop, !originalMix, let alternating,
      stems.contains(where: { $0.kind == alternating }),
      stems.contains(where: { $0.kind != alternating })
    {
      s.alternatingStem = Int32(alternating.slot + 1)
    }
    let solo = stems.contains(where: \.isSoloed)
    let config = resolvedPractice
    s.holdBeats = config.holdBeats
    s.restartBeats = Int32(config.countIn)
    withUnsafeMutableBytes(of: &s.voices) { raw in
      let voices = raw.bindMemory(to: ShedVoice.self)
      for stem in stems {
        let i = stem.kind.slot
        if stem.kind == config.target { s.targetStem = Int32(i + 1) }
        if !originalMix { s.mask |= 1 << i }
        voices[i].pitch = (stem.followsGlobalPitch ? pitch : 0) + (stem.octaveUpMonitor ? 12 : 0)
        voices[i].offset = stem.alignmentOffsetFrames
        if let equalizer = stem.equalizer { EQ.write(equalizer.applied, to: &s.stemBands, row: i) }
        if s.alternatingStem != 0 || (!stem.isMuted && (!solo || stem.isSoloed)) {
          voices[i].gain = Float(pow(10, stem.gainDB / 20))
        }
      }
    }
    s.speed = speedRatio
    s.pitch = pitch
    s.bpm = bpm
    s.step = Double(step) / 100
    s.target = Double(target) / 100
    s.a = a
    s.b = b
    s.grid = grid
    s.loop = loop
    s.passes = trainer ? Int32(passes) : 0
    s.mode = Int32(mode.rawValue)
    s.countIn = Int32(countIn)
    EQ.write(EQ.applied(self), to: &s.bands)
    s.click = metronome
    s.tone = tone
    return s
  }
}

public struct Position: Sendable {
  public let armed, signalPresent: Bool
  public let frame: Int64, playing: Bool, speed: Double, count: Int
  public var backingPass = false
}

public typealias StemAudio = [UUID: PCM]

private func stage(
  _ graph: OpaquePointer, _ project: Project, _ audio: StemAudio,
  _ loaded: inout [StemKind: UUID]
) -> Bool {
  for kind in loaded.keys where !project.stems.contains(where: { $0.kind == kind }) {
    shedUnstage(graph, Int32(kind.slot))
    loaded[kind] = nil
  }
  for stem in project.stems where loaded[stem.kind] != stem.id {
    guard let pcm = audio[stem.id], pcm.rate == project.primarySource.sampleRate,
      shedStage(graph, Int32(stem.kind.slot), pcm.left, pcm.right, Int64(pcm.left.count))
    else { return false }
    loaded[stem.kind] = stem.id
  }
  return true
}

/// The audio device did not answer in time.
public struct AudioStartTimeout: LocalizedError {
  public var errorDescription: String? { "Shedcraft could not start audio output." }
  public var recoverySuggestion: String? {
    "If macOS is asking for microphone access, you can choose “Don’t Allow” for playback. Check the output in System Settings → Sound, then relaunch Shedcraft."
  }
}

/// Hands one result to whichever of the work or the timer finishes first.
private final class FirstResult<T>: @unchecked Sendable {
  private let lock = NSLock()
  private var done = false
  func claim() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    if done { return false }
    done = true
    return true
  }
}

/// Runs blocking work on a dispatch thread so the caller's actor stays responsive. If the work
/// has not finished after `timeout`, throws `AudioStartTimeout`; the work is left to finish alone
/// and its result is dropped.
func offMain<T>(
  timeout: TimeInterval, _ work: @escaping @Sendable () throws -> sending T
) async throws -> sending T {
  try await withCheckedThrowingContinuation { continuation in
    let first = FirstResult<T>()
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let value = try work()
        if first.claim() { continuation.resume(returning: value) }
      } catch {
        if first.claim() { continuation.resume(throwing: error) }
      }
    }
    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) {
      if first.claim() { continuation.resume(throwing: AudioStartTimeout()) }
    }
  }
}

/// Core Audio can block on a route change, even for a latency query or stop.
/// Keep device calls off the UI and serialize teardown behind pending queries.
private final class DeviceOutput: Sendable {
  private let queue = DispatchQueue(label: "org.shedcraft.output", qos: .userInitiated)
  // The source node holds the graph, so transfer their ownership together.
  // The render callback and UI polling never take the device lock.
  private struct Device {
    let engine = AVAudioEngine()
    let node: AVAudioSourceNode
    let graph: OpaquePointer
    var changes: NSObjectProtocol?
  }
  private let device: Mutex<Device>
  private let timing = Mutex((latency: 0.0, pending: false, closed: false))

  // Called once during initialization. Player is the sole producer until close.
  var graph: OpaquePointer { device.withLock { $0.graph } }
  var latency: Double { timing.withLock { $0.latency } }

  init(_ pcm: PCM) throws {
    guard let ptr = shedCreate(pcm.rate, pcm.left, pcm.right, Int64(pcm.left.count)) else {
      throw CocoaError(.featureUnsupported)
    }
    guard let format = AVAudioFormat(standardFormatWithSampleRate: pcm.rate, channels: 2),
      let source = shedSourceNode(ptr, format)
    else {
      shedDestroy(ptr)
      throw CocoaError(.featureUnsupported)
    }
    device = Mutex(Device(node: source, graph: ptr))
    do {
      let seconds = try device.withLock { output in
        let engine = output.engine, node = output.node
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: node.outputFormat(forBus: 0))
        engine.prepare()
        try engine.start()
        return engine.outputNode.presentationLatency
      }
      timing.withLock { $0.latency = seconds }
    } catch {
      tearDown()
      throw error
    }
  }

  func observeChanges() {
    device.withLock { output in
      output.changes = NotificationCenter.default.addObserver(
        forName: .AVAudioEngineConfigurationChange, object: output.engine, queue: nil
      ) { [weak self] _ in self?.refresh(reconfigure: true) }
    }
  }

  func refresh(reconfigure: Bool = false) {
    let schedule = timing.withLock { state in
      guard !state.closed, reconfigure || !state.pending else { return false }
      state.pending = true
      return true
    }
    guard schedule else { return }
    queue.async { [self] in
      guard !timing.withLock({ $0.closed }) else { return }
      let seconds = device.withLock { output in
        // The default mixer follows the new hardware format when restarted.
        if reconfigure && !output.engine.isRunning { try? output.engine.start() }
        return output.engine.outputNode.presentationLatency
      }
      timing.withLock {
        $0.latency = seconds
        $0.pending = false
      }
    }
  }

  func close() {
    timing.withLock { $0.closed = true }
    queue.async { [self] in tearDown() }
  }

  private func tearDown() {
    device.withLock { output in
      if let changes = output.changes {
        NotificationCenter.default.removeObserver(changes)
        output.changes = nil
      }
      output.engine.stop()
      output.engine.detach(output.node)
      shedDestroy(output.graph)
    }
  }
}

struct OutputHealth {
  private var lastBlock: Double?
  private(set) var stalled = false

  mutating func update(at time: Double, received: Bool) {
    if received || lastBlock == nil { lastBlock = time }
    stalled = time - (lastBlock ?? time) > 2
  }
}

public final class Player {
  /// Starting the engine waits on CoreAudio, which can stall behind a system prompt or a slow
  /// device, so the app never does it on the main thread.
  public static func open(_ track: Track) async throws -> sending Player {
    try await offMain(timeout: 30) { try Player(track) }
  }
  private var microphone: Microphone?
  public var inputRunning: Bool { microphone?.running == true }
  private var echo = SpeakerEcho()
  public func startInput() throws -> Bool {
    stopInput()
    _ = inputLevels()
    echo = SpeakerEcho()
    let input = try Microphone(graph: graph)
    microphone = input
    shedTap(graph, true)
    return input.bluetooth
  }
  public func stopInput() {
    microphone = nil
    shedListen(graph, false)
    shedTap(graph, false)
  }
  /// Restarts the loop when the playing stops.
  public func restartOnDropout(_ enabled: Bool) { shedListen(graph, enabled) }
  /// The input's level for each 20 ms since the last call, and how loud the song
  /// is in it when it comes from speakers. Never the sound itself.
  public func inputLevels() -> [InputLevel] {
    var slice = ShedSlice()
    while shedOutputSlice(graph, &slice) { echo.play(slice) }
    while shedInputSlice(graph, &slice) { echo.hear(slice) }
    var levels = [ShedLevel](repeating: ShedLevel(), count: 1024)
    let count = Int(shedInputLevels(graph, &levels, Int32(levels.count)))
    return echo.levels(Array(levels.prefix(count)))
  }
  private var stagedGrid: BeatGrid?
  private var loaded = [StemKind: UUID]()
  public var renderFailed: Bool { shedFailed(graph) }
  private var clock = PlaybackClock()
  private let output: DeviceOutput
  private let graph: OpaquePointer
  private var health = OutputHealth()
  public var outputStalled: Bool { health.stalled }
  public init(_ track: Track) throws {
    output = try DeviceOutput(track.pcm)
    graph = output.graph
    output.observeChanges()
  }
  deinit {
    stopInput()
    output.close()
  }
  public func send(
    _ p: Project, audio: StemAudio = [:], tone: Bool, frame: Int64 = -1, playing: Int32 = -1
  ) -> Bool {
    send(p, audio: audio, tone: tone, frame: frame, playing: playing, alternating: nil)
  }
  public func send(
    _ p: Project, audio: StemAudio, tone: Bool, frame: Int64, playing: Int32, alternating: StemKind?
  ) -> Bool {
    let timing = p.resolvedGrid
    if timing != stagedGrid {
      let frames = timing.beats.map(\.sourceFrame)
      let sounds = timing.beats.map(\.isSteady)
      guard shedStageBeats(graph, frames, sounds, Int64(frames.count)) else { return false }
      stagedGrid = timing
    }
    // The device can change between plays.
    if frame >= 0 || playing >= 0 { output.refresh() }
    return stage(graph, p, audio, &loaded)
      && shedSend(graph, p.settings(tone: tone, alternating: alternating), frame, playing)
  }
  /// Take the peaks without copying the equalizer's scope samples.
  public func meterPeaks() -> Levels {
    var stems = [Float](repeating: 0, count: Int(ShedStemCount))
    var output = [Float](repeating: 0, count: 2)
    shedMeters(graph, &stems, &output)
    return Levels(stems: stems, output: output, scope: [])
  }
  public func meterLevels() -> Levels {
    let peaks = meterPeaks()
    var scope = [Float](repeating: 0, count: Int(ShedScopeSize))
    let source = Int(shedScope(graph, &scope, Int32(scope.count)))
    let scoped = StemKind.allCases.indices.contains(source - 1) ? StemKind.allCases[source - 1] : nil
    return Levels(stems: peaks.stems, output: peaks.output, scope: scope, scoped: scoped)
  }
  /// Points the spectrum at one stem after its own equalizer, or at the output for nil.
  public func scope(_ stem: StemKind?) {
    shedScopeSource(graph, stem.map { Int32($0.slot + 1) } ?? 0)
  }
  /// The transport as heard at `time`, in seconds on the host clock that
  /// `CACurrentMediaTime` reads. Nil until the audio thread answers the last command.
  public func poll(at time: Double) -> Position? {
    clock.expect(shedSerial(graph))
    var s = ShedStatus()
    var received = false
    while shedPoll(graph, &s) {
      received = true
      clock.add(s)
    }
    health.update(at: time, received: received)
    return health.stalled ? nil : clock.position(at: time - output.latency)
  }
}

public enum Bounce {
  public static func render(_ pcm: PCM, _ project: Project, loop: Bool, audio: StemAudio = [:])
    throws -> PCM
  {
    try project.validate()
    let a = loop ? Int(project.a) : 0
    let b = loop ? Int(project.b) : pcm.left.count
    guard b <= pcm.left.count, pcm.rate == project.primarySource.sampleRate,
      pcm.left.count == project.primarySource.frameCount,
      let graph = shedCreate(
        pcm.rate, pcm.left, pcm.right, Int64(pcm.left.count))
    else { throw CocoaError(.fileReadCorruptFile) }
    defer { shedDestroy(graph) }
    var settings = project.settings()
    var loaded = [StemKind: UUID]()
    guard project.originalMix || stage(graph, project, audio, &loaded)
    else { throw CocoaError(.fileReadCorruptFile) }
    settings.loop = loop
    settings.click = false
    settings.countIn = 0
    guard shedSend(graph, settings, Int64(a), 1) else { throw CocoaError(.featureUnsupported) }
    let count = Int((Double(b - a) / settings.speed).rounded())
    var left = Array(repeating: Float(0), count: count)
    var right = left
    left.withUnsafeMutableBufferPointer { l in
      right.withUnsafeMutableBufferPointer { r in
        for i in stride(from: 0, to: count, by: 4096) {
          shedRender(graph, l.baseAddress! + i, r.baseAddress! + i, Int32(min(count - i, 4096)))
        }
      }
    }
    guard !shedFailed(graph) else { throw CocoaError(.featureUnsupported) }
    return PCM(rate: pcm.rate, left: left, right: right)
  }
}
