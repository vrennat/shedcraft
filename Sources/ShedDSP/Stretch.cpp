#include "ShedDSP.h"
#include "TimeStretcher.hpp"
#define SIGNALSMITH_USE_ACCELERATE
#include "stretch/signalsmith-stretch.h"
#include <AudioToolbox/AudioToolbox.h>

namespace shed {
class Signalsmith final : public TimeStretcher {
  signalsmith::stretch::SignalsmithStretch<float> dsp{42};
  double speed = 1;
  bool prime = true;
  int lead = 0;

public:
  bool prepare(double rate, int channels, int) override {
    dsp.configure(channels, int(rate * .16), int(rate * .01));
    return true;
  }
  void setSpeedAndPitch(double ratio, double pitch, bool formants) override {
    speed = ratio;
    dsp.setTransposeSemitones(pitch);
    dsp.setFormantFactor(1, formants);
  }
  int latencyFrames() const override { return dsp.outputSeekLength(speed); }
  void reset() override { prime = true; }
  bool process(Source source, double frame, float **out, int count) override {
    int64_t start = std::floor(frame);
    if (prime) {
      lead = latencyFrames();
      dsp.outputSeek(Source::Window{source, start}, lead);
      prime = false;
    }
    int input = int(std::floor(frame + speed * count) - start);
    dsp.process(Source::Window{source, start + lead}, input, out, count);
    return true;
  }
};

// AU pulls its own input quanta. Discard its reported latency after each reset.
class Apple final : public TimeStretcher {
  AudioUnit unit = nullptr;
  Source source{};
  int64_t cursor = 0, time = 0;
  int latency = 0;
  bool valid = false;
  std::vector<float> input[2];
  static OSStatus pull(void *context, AudioUnitRenderActionFlags *,
                       const AudioTimeStamp *, UInt32, UInt32 n,
                       AudioBufferList *buffers) {
    auto &self = *static_cast<Apple *>(context);
    if (buffers->mNumberBuffers != 2 || n > self.input[0].size())
      return kAudio_ParamError;
    Source::Window window{self.source, self.cursor};
    for (int c = 0; c < 2; ++c) {
      auto *dest = static_cast<float *>(buffers->mBuffers[c].mData);
      if (!dest) {
        dest = self.input[c].data();
        buffers->mBuffers[c].mData = dest;
      } else if (buffers->mBuffers[c].mDataByteSize < n * sizeof(float))
        return kAudio_ParamError;
      buffers->mBuffers[c].mDataByteSize = UInt32(n * sizeof(float));
      for (UInt32 i = 0; i < n; ++i)
        dest[i] = window[c][i];
    }
    self.cursor += n;
    return noErr;
  }

public:
  ~Apple() override {
    if (unit)
      AudioComponentInstanceDispose(unit);
  }
  bool prepare(double rate, int channels, int maxBlock) override {
    AudioComponentDescription desc{kAudioUnitType_FormatConverter,
                                   kAudioUnitSubType_NewTimePitch,
                                   kAudioUnitManufacturer_Apple, 0, 0};
    auto component = AudioComponentFindNext(nullptr, &desc);
    if (!component) {
      fprintf(stderr, "AU missing\n");
      return false;
    }
    if (auto err = AudioComponentInstanceNew(component, &unit)) {
      fprintf(stderr, "AU new %d\n", err);
      return false;
    }
    AudioStreamBasicDescription fmt{rate,
                                    kAudioFormatLinearPCM,
                                    UInt32(kAudioFormatFlagsNativeFloatPacked) |
                                        kAudioFormatFlagIsNonInterleaved,
                                    4,
                                    1,
                                    4,
                                    UInt32(channels),
                                    32,
                                    0};
    for (auto scope : {kAudioUnitScope_Input, kAudioUnitScope_Output})
      if (AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, scope, 0,
                               &fmt, sizeof fmt))
        return false;
    for (auto &plane : input)
      plane.resize(std::max(16384, 4 * maxBlock));
    AURenderCallbackStruct callback{pull, this};
    if (AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback,
                             kAudioUnitScope_Input, 0, &callback,
                             sizeof callback) ||
        AudioUnitInitialize(unit))
      return false;
    Float64 seconds = 0;
    UInt32 size = sizeof seconds;
    AudioUnitGetProperty(unit, kAudioUnitProperty_Latency,
                         kAudioUnitScope_Global, 0, &seconds, &size);
    latency = int(std::lround(rate * seconds));
    return true;
  }
  void setSpeedAndPitch(double ratio, double pitch, bool) override {
    valid = !AudioUnitSetParameter(unit, kNewTimePitchParam_Rate,
                                   kAudioUnitScope_Global, 0, ratio, 0) &&
            !AudioUnitSetParameter(unit, kNewTimePitchParam_Pitch,
                                   kAudioUnitScope_Global, 0, pitch * 100, 0);
  }
  int latencyFrames() const override { return latency; }
  void reset() override {
    AudioUnitReset(unit, kAudioUnitScope_Global, 0);
    time = 0;
  }
  bool process(Source src, double frame, float **out, int count) override {
    if (!valid)
      return false;
    source = src;
    if (!time) {
      cursor = frame;
      float scratch[2][512];
      float *discard[] = {scratch[0], scratch[1]};
      for (int n = latency; n > 0; n -= 512)
        if (!render(discard, std::min(512, n)))
          return false;
    }
    return render(out, count);
  }
  bool render(float **out, int count) {
    AudioTimeStamp stamp{};
    stamp.mFlags = kAudioTimeStampSampleTimeValid;
    stamp.mSampleTime = time;
    AudioUnitRenderActionFlags flags = 0;
    struct {
      UInt32 n;
      AudioBuffer channels[2];
    } list{2, {{1, UInt32(count * 4), out[0]}, {1, UInt32(count * 4), out[1]}}};
    time += count;
    auto err = AudioUnitRender(unit, &flags, &stamp, 0, count,
                               reinterpret_cast<AudioBufferList *>(&list));
    return !err;
  }
};
std::unique_ptr<TimeStretcher> signalsmithEngine() {
  return std::make_unique<Signalsmith>();
}
std::unique_ptr<TimeStretcher> appleEngine() {
  return std::make_unique<Apple>();
}
std::unique_ptr<TimeStretcher> makeEngine(int kind) {
  switch (kind) {
  case ShedSignalsmith: return signalsmithEngine();
  case ShedApple: return appleEngine();
  case ShedBungee: return bungeeEngine();
  default: return nullptr;
  }
}
} // namespace shed

bool shedStretch(int kind, double rate, double speed, double pitch,
                 const float *l, const float *r, int64_t frames, float *outL,
                 float *outR, int64_t outputFrames) {
  auto engine = shed::makeEngine(kind);
  if (!engine || !engine->prepare(rate, 2, 512))
    return false;
  engine->setSpeedAndPitch(speed, pitch, false);
  for (int64_t i = 0; i < outputFrames;) {
    int n = int(std::min<int64_t>(512, outputFrames - i));
    float *out[] = {outL + i, outR + i};
    if (!engine->process({{l, r}, frames}, i * speed, out, n))
      return false;
    i += n;
  }
  return true;
}
