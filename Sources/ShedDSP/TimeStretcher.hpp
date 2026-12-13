#pragma once
#include <cstdint>
#include <memory>

namespace shed {
struct Source {
  const float *channels[2];
  int64_t length;
  struct Channel {
    const float *data;
    int64_t first, length;
    float operator[](int i) const {
      auto index = first + i;
      return index >= 0 && index < length ? data[index] : 0;
    }
  };
  struct Window {
    const Source &source;
    int64_t first;
    Channel operator[](int c) const {
      return {source.channels[c], first, source.length};
    }
  };
};

struct TimeStretcher {
  virtual ~TimeStretcher() = default;
  virtual bool prepare(double sampleRate, int channels, int maxBlockFrames) = 0;
  virtual void setSpeedAndPitch(double speedRatio, double semitones,
                                bool preserveFormants) = 0;
  virtual int latencyFrames() const = 0;
  // Planar stereo. Caller owns fractional source clock. Reset before
  // discontinuities.
  virtual bool process(Source source, double frame, float **out, int count) = 0;
  virtual void reset() = 0;
};
std::unique_ptr<TimeStretcher> signalsmithEngine();
std::unique_ptr<TimeStretcher> appleEngine();
std::unique_ptr<TimeStretcher> bungeeEngine();
std::unique_ptr<TimeStretcher> makeEngine(int kind);
} // namespace shed
