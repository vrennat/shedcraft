#pragma once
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

// One observation every 20 ms. A note needs a fresh attack, with a 100 ms
// refractory period. Crossing the floor on a gentle release latches the
// sustain exemption until the next note, including the silent tail.
struct Listener {
  int attacks = 0, age = 5, falling = 0, quiet = 0;
  float previous = 0, lastDrop = 0;
  bool sustain = false;

  static constexpr float silence = .007943282f; // -42 dBFS
  bool signalPresent() const { return previous >= silence; }

  bool observe(float rms, bool expected, double holdSeconds) {
    age = std::min(age + 1, 5);
    if (rms >= silence * 2 && rms > previous * 1.8f && age >= 5) {
      attacks = std::min(2, attacks + 1);
      age = 0;
    }
    // A linear release can reach zero in one final step. Compare its
    // slope too, so the last step need not meet the exponential ratio.
    float drop = previous - rms;
    bool smooth = drop > 0 && (rms >= previous * .55f || drop <= lastDrop * 1.25f);
    if (rms >= silence) {
      sustain = false;
      falling = smooth ? std::min(3, falling + 1) : 0;
    } else if (previous >= silence) {
      sustain = falling >= 3 && smooth;
      falling = 0;
    }
    lastDrop = drop;
    previous = rms;
    if (attacks < 2 || !expected || sustain || rms >= silence) {
      quiet = 0;
      return false;
    }
    return ++quiet >= std::clamp(holdSeconds, .45, 1.2) * 50;
  }
};
} // namespace shed
