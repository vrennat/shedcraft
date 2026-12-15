import Testing

@testable import ShedAnalysis

@Test func repeatsBecomeVersesAndChoruses() {
  let names = SectionNames.name(
    ["A", "B", "C", "B", "C", "D", "C", "E"],
    loudness: [0.1, 0.2, 0.4, 0.2, 0.4, 0.3, 0.45, 0.1], voice: nil)
  #expect(
    names == ["Intro", "Verse", "Chorus", "Verse", "Chorus", "Bridge", "Chorus", "Outro"])
}

@Test func theVoiceMarksInstrumentalsAndLeadIns() {
  let names = SectionNames.name(
    ["A", "A", "B", "C", "D", "A", "B", "C"],
    loudness: [0.2, 0.2, 0.25, 0.4, 0.3, 0.2, 0.25, 0.4],
    voice: [0, 0.2, 0.2, 0.3, 0.001, 0.2, 0.2, 0.3])
  #expect(
    names == [
      "Intro", "Verse", "Pre-chorus", "Chorus", "Instrumental", "Verse", "Pre-chorus", "Chorus",
    ])
}

@Test func songsWithoutRepeatsKeepLetters() {
  #expect(SectionNames.name(["A", "B"], loudness: [1, 1], voice: nil) == ["A", "B"])
  #expect(SectionNames.name(["A", "B", "C"], loudness: [1, 1, 1], voice: nil) == ["A", "B", "C"])
}
