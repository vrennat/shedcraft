#include "ShedDSP.h"
#include "TimeStretcher.hpp"
#include <algorithm>
#include <atomic>
#include <cmath>
#include <vector>

namespace {
template <class T, unsigned N = 256> struct Queue {
  static_assert(std::atomic<unsigned>::is_always_lock_free);
  std::atomic<unsigned> head{0}, tail{0};
  T values[N]{};
  bool push(T value) {
    auto i = head.load(std::memory_order_relaxed);
    if (i - tail.load(std::memory_order_acquire) == N)
      return false;
    values[i % N] = value;
    head.store(i + 1, std::memory_order_release);
    return true;
  }
  bool pop(T &value) {
    auto i = tail.load(std::memory_order_relaxed);
    if (i == head.load(std::memory_order_acquire))
      return false;
    value = values[i % N];
    tail.store(i + 1, std::memory_order_release);
    return true;
  }
};
struct Coefficients {
  double b0 = 1, b1 = 0, b2 = 0, a1 = 0, a2 = 0;
  static Coefficients peak(double hz, double db, double rate) {
    if (!db || hz >= rate / 2)
      return {};
    double w = 2 * M_PI * hz / rate, alpha = sin(w) * .5, a = pow(10, db / 40),
           norm = 1 / (1 + alpha / a);
    return {(1 + alpha * a) * norm, -2 * cos(w) * norm, (1 - alpha * a) * norm,
            -2 * cos(w) * norm, (1 - alpha / a) * norm};
  }
};
struct Biquad {
  double x = 0, y = 0;
  float filter(float v, Coefficients k) {
    double o = v * k.b0 + x;
    x = v * k.b1 - o * k.a1 + y;
    y = v * k.b2 - o * k.a2;
    return float(o);
  }
};
struct Command {
  ShedSettings settings;
  int64_t frame;
  int playing;
  Coefficients eq[5];
};
} // namespace

struct AudioTransportGraph {
  double rate;
  std::vector<float> left, right, tailL, tailR, historyL, historyR;
  int historyIndex = 0;
  shed::Source source;
  std::unique_ptr<shed::TimeStretcher> engine = shed::signalsmithEngine();
  Queue<Command> commands;
  Queue<ShedStatus> statuses;
  Command config{};
  Biquad filters[2][5]{};
  int fadeSize, fade = 0, passes = 0;
  int64_t frame = 0;
  double fraction = 0, speed = 1, countdown = 0, beatLength = 0, phase = 0,
         toneGain = 0;
  bool playing = false;
  uint64_t wraps = 0;
  AudioTransportGraph(double sr, const float *l, const float *r, int64_t n)
      : rate(sr), left(l, l + n), right(r, r + n),
        source{{left.data(), right.data()}, n} {
    fadeSize = int(std::round(rate * .005));
    tailL.resize(fadeSize);
    tailR.resize(fadeSize);
    historyL.resize(fadeSize);
    historyR.resize(fadeSize);
    config.settings.bpm = 120;
    config.settings.speed = 1;
    engine->prepare(rate, 2, std::max(512, fadeSize));
  }
  void voice(float *l, float *r, int n) {
    if (speed == 1 && config.settings.pitch == 0) {
      for (int i = 0; i < n; i++) {
        auto k = std::min(frame + i, source.length - 1);
        l[i] = left[k];
        r[i] = right[k];
      }
    } else {
      float *out[] = {l, r};
      auto bounded = source;
      if (config.settings.loop)
        bounded.length = config.settings.b;
      engine->process(bounded, frame + fraction, out, n);
    }
  }
  // Mirror the last five milliseconds of rendered audio at the splice. Never
  // pull input beyond B, even when it contains an unrelated transient.
  void transition() {
    if (playing && countdown <= 0) {
      for (int j = 0; j < fadeSize; j++) {
        int k = historyIndex - 1 - j;
        if (k < 0)
          k += fadeSize;
        tailL[j] = historyL[k];
        tailR[j] = historyR[k];
      }
      fade = fadeSize;
    }
    engine->reset();
  }
  void apply(Command cmd) {
    const auto &s = cmd.settings;
    auto &old = config.settings;
    bool restart = cmd.playing == 1;
    bool changed = s.speed != old.speed;
    bool jump = cmd.frame >= 0 || (s.loop && (frame < s.a || frame >= s.b));
    const bool boundary = s.loop != old.loop || (s.loop && s.b != old.b);
    if (jump || cmd.playing >= 0 || changed || s.pitch != old.pitch || boundary)
      transition();
    if (changed || restart || jump || s.passes != old.passes)
      passes = 0;
    if (changed || restart || (old.passes && !s.passes))
      speed = s.speed;
    if (cmd.frame >= 0) {
      frame = std::min(cmd.frame, source.length - 1);
      fraction = 0;
    }
    if (s.loop && (frame < s.a || frame >= s.b)) {
      frame = s.a;
      fraction = 0;
    }
    if (cmd.playing >= 0) {
      playing = restart;
      beatLength = rate * 60 / s.bpm / speed;
      countdown = restart ? std::round(beatLength * s.countIn) : 0;
    }
    engine->setSpeedAndPitch(speed, s.pitch, false);
    config = cmd;
  }
  float click(double t) {
    return t < rate * .025 ? float(.28 * sin(t * 2 * M_PI * 1100 / rate) *
                                   exp(-t / (rate * .005)))
                           : 0;
  }
  void render(float *l, float *r, int remaining) {
    Command cmd{};
    for (int i = 0; i < 256 && commands.pop(cmd); i++)
      apply(cmd);
    const auto &s = config.settings;
    while (remaining > 0) {
      int n = std::min(remaining, 512);
      bool active = playing && countdown <= 0;
      auto end = s.loop ? s.b : source.length;
      if (active) {
        n = std::min<double>(
            n, std::max(1., ceil((end - frame - fraction) / speed - 1e-9)));
        voice(l, r, n);
      } else {
        if (countdown > 0)
          n = std::min<double>(n, countdown);
        std::fill_n(l, n, 0);
        std::fill_n(r, n, 0);
      }
      double beat = rate * 60 / s.bpm;
      for (int i = 0; i < n; i++) {
        float a = l[i], b = r[i];
        if (fade) {
          int j = fadeSize - fade--;
          double x = M_PI_2 * j / (fadeSize - 1);
          a = a * sin(x) + tailL[j] * cos(x);
          b = b * sin(x) + tailR[j] * cos(x);
        }
        historyL[historyIndex] = a;
        historyR[historyIndex] = b;
        if (++historyIndex == fadeSize)
          historyIndex = 0;
        switch (s.mode) {
        case 1:
          a = b = (a + b) * .5f;
          break;
        case 2:
          b = a;
          break;
        case 3:
          a = b;
          break;
        case 4:
          a = b = (a - b) * .5f;
          break;
        }
        for (int k = 0; k < 5; k++) {
          a = filters[0][k].filter(a, config.eq[k]);
          b = filters[1][k].filter(b, config.eq[k]);
        }
        float cue = 0;
        if (countdown > 0) {
          cue =
              click(fmod(ceil(countdown / beatLength) * beatLength - countdown,
                         beatLength));
          --countdown;
        } else if (active && s.click) {
          double pos = fmod(frame - s.grid + fraction + i * speed, beat);
          cue = click((pos < 0 ? pos + beat : pos) / speed);
        }
        toneGain =
            std::clamp(toneGain + (s.tone ? 1 : -1) / (rate * .01), 0., 1.);
        if (toneGain > 0) {
          cue += float(.18 * toneGain * sin(phase));
          phase += 2 * M_PI * 440 / rate;
          if (phase >= 2 * M_PI)
            phase -= 2 * M_PI;
        }
        l[i] = a + cue;
        r[i] = b + cue;
      }
      if (active) {
        double delta = fraction + n * speed;
        auto whole = int64_t(floor(delta + 1e-9));
        frame += whole;
        fraction = std::max(0., delta - whole);
        if (frame >= end) {
          if (s.loop) {
            transition();
            frame = s.a;
            fraction = 0;
            ++wraps;
            if (s.passes > 0 && ++passes >= s.passes) {
              passes = 0;
              if (speed < s.target)
                speed = std::min(s.target, speed + s.step);
              engine->setSpeedAndPitch(speed, s.pitch, false);
            }
          } else {
            playing = false;
            frame = 0;
            fraction = 0;
            engine->reset();
          }
        }
      }
      l += n;
      r += n;
      remaining -= n;
    }
    statuses.push({frame, speed,
                   countdown > 0 ? int(ceil(countdown / beatLength)) : 0,
                   playing, wraps});
  }
};

AudioTransportGraph *shedCreate(double rate, const float *l, const float *r,
                                int64_t frames) {
  if (!l || !r || frames < 1 || !(rate >= 8000 && rate <= 384000))
    return nullptr;
  return new AudioTransportGraph(rate, l, r, frames);
}
void shedDestroy(AudioTransportGraph *g) { delete g; }
bool shedSend(AudioTransportGraph *g, ShedSettings s, int64_t frame,
              int playing) {
  if (!(s.speed >= .25 && s.speed <= 2 && s.bpm >= 20 && s.bpm <= 400 &&
        fabs(s.pitch) <= 12.51))
    return false;
  if (s.loop && (s.a < 0 || s.b > g->source.length || s.b <= s.a))
    return false;
  Command c{s, frame, playing, {}};
  constexpr double hz[] = {80, 250, 1000, 4000, 12000};
  for (int i = 0; i < 5; i++)
    c.eq[i] = Coefficients::peak(hz[i], s.eq[i], g->rate);
  return g->commands.push(c);
}
bool shedPoll(AudioTransportGraph *g, ShedStatus *status) {
  return g->statuses.pop(*status);
}
#if __has_attribute(nonblocking)
__attribute__((nonblocking))
#endif
void shedRender(AudioTransportGraph *g, float *l, float *r, int count) {
  g->render(l, r, count);
}
