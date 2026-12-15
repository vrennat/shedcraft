import Testing

@testable import ShedApp

@Test func gainTaper() {
  for decibels in [-96.0, -24, -9, 0, 4, 12] {
    #expect(GainTaper.decibels(at: GainTaper.position(of: decibels)) == decibels)
  }
  #expect(GainTaper.decibels(at: -1) == -96 && GainTaper.decibels(at: 2) == 12)
  #expect(GainTaper.position(of: 0) == 0.75)
}
