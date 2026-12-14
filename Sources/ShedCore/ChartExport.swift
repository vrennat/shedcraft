import Foundation

private let qualities: [String: (kind: String, notes: [Int])] = [
  "maj": ("major", [0, 4, 7]), "m": ("minor", [0, 3, 7]),
  "7": ("dominant", [0, 4, 7, 10]), "maj7": ("major-seventh", [0, 4, 7, 11]),
  "m7": ("minor-seventh", [0, 3, 7, 10]), "m7b5": ("half-diminished", [0, 3, 6, 10]),
  "dim": ("diminished", [0, 3, 6]), "dim7": ("diminished-seventh", [0, 3, 6, 9]),
  "sus2": ("suspended-second", [0, 2, 7]), "sus4": ("suspended-fourth", [0, 5, 7]),
  "aug": ("augmented", [0, 4, 8]),
]

private func escaped(_ text: String) -> String {
  let valid = text.unicodeScalars.filter {
    [9, 10, 13].contains($0.value) || ($0.value >= 32 && $0.value != 0xfffe && $0.value != 0xffff)
  }
  return String(valid).replacingOccurrences(of: "&", with: "&amp;")
    .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
}

extension ChartScore {
  private func harmony(_ chord: ChordEvent) throws -> String {
    func pitch(_ tag: String, _ pc: Int) -> String {
      let name = ChordSymbol.name(pc + project.semitones)
      let alter = name.hasSuffix("b") ? "<\(tag)-alter>-1</\(tag)-alter>" : ""
      return "<\(tag)><\(tag)-step>\(name.prefix(1))</\(tag)-step>\(alter)</\(tag)>"
    }
    guard let root = chord.rootPitchClass else {
      return
        #"<harmony><root><root-step text="">C</root-step></root><kind text="N.C.">none</kind></harmony>"#
    }
    guard let quality = qualities[chord.quality] else { throw CocoaError(.featureUnsupported) }
    let bass = chord.bassPitchClass.map { pitch("bass", $0) } ?? ""
    return "<harmony>\(pitch("root", root))<kind>\(quality.kind)</kind>\(bass)</harmony>"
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
    try event(0, [0xff, 0x58, 4, UInt8(meter.numerator), meter.denominator == 8 ? 3 : 2, 24, 8])
    var sounding = [UInt8]()
    var end = 0
    for bar in bars {
      for cell in bar.cells {
        end = cell.tick + cell.duration
        if let tempo = cell.tempo {
          try event(
            cell.tick,
            [
              0xff, 0x51, 3, UInt8(tempo >> 16), UInt8((tempo >> 8) & 255),
              UInt8(tempo & 255),
            ])
        }
        if let section = cell.section {
          try event(cell.tick, [0xff, 0x06])
          try variable(section.label.utf8.count)
          track.append(contentsOf: section.label.utf8)
        }
        guard let chord = cell.chord else { continue }
        if let root = chord.rootPitchClass, chord.startFrame == cell.start {
          guard let quality = qualities[chord.quality] else {
            throw CocoaError(.featureUnsupported)
          }
          let pitch = (root + project.semitones + 12) % 12
          sounding = quality.notes.map { UInt8(60 + pitch + $0) }
          if let bass = chord.bassPitchClass {
            sounding.append(UInt8(48 + (bass + project.semitones + 12) % 12))
          }
          for note in sounding { try event(cell.tick, [0x90, note, 80]) }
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
