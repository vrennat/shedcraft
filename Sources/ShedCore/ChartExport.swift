import Foundation

func escaped(_ text: String) -> String {
  let valid = text.unicodeScalars.filter {
    [9, 10, 13].contains($0.value) || ($0.value >= 32 && $0.value != 0xfffe && $0.value != 0xffff)
  }
  return String(valid).replacingOccurrences(of: "&", with: "&amp;")
    .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
}

extension ChartScore {
  func harmony(_ chord: ChordEvent, transpose: Int? = nil) throws -> String {
    func pitch(_ tag: String, _ pc: Int) -> String {
      let name = ChordSymbol.name(pc + (transpose ?? project.semitones))
      let alter = name.hasSuffix("b") ? "<\(tag)-alter>-1</\(tag)-alter>" : ""
      return "<\(tag)><\(tag)-step>\(name.prefix(1))</\(tag)-step>\(alter)</\(tag)>"
    }
    guard let root = chord.rootPitchClass else {
      return
        #"<harmony><root><root-step text="">C</root-step></root><kind text="N.C.">none</kind></harmony>"#
    }
    guard let quality = ChordQuality.named[chord.quality] else { throw CocoaError(.featureUnsupported) }
    let bass = chord.bassPitchClass.map { pitch("bass", $0) } ?? ""
    // MusicXML adds a seventh relative to a minor seventh (alter 0).
    let degree = quality.addedDegree.map {
      "<degree><degree-value>\($0)</degree-value><degree-alter>0</degree-alter>"
        + "<degree-type>add</degree-type></degree>"
    } ?? ""
    return "<harmony>\(pitch("root", root))<kind>\(quality.kind)</kind>\(bass)\(degree)</harmony>"
  }

  public func musicXML() throws -> Data {
    var xml = """
      <?xml version="1.0" encoding="UTF-8"?>
      <score-partwise version="4.0">
      <work><work-title>\(escaped(project.primarySource.name))</work-title></work>
      <part-list><score-part id="P1"><part-name>Chords</part-name></score-part></part-list>
      <part id="P1">
      """
    for (i, bar) in bars.enumerated() {
      let regular =
        bar.cells.reduce(0) { $0 + $1.duration }
        == Self.ppq * 4 * meter.numerator / meter.denominator
      let implicit = regular && bar.number > 0 ? "" : " implicit=\"yes\""
      xml += "\n<measure number=\"\(bar.number)\"\(implicit)>\n"
      if i == 0 {
        xml +=
          "<attributes><divisions>\(Self.ppq)</divisions><time><beats>\(meter.numerator)</beats>"
          + "<beat-type>\(meter.denominator)</beat-type></time></attributes>\n"
      }
      for cell in bar.cells {
        if let mark = cell.section {
          xml +=
            "<direction><direction-type><rehearsal>\(escaped(mark.label))</rehearsal>"
            + "</direction-type></direction>\n"
        }
        if let chord = cell.chord,
          chord.startFrame == cell.start || cell.start == bar.cells.first?.start
        {
          xml += try harmony(chord) + "\n"
        }
        xml += "<note><rest/><duration>\(cell.duration)</duration></note>\n"
      }
      xml += "</measure>"
    }
    return Data((xml + "\n</part></score-partwise>\n").utf8)
  }

  // Prefer the grid's beat unit, subdividing for fractional pickups. MIDI
  // requires a power-of-two denominator and a one-byte numerator. If the
  // duration is inexact, round up and compensate with tempo in this bar.
  private func midiMeter(for ticks: Int) -> (signature: Meter, length: Int) {
    var result = (signature: meter, length: Int.max)
    for denominator in [1, 2, 4, 8, 16, 32, 64, 128, 256] {
      let unit = Self.ppq * 4 / denominator
      let count = (ticks + unit - 1) / unit
      if count > 255 { break }
      if denominator <= meter.denominator || count * unit < result.length {
        result = (Meter(count, denominator), count * unit)
      }
      if denominator >= meter.denominator && result.length == ticks { break }
    }
    // A gap longer than 255 whole notes needs multiple measures.
    if result.length == Int.max {
      let unit = Self.ppq * 4
      return (Meter(1, 1), (ticks + unit - 1) / unit * unit)
    }
    return result
  }

  /// Single-track Standard MIDI File. Note offs precede the next attack at
  /// a shared tick. Practice speed and fine tuning never retime the score.
  public func midi() throws -> Data {
    var track = Data()
    var previous = 0
    func variable(_ n: Int) throws {
      guard (0...0x0fff_ffff).contains(n) else { throw CocoaError(.fileWriteOutOfSpace) }
      var value = n
      var bytes = [UInt8(value & 127)]
      while value >= 128 {
        value >>= 7
        bytes.append(UInt8(value & 127) | 128)
      }
      track.append(contentsOf: bytes.reversed())
    }
    func event(_ tick: Int, _ bytes: [UInt8]) throws {
      try variable(tick - previous)
      previous = tick
      track.append(contentsOf: bytes)
    }
    var activeMeter: Meter?
    var sounding = [UInt8]()
    var end = 0
    for (i, bar) in bars.enumerated() {
      let ticks = bar.cells.reduce(0) { $0 + $1.duration }
      // A clipped ending has no following downbeat to align.
      let (signature, length) = i == bars.count - 1 ? (meter, ticks) : midiMeter(for: ticks)
      if activeMeter != signature {
        try event(
          end,
          [
            0xff, 0x58, 4, UInt8(signature.numerator),
            UInt8(signature.denominator.trailingZeroBitCount), 24, 8,
          ])
        activeMeter = signature
      }
      let start = end
      for cell in bar.cells {
        let tick = end
        end += cell.duration
        var tempo = cell.tempo
        if length > ticks {
          let offset = cell.tick + cell.duration - bar.cells[0].tick
          end = start + offset + offset * (length - ticks) / ticks
          let micros = Double(cell.end - cell.start) * 1e6 / project.primarySource.sampleRate
          let perQuarter = micros * Double(Self.ppq) / Double(end - tick)
          tempo = min(0xffffff, max(1, Int(perQuarter.rounded())))
        }
        if let tempo {
          try event(
            tick,
            [
              0xff, 0x51, 3, UInt8(tempo >> 16), UInt8((tempo >> 8) & 255),
              UInt8(tempo & 255),
            ])
        }
        if let section = cell.section {
          try event(tick, [0xff, 0x06])
          try variable(section.label.utf8.count)
          track.append(contentsOf: section.label.utf8)
        }
        guard let chord = cell.chord else { continue }
        if chord.startFrame == cell.start {
          // A text event preserves the spelling even for enharmonic voicings like C6 and Am7/C.
          let symbol = project.chordLabel(chord, mode: .concert)
          try event(tick, [0xff, 0x01])
          try variable(symbol.utf8.count)
          track.append(contentsOf: symbol.utf8)
        }
        if let root = chord.rootPitchClass, chord.startFrame == cell.start {
          guard let quality = ChordQuality.named[chord.quality] else {
            throw CocoaError(.featureUnsupported)
          }
          let pitch = (root + project.semitones + 12) % 12
          sounding = quality.notes.map { UInt8(60 + pitch + $0) }
          if let bass = chord.bassPitchClass {
            sounding.append(UInt8(48 + (bass + project.semitones + 12) % 12))
          }
          for note in sounding { try event(tick, [0x90, note, 80]) }
        }
        if cell.end == chord.endFrame {
          for note in sounding { try event(end, [0x80, note, 0]) }
          sounding.removeAll()
        }
      }
    }
    try event(end, [0xff, 0x2f, 0])
    var file = Data("MThd".utf8)
    file.append(contentsOf: [0, 0, 0, 6, 0, 0, 0, 1, UInt8(Self.ppq >> 8), UInt8(Self.ppq & 255)])
    file.append(contentsOf: "MTrk".utf8)
    guard var size = UInt32(exactly: track.count)?.bigEndian else {
      throw CocoaError(.fileWriteOutOfSpace)
    }
    withUnsafeBytes(of: &size) { file.append(contentsOf: $0) }
    file.append(track)
    return file
  }
}
