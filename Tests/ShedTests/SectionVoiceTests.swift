import Testing

@testable import ShedAnalysis

@Suite struct SectionVoiceTests {
  private func tune(_ notes: [Int]) -> SectionVoice.Melody {
    SectionVoice.Melody(
      chroma: notes.map { note in (0..<12).map { $0 == note ? 1 : 0 } })
  }

  private let verse = [0, 0, 2, 4, 4, 2, 0, 7]
  private let chorus = [9, 11, 1, 4, 11, 9, 6, 2]

  @Test func lettersWithTheSameTuneStayTogether() {
    let melodies = [tune(verse), tune(verse), tune(verse)]
    #expect(SectionVoice.split(["A", "A", "A"], melodies: melodies) == ["A", "A", "A"])
  }

  @Test func oneLoopSungTwoWaysSplits() {
    let melodies = [tune(verse), tune(chorus), tune(verse), tune(chorus)]
    #expect(
      SectionVoice.split(["A", "A", "A", "A"], melodies: melodies) == ["A", "B", "A", "B"])
  }

  @Test func differentLettersSungAlikeJoin() {
    let melodies = [tune(verse), tune(chorus), tune(verse)]
    #expect(SectionVoice.split(["A", "B", "C"], melodies: melodies) == ["A", "B", "A"])
  }

  @Test func sectionsWithoutAVoiceAreNotJoined() {
    let silent = SectionVoice.Melody(chroma: [nil, nil, nil, nil])
    #expect(SectionVoice.split(["A", "B"], melodies: [silent, silent]) == ["A", "B"])
  }
}
