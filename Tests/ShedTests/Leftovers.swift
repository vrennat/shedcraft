import Accelerate
import Foundation
import ShedAudio
import Testing

@testable import ShedAnalysis

@Suite struct LeftoversTests {
  /// A held note that fades in and out, panned from left (0) to right (1).
  private func note(
    _ hz: Double, level: Double, pan: Double = 0.5, rate: Double = 44100, from: Double = 0,
    to: Double = 8, seconds: Double = 8
  ) -> PCM {
    let fade = min(0.05, (to - from) / 4)
    let wave = (0..<Int(rate * seconds)).map { i -> Double in
      let t = Double(i) / rate
      let gain = min(1, max(0, min(t - from, to - t) / fade))
      return level * gain * sin(2 * .pi * hz * t)
    }
    return PCM(rate: rate, left: wave.map { Float($0 * (1 - pan)) }, right: wave.map { Float($0 * pan) })
  }

  private func sum(_ parts: [PCM]) -> PCM {
    parts.dropFirst().reduce(parts[0]) {
      PCM(rate: $0.rate, left: vDSP.add($0.left, $1.left), right: vDSP.add($0.right, $1.right))
    }
  }

  /// The largest difference between two signals, on either channel.
  private func gap(_ x: PCM, _ y: PCM) -> Float {
    max(vDSP.maximumMagnitude(vDSP.subtract(x.left, y.left)),
        vDSP.maximumMagnitude(vDSP.subtract(x.right, y.right)))
  }

  private func returned(_ rest: PCM, to parts: [PCM]) throws -> [PCM]? {
    try Leftovers.returned(rest, to: parts, mix: sum(parts + [rest]))
  }

  @Test(arguments: [8000.0, 44100, 48000, 96000])
  func crumbsGoBackToTheirPart(rate: Double) throws {
    let piano = note(440, level: 0.3, pan: 0.2, rate: rate)
    let horns = note(1500, level: 0.3, pan: 0.8, rate: rate)
    let fromPiano = note(440, level: 0.03, pan: 0.2, rate: rate)
    let fromHorns = note(1500, level: 0.02, pan: 0.8, rate: rate)
    let rest = sum([fromPiano, fromHorns])
    let result = try #require(try returned(rest, to: [piano, horns]))
    #expect(gap(sum(result), sum([piano, horns, rest])) < 1e-6)
    #expect(gap(result[0], sum([piano, fromPiano])) < 0.002)
    #expect(gap(result[1], sum([horns, fromHorns])) < 0.002)
  }

  @Test(arguments: [8000.0, 44100, 96000])
  func anotherInstrumentStays(rate: Double) throws {
    let piano = note(440, level: 0.3, rate: rate), horns = note(1500, level: 0.3, rate: rate)
    #expect(try returned(note(800, level: 0.15, rate: rate), to: [piano, horns]) == nil)
    // It may play only once in a long song.
    let solo = note(800, level: 0.2, rate: rate, from: 20, to: 25, seconds: 30)
    let long = note(440, level: 0.3, rate: rate, to: 30, seconds: 30)
    #expect(try returned(solo, to: [long, long]) == nil)
  }

  @Test func roomSoundFollowsThePart() throws {
    let piano = note(440, level: 0.3, to: 2), horns = note(1500, level: 0.3)
    // The piano has stopped, but the room hasn't.
    let room = note(440, level: 0.03, from: 2, to: 2.3)
    let result = try #require(try returned(room, to: [horns, piano]))
    let left = sum([result[0], PCM(rate: 44100, left: vDSP.multiply(-1, horns.left),
                                   right: vDSP.multiply(-1, horns.right))])
    #expect(vDSP.rootMeanSquare(left.left[88200..<101430]) < 0.1 * vDSP.rootMeanSquare(room.left[88200..<101430]))
  }

  @Test func missedBassNoteIsNotAnInstrument() throws {
    let bass = note(65, level: 0.3, to: 4), horns = note(500, level: 0.3)
    let missed = note(65, level: 0.3, from: 4, to: 8)
    let result = try #require(try returned(missed, to: [bass, horns]))
    #expect(gap(sum(result), sum([bass, horns, missed])) < 1e-6)
  }

  @Test func silenceAndShortClips() throws {
    let silence = note(440, level: 0), tone = note(440, level: 0.2)
    let same = try #require(try returned(silence, to: [tone, silence]))
    #expect(gap(same[0], tone) < 1e-6 && gap(same[1], silence) < 1e-6)
    #expect(try returned(silence, to: [silence]) != nil)
    let blip = note(440, level: 0.2, to: 0.01, seconds: 0.01)
    let faint = note(440, level: 0.002, to: 0.01, seconds: 0.01)
    let short = try #require(try returned(faint, to: [blip, blip]))
    #expect(gap(sum(short), sum([blip, blip, faint])) < 1e-6)
    #expect(throws: Error.self) { try Leftovers.returned(blip, to: [tone], mix: tone) }
    #expect(throws: Error.self) { try Leftovers.returned(tone, to: [], mix: tone) }
  }
}
