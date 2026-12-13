#pragma once
#include <cstdint>
#include <memory>

namespace shed {
struct Source {
  const float *channels[2];
  int64_t length, begin = 0, period = 0;
  struct Channel {
    const float *data;
    int64_t first, length, begin, period;
    float operator[](int i) const {
      auto index = first + i;
      // Stretchers read ahead and behind. Repeat the selected interval,
      // including any silence introduced by a stem alignment offset.
      if (period) {
        auto relative = (index - begin) % period;
        index = begin + (relative < 0 ? relative + period : relative);
      }
      return index >= 0 && index < length ? data[index] : 0;
    }
  };
  struct Window {
    const Source &source;
    int64_t first;
    Channel operator[](int c) const {
      return {source.channels[c], first, source.length, source.begin, source.period};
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
