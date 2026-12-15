import ShedCore

/// Turns the segmenter's form letters into the names a player would say.
/// These are guesses from repetition, loudness and where the voice is.
enum SectionNames {
  /// - Parameters:
  ///   - forms: one letter per section; repeats of the same music share it.
  ///   - loudness: the mix level of each section.
  ///   - voice: the vocal level of each section, when the voice is separated.
  static func name(_ forms: [String], loudness: [Double], voice: [Double]?) -> [String] {
    let count = forms.count
    let repeated = Dictionary(grouping: forms.indices, by: { forms[$0] })
      .filter { $0.value.count > 1 }
    // Without a repeat there is no structure to name.
    guard count > 2, loudness.count == count, !repeated.isEmpty else { return forms }

    var quiet = [Bool](repeating: false, count: count)
    if let voice, voice.count == count {
      let typical = voice.sorted()[count * 3 / 4]
      // An instrumental song has no voice anywhere, which says nothing.
      if typical > 0.01 { quiet = voice.map { $0 < 0.2 * typical } }
    }
    func level(_ indices: [Int]) -> Double {
      indices.reduce(0) { $0 + loudness[$1] } / Double(indices.count)
    }
    // Choruses are sung and are usually the loudest thing that comes back.
    let sung = repeated.filter { _, at in at.contains { !quiet[$0] } }
    let chorus = sung.max {
      let a = level($0.value)
      let b = level($1.value)
      return a == b ? $0.value.count < $1.value.count : a < b
    }?.key
    let others = sung.filter { $0.key != chorus }
    var verse = others.max {
      $0.value.count == $1.value.count
        ? $0.value[0] > $1.value[0] : $0.value.count < $1.value.count
    }?.key
    var names = [String: String]()
    if let chorus {
      // A lone repeating part that is no louder than the rest is the verse.
      let rest = forms.indices.filter { forms[$0] != chorus }
      if others.isEmpty && !rest.isEmpty && level(repeated[chorus]!) <= level(rest) {
        verse = chorus
      } else {
        names[chorus] = "Chorus"
      }
    }
    if let verse { names[verse] = "Verse" }
    let leadIn = chorus.flatMap { names[$0] == "Chorus" ? $0 : nil }
    for (form, at) in repeated where names[form] == nil {
      if let leadIn, at.allSatisfy({ $0 + 1 < count && forms[$0 + 1] == leadIn }) {
        names[form] = "Pre-chorus"
      }
    }

    let typical = loudness.sorted()[count / 2]
    /// What an unnamed section does: it drops out, lifts, or just carries on.
    func role(_ form: String) -> String {
      let here = level(forms.indices.filter { forms[$0] == form })
      if here < 0.85 * typical { return "Breakdown" }
      if here > 1.15 * typical { return "Lift" }
      return "Interlude"
    }
    // Two different forms with one role are told apart by number.
    var roles = [String: String]()
    var taken = [String: Int]()
    for form in forms where names[form] == nil && roles[form] == nil {
      let base = role(form)
      taken[base, default: 0] += 1
      roles[form] = taken[base] == 1 ? base : "\(base) \(taken[base]!)"
    }
    var bridged = false
    return forms.indices.map { i in
      let once = repeated[forms[i]] == nil
      if i == 0 && (once || quiet[i]) { return "Intro" }
      if i == count - 1 && (once || quiet[i]) { return "Outro" }
      if quiet[i] { return "Instrumental" }
      if let name = names[forms[i]] { return name }
      // The one-off section late in the song is the bridge.
      if once && !bridged && i >= count / 2 {
        bridged = true
        return "Bridge"
      }
      return roles[forms[i]] ?? forms[i]
    }
  }
}
