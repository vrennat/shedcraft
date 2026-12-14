#include "ShedDSP.h"
#include <Accelerate/Accelerate.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <vector>

namespace {
// Direct constant-Q projections at tuned semitone centers. A Hann window
// spanning two cycles of the adjacent-bin difference puts the neighboring
// note near its first null. Cap the lowest notes at half a second.
struct Kernel {
  std::vector<float> real, imag;
  void prepare(double hz, double rate) {
    int n = int(
        std::round(rate * std::min(.5, 2 / (hz * (std::exp2(1. / 12) - 1)))));
    real.resize(n);
    imag.resize(n);
    for (int i = 0; i < n; ++i) {
      double w = 2 * (1 - std::cos(2 * M_PI * i / n)) / n;
      double phase = 2 * M_PI * hz * i / rate;
      real[i] = w * std::cos(phase);
      imag[i] = w * std::sin(phase);
    }
  }

  float magnitude(const float *samples, int64_t length, int64_t center) const {
    // Stay inside the beat. Shorter beats use the middle of the kernel.
    int n = int(real.size());
    int count = int(std::min<int64_t>(length, n));
    int offset = (n - count) / 2;
    auto start = std::clamp<int64_t>(center - count / 2, 0, length - count);
    float a, b;
    vDSP_dotpr(samples + start, 1, real.data() + offset, 1, &a, count);
    vDSP_dotpr(samples + start, 1, imag.data() + offset, 1, &b, count);
    return std::sqrt(a * a + b * b);
  }
};
} // namespace

struct ShedChroma {
  double rate;
  std::array<Kernel, 72> notes; // C1 through B6
};

ShedChroma *shedChromaCreate(double rate, double tuningCents) {
  if (!(rate >= 8000 && rate <= 384000 && std::abs(tuningCents) <= 50))
    return nullptr;
  auto bank = new ShedChroma{rate, {}};
  for (int i = 0; i < 72; ++i)
    bank->notes[i].prepare(
        440 * std::exp2((24 + i - 69 + tuningCents / 100) / 12), rate);
  return bank;
}

void shedChromaDestroy(ShedChroma *bank) { delete bank; }

void shedChromaRead(const ShedChroma *bank, const float *left,
                    const float *right, int64_t frames, float *chroma,
                    float *bass) {
  std::fill_n(chroma, 12, 0.f);
  std::fill_n(bass, 12, 0.f);
  if (frames < bank->rate * .035)
    return;
  // Pool magnitudes, not waveforms, so opposite-phase stereo survives.
  int windows = std::max(1, int(std::round(10 * frames / bank->rate)));
  for (int k = 0; k < windows; ++k) {
    int64_t center = (2 * k + 1) * frames / (2 * windows);
    float bins[74]{};
    for (int i = 0; i < 72; ++i) {
      auto &note = bank->notes[i];
      bins[i + 1] = (note.magnitude(left, frames, center) +
                     note.magnitude(right, frames, center)) *
                    .5f;
    }
    // Suppress adjacent leakage, retaining both notes of a semitone dyad.
    for (int i = 0; i < 72; ++i) {
      float x = bins[i + 1] - .55f * std::max(bins[i], bins[i + 2]);
      if (x > 0 && std::isfinite(x)) {
        chroma[i % 12] += x / windows;
        if (i < 24)
          bass[i % 12] += x / windows;
      }
    }
  }
}
