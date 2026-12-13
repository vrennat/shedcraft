#include "TimeStretcher.hpp"
#include <bungee/Bungee.h>
#include <algorithm>
#include <cmath>
#include <vector>

#ifndef EIGEN_MPL2_ONLY
#error Bungee must be built with MPL-only Eigen
#endif

namespace shed {
// Resample on input so that all voices have the same synthesis hop,
// including a bass audition an octave above the transposed key.
class Granular final : public TimeStretcher {
  using Stretch = Bungee::Stretcher<Bungee::Basic>;
  std::unique_ptr<Stretch> dsp;
  Bungee::Request request{};
  Bungee::OutputChunk chunk{};
  std::vector<float> input;
  int stride = 0, consumed = 0;
  bool prime = true;

  bool grain(Source source) {
    auto origin = std::floor(request.position);
    auto range = dsp->specifyGrain(request, origin);
    int size = range.end - range.begin;
    if (size < 0 || size > stride)
      return false;
    Source::Window window{source, int64_t(origin) + range.begin};
    for (int c = 0; c < 2; ++c)
      for (int i = 0; i < size; ++i)
        input[c * stride + i] = window[c][i];
    dsp->analyseGrain(input.data(), stride);
    dsp->synthesiseGrain(chunk);
    dsp->next(request);
    consumed = 0;
    return chunk.frameCount > 0;
  }

public:
  bool prepare(double rate, int channels, int) override {
    dsp = std::make_unique<Stretch>(Bungee::SampleRates{int(rate), int(rate)}, channels);
    // Leave room for fine tuning above two octaves and interpolation padding.
    stride = dsp->maxInputFrameCount() * 11 / 10 + 16;
    input.resize(channels * stride);
    request.resampleMode = resampleMode_autoIn;
    return true;
  }
  void setSpeedAndPitch(double speed, double pitch, bool) override {
    request.speed = speed;
    request.pitch = std::exp2(pitch / 12);
  }
  int latencyFrames() const override { return 0; } // compensated at the grain boundary
  void reset() override { prime = true; }
  bool process(Source source, double frame, float **out, int count) override {
    if (prime) {
      request.position = frame;
      // Two leading window quadrants and two pipeline hops. The next
      // chunk begins at request[0].position == frame, even after a seek.
      dsp->preroll(request);
      dsp->preroll(request);
      for (int i = 0; i < 4; ++i)
        if (!grain(source))
          return false;
      consumed = chunk.frameCount;
      prime = false;
    }
    for (int i = 0; i < count;) {
      if (consumed == chunk.frameCount && !grain(source))
        return false;
      int n = std::min(count - i, chunk.frameCount - consumed);
      for (int c = 0; c < 2; ++c)
        std::copy_n(chunk.data + c * chunk.channelStride + consumed, n, out[c] + i);
      consumed += n;
      i += n;
    }
    return true;
  }
};
std::unique_ptr<TimeStretcher> bungeeEngine() {
  return std::make_unique<Granular>();
}
} // namespace shed
