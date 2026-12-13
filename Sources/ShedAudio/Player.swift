import AVFoundation
import ShedCore
import ShedDSP

extension Project {
  func settings(tone: Bool = false) -> ShedSettings {
    var s = ShedSettings()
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
    s.eq = (eq[0], eq[1], eq[2], eq[3], eq[4])
    s.click = metronome
    s.tone = tone
    return s
  }
}

private func sourceNode(rate: Double, address: UInt) -> AVAudioSourceNode {
  let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
  return AVAudioSourceNode(format: format) { _, _, frames, list in
    let buffers = UnsafeMutableAudioBufferListPointer(list)
    guard buffers.count == 2, let left = buffers[0].mData, let right = buffers[1].mData else {
      return kAudio_ParamError
    }
    shedRender(
      OpaquePointer(bitPattern: address), left.assumingMemoryBound(to: Float.self),
      right.assumingMemoryBound(to: Float.self), Int32(frames))
    return noErr
  }
}

public struct Position: Sendable {
  public let frame: Int64, playing: Bool, speed: Double, count: Int
}

public final class Player {
  private let graph: OpaquePointer
  private let engine = AVAudioEngine()
  private let node: AVAudioSourceNode
  public init(_ track: Track) throws {
    let pcm = track.pcm
    guard let ptr = shedCreate(pcm.rate, pcm.left, pcm.right, Int64(pcm.left.count)) else {
      throw CocoaError(.featureUnsupported)
    }
    graph = ptr
    node = sourceNode(rate: pcm.rate, address: UInt(bitPattern: ptr))
    engine.attach(node)
    engine.connect(node, to: engine.mainMixerNode, format: node.outputFormat(forBus: 0))
    engine.prepare()
    try engine.start()
  }
  deinit {
    engine.stop()
    engine.detach(node)
    shedDestroy(graph)
  }
  public func send(_ p: Project, tone: Bool, frame: Int64 = -1, playing: Int32 = -1) -> Bool {
    shedSend(graph, p.settings(tone: tone), frame, playing)
  }
  public func poll() -> Position? {
    var s = ShedStatus()
    guard shedPoll(graph, &s) else { return nil }
    while shedPoll(graph, &s) {}
    return Position(frame: s.frame, playing: s.playing, speed: s.speed, count: Int(s.count))
  }
}

public enum Bounce {
  public static func render(_ pcm: PCM, _ project: Project, loop: Bool) throws -> PCM {
    try project.validate()
    let a = loop ? Int(project.a) : 0
    let b = loop ? Int(project.b) : pcm.left.count
    guard b <= pcm.left.count,
      let graph = shedCreate(
        pcm.rate, Array(pcm.left[a..<b]), Array(pcm.right[a..<b]), Int64(b - a))
    else { throw CocoaError(.fileReadCorruptFile) }
    defer { shedDestroy(graph) }
    var settings = project.settings()
    settings.loop = false
    settings.click = false
    settings.countIn = 0
    guard shedSend(graph, settings, 0, 1) else { throw CocoaError(.featureUnsupported) }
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
    return PCM(rate: pcm.rate, left: left, right: right)
  }
}
