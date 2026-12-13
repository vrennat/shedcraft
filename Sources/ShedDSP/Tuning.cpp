#include "ShedDSP.h"
#include <Accelerate/Accelerate.h>
#include <complex>
#include <vector>

// Vote on a circle so pitches either side of the half-semitone boundary agree.
double shedTuning(const float *left, const float *right, int64_t frames, double rate) {
  constexpr int n = 32768;
  auto setup = vDSP_DFT_zop_CreateSetup(nullptr, n, vDSP_DFT_FORWARD);
  if (!setup)
    return 0;
  std::vector<float> input(n), zero(n), real(n), imag(n);
  std::complex<double> vote{};
  // Pool spectral votes instead of downmixing opposite-phase channels.
  for (auto samples : {left, right}) {
    for (int64_t start = 0; start < frames;
         start += std::max<int64_t>(n, frames / 48)) {
      int len = int(std::min<int64_t>(frames - start, n));
      if (len < rate * .08)
        continue;
      std::fill(input.begin(), input.end(), 0);
      for (int i = 0; i < len; i++)
        input[i] = samples[start + i] * (.5 - .5 * cos(2 * M_PI * i / len));
      vDSP_DFT_Execute(setup, input.data(), zero.data(), real.data(),
                       imag.data());
      auto magnitude = [&](int i) {
        return hypot(double(real[i]), double(imag[i]));
      };
      for (int i = 2; i < n / 2 - 1; i++) {
        double hz = rate * i / n;
        if (hz < 65 || hz > 4000)
          continue;
        double mid = magnitude(i), l = magnitude(i - 1), r = magnitude(i + 1);
        if (mid < 1e-4 || mid <= l || mid <= r)
          continue;
        double a = log(std::max(l, 1e-12)), b = log(mid),
               c = log(std::max(r, 1e-12));
        double freq = (i + .5 * (a - c) / (a - 2 * b + c)) * rate / n;
        vote += std::polar(mid * mid, 2 * M_PI * 12 * log2(freq / 440));
      }
    }
  }
  vDSP_DFT_DestroySetup(setup);
  return arg(vote) * 50 / M_PI;
}
