import Foundation
import ShedAudio
import ShedDSP

func render(_ source: PCM, speed: Double, engine: Int32) throws -> (PCM, Double) {
  let count = Int((Double(source.left.count) / speed).rounded())
  var l = [Float](repeating: 0, count: count)
  var r = l
  let start = clock()
  guard
    shedStretch(
      engine, source.rate, speed, 0, source.left, source.right, Int64(source.left.count), &l, &r,
      Int64(count))
  else {
    throw CocoaError(.featureUnsupported)
  }
  let cpu = 100 * Double(clock() - start) / Double(CLOCKS_PER_SEC) * source.rate / Double(count)
  return (PCM(rate: source.rate, left: l, right: r), cpu)
}

func run() async throws {
  let single = CommandLine.arguments.contains("--signalsmith-only")
  let pair = CommandLine.arguments.contains("--without-au")
  let engines: [Int32: String] = [0: "Signalsmith", 1: "AUTimePitch", 2: "Bungee"]
  let selected: [Int32] = single ? [0] : pair ? [0, 2] : [0, 1, 2]
  let args = CommandLine.arguments.filter { !["--signalsmith-only", "--without-au"].contains($0) }
  guard args.count >= 3 else {
    print("Bakeoff NEW-DIRECTORY FILE... (or --synthetic)")
    return
  }
  let dir = URL(fileURLWithPath: args[1], isDirectory: true)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
  var key = ""
  var stats = ""
  for (index, path) in args.dropFirst(2).enumerated() {
    let source: PCM
    if path == "--synthetic" {
      let samples = (0..<144000).map { i -> Float in
        let t = Double(i) / 48000
        return Float(
          0.4 * sin(t * 880 * .pi) + 0.3 * exp(-30 * t.truncatingRemainder(dividingBy: 0.5))
            * sin(t * 180 * .pi))
      }
      source = PCM(rate: 48000, left: samples, right: samples)
    } else {
      source = try await PCM.decode(URL(fileURLWithPath: path))
    }
    for percent in [25, 50, 70] {
      let id = "\(index+1)-\(percent)"
      var clips = [Int32: PCM]()
      for engine in selected.shuffled() {
        var times = [Double]()
        for _ in 0..<5 {
          let (clip, cpu) = try render(source, speed: Double(percent) / 100, engine: engine)
          times.append(cpu)
          clips[engine] = clip
        }
        let mean = times.reduce(0, +) / 5
        let sd = sqrt(times.map { pow($0 - mean, 2) }.reduce(0, +) / 4)
        stats +=
          "\(id) \(engines[engine]!) "
          + String(format: "%.3f ± %.3f %%\n", mean, sd)
      }
      if selected.count < 3 {
        for engine in selected {
          try clips[engine]!.write(dir.appendingPathComponent("\(id)-\(engines[engine]!).wav"))
        }
        continue
      }
      for (label, engine) in zip("ABC", selected.shuffled()) {
        let name = "\(id)-\(label).wav"
        try clips[engine]!.write(dir.appendingPathComponent(name))
        key += "\(name) \(engines[engine]!)\n"
      }
    }
  }
  try (key + stats).write(
    to: dir.appendingPathComponent("reveal.txt"), atomically: true, encoding: .utf8)
  print(stats)
}
do { try await run() } catch {
  print(error)
  exit(1)
}
