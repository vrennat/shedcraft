import Foundation

extension ChartScore {
  /// Same chord vocabulary as the full chart, with the visible parts on a
  /// single staff. Like note MIDI, pitch and time refer to the recording.
  public func musicXML(notes: [PitchNote], range: Range<Int64>) throws -> Data {
    guard !range.isEmpty, range.lowerBound >= 0,
      range.upperBound <= project.primarySource.frameCount
    else { throw CocoaError(.fileWriteUnknown) }
    var source = project
    source.semitones = 0
    let score = NoteScore(source, notes: notes, range: range)
    var xml = """
      <?xml version="1.0" encoding="UTF-8"?>
      <score-partwise version="4.0">
      <work><work-title>\(escaped(source.primarySource.name))</work-title></work>
      <part-list><score-part id="P1"><part-name>Notes</part-name></score-part></part-list>
      <part id="P1">
      """
    var previous: KeySegment?
    var first = true
    for bar in score.bars {
      let regular = bar.slots.count * meter.denominator == meter.numerator * 16
      let implicit = regular && bar.number > 0 ? "" : " implicit=\"yes\""
      xml += "\n<measure number=\"\(bar.number)\"\(implicit)>\n"
      for (index, group) in bar.groups.enumerated() {
        if first || previous != group.key {
          xml += "<attributes>"
          if first { xml += "<divisions>4</divisions>" }
          let mode = group.key?.isMinor == true ? "minor" : "major"
          xml += "<key><fifths>\(StaffPitch.fifths(group.key))</fifths><mode>\(mode)</mode></key>"
          if first {
            xml +=
              "<time><beats>\(meter.numerator)</beats><beat-type>\(meter.denominator)</beat-type></time>"
            xml += "<clef><sign>G</sign><line>2</line></clef>"
          }
          xml += "</attributes>\n"
          first = false
          previous = group.key
        }
        if let chord = group.chord { xml += try harmony(chord, transpose: 0) }
        xml += group.musicXML(index: index, bar: bar)
      }
      xml += "</measure>"
    }
    return Data((xml + "\n</part></score-partwise>\n").utf8)
  }
}

extension NoteScore.Group {
  fileprivate func musicXML(index: Int, bar: NoteScore.Bar) -> String {
    let type: String
    switch slots.count {
    case 16: type = "whole"
    case 8, 12: type = "half"
    case 4, 6: type = "quarter"
    case 2, 3: type = "eighth"
    default: type = "16th"
    }
    let duration = "<duration>\(slots.count)</duration>"
    let value = "<type>\(type)</type>" + (dotted ? "<dot/>" : "")
    if pitches.isEmpty { return "<note><rest/>\(duration)\(value)</note>\n" }
    var result = ""
    for (i, pitch) in pitches.enumerated() {
      result += i == 0 ? "<note>" : "<note><chord/>"
      let degree = (pitch.step % 7 + 7) % 7
      let letter = ["C", "D", "E", "F", "G", "A", "B"][degree]
      let octave = 4 + (pitch.step - degree) / 7
      result +=
        "<pitch><step>\(letter)</step><alter>\(pitch.alter)</alter><octave>\(octave)</octave></pitch>"
      result += duration
      var ties = [String]()
      if pitch.tieIn { ties.append("stop") }
      if pitch.tieOut { ties.append("start") }
      for tie in ties { result += "<tie type=\"\(tie)\"/>" }
      result += value
      if let sign = pitch.accidental {
        result += "<accidental>\(["flat","natural","sharp"][sign+1])</accidental>"
      }
      if slots.count < 16 { result += "<stem>\(stemUp ? "up" : "down")</stem>" }
      if i == 0, let beam {
        let state =
          index == beam.lowerBound ? "begin" : index == beam.upperBound - 1 ? "end" : "continue"
        result += "<beam number=\"1\">\(state)</beam>"
        if flags == 2 {
          let left = index > beam.lowerBound && bar.groups[index - 1].flags == 2
          let right = index + 1 < beam.upperBound && bar.groups[index + 1].flags == 2
          let secondary: String
          if left {
            secondary = right ? "continue" : "end"
          } else if right {
            secondary = "begin"
          } else {
            secondary = index == beam.lowerBound ? "forward hook" : "backward hook"
          }
          result += "<beam number=\"2\">\(secondary)</beam>"
        }
      }
      if !ties.isEmpty {
        result += "<notations>"
        for tie in ties { result += "<tied type=\"\(tie)\"/>" }
        result += "</notations>"
      }
      result += "</note>\n"
    }
    return result
  }
}
