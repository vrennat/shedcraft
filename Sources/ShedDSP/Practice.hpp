#pragma once
#include "ShedDSP.h"
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <vector>

namespace shed {
// Built once on the staging thread. Keep channel energy even for anti-phase audio.
struct Activity {
  std::vector<float> rms;
  float floor = .01f;
  int64_t length;
  Activity(const float *l, const float *r, int64_t n, double rate) : length(n) {
    double peak = 0;
    for (int64_t start = 0, k = 1; start < n; ++k) {
      auto end = std::min(n, int64_t(std::ceil(k * rate / 50)));
      double energy = 0;
      for (auto i = start; i < end; ++i)
        energy += double(l[i]) * l[i] + double(r[i]) * r[i];
      double level = std::sqrt(energy / (2 * (end - start)));
      rms.push_back(float(level));
      peak = std::max(peak, level);
      start = end;
    }
    // Estimate leakage from the quietest decile. Cap adaptation for dense
    // stems without rests, and lower the default for quiet recordings.
    auto sorted = rms;
    auto low = sorted.begin() + sorted.size() / 10;
    std::nth_element(sorted.begin(), low, sorted.end());
    float noise = 2 * (*low);
    floor = std::max(.0001f, std::min(float(peak * .25), std::max(floor, noise)));
  }
  bool expected(int64_t frame, double rate) const {
    if (frame < 0 || frame >= length)
      return false;
    auto bin = size_t(frame * 50.0 / rate);
    return bin < rms.size() && rms[bin] > floor;
  }
};

// Notes and rests, from one 20 ms level after another. A note needs a fresh
// attack, with a 100 ms refractory period. Crossing the floor on a gentle
// release latches the sustain exemption until the next note, including the
// silent tail.
struct Phrase {
  int attacks = 0, age = 5, falling = 0, sounding = 0, quiet = 0;
  float previous = 0, lastDrop = 0;
  bool sustain = false;

  // Under `floor` is silence. A note reaches at least `note`.
  void hear(float level, float floor, float note) {
    age = std::min(age + 1, 5);
    if (level >= note && level > previous * 1.8f && age >= 5) {
      attacks = std::min(2, attacks + 1);
      age = 0;
    }
    // A linear release can reach zero in one final step. Compare its
    // slope too, so the last step need not meet the exponential ratio.
    float drop = previous - level;
    bool smooth = drop > 0 && (level >= previous * .55f || drop <= lastDrop * 1.25f);
    if (level >= floor) {
      sustain = false;
      falling = smooth ? std::min(3, falling + 1) : 0;
      sounding = std::min(sounding + 1, 50);
    } else if (sounding) {
      sustain = falling >= 3 && smooth;
      falling = sounding = 0;
    }
    lastDrop = drop;
    previous = level;
  }
};

// Decides when the player has stopped, in one of two ways. Not knowing never
// counts as stopping: a missed stop costs less than a restart mid-phrase.
struct Listener {
  static constexpr float silence = .007943282f; // -42 dBFS
  // The input as it is. When it falls silent while the song is loud, the song
  // is not in it, so what was heard before was the player.
  Phrase whole;
  // The input without the song, for when it comes from speakers.
  Phrase rest;
  // How loud the player has been lately.
  float player = 0;
  bool learned = false;

  bool armed() const { return (learned ? rest : whole).attacks >= 2; }
  bool signalPresent() const { return (learned ? rest : whole).sounding; }
  bool resting() const { return whole.quiet || rest.quiet; }
  void startOver() { whole.quiet = rest.quiet = 0; }

  bool observe(const ShedHeard &heard, bool expected, double holdSeconds) {
    whole.hear(heard.level.level, silence, silence * 2);
    if (whole.attacks < 2 || !expected || whole.sustain || whole.sounding)
      whole.quiet = 0;
    else if (heard.loud)
      ++whole.quiet;

    // Some of the song is always left, so silence is anything well under the
    // song. It stays well under the player too, who may play softer than that.
    float floor = std::max(silence, std::min(heard.song * .35f, player * .25f));
    // Loud speakers distort, which leaves the most at the song's own peaks.
    float all = heard.level.level;
    float peak = std::sqrt(std::max(0.f, all * all - heard.rest * heard.rest));
    float note = std::max({silence * 2, heard.song * .5f, peak * .7f});
    player = std::max(player * .998f, heard.rest >= note ? heard.rest : 0);
    rest.hear(heard.rest, floor, std::max(note, floor * 2));
    learned = heard.learned;
    if (!learned)
      rest.attacks = 0;
    bool speakers = floor > silence;
    if (rest.attacks < 2 || !expected || (rest.sustain && !speakers))
      rest.quiet = 0;
    else if (!rest.sounding)
      ++rest.quiet;
    else // A drum hit leaves a short trace. A player lasts longer.
      rest.quiet = speakers && rest.sounding < 4 ? std::max(0, rest.quiet - 1) : 0;

    double hold = std::clamp(holdSeconds, .45, 1.2) * 50;
    return whole.quiet >= hold || rest.quiet >= hold;
  }
};
} // namespace shed
