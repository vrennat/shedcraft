#include "ShedDSP.h"
#include "TimeStretcher.hpp"
#include "Practice.hpp"
#include <algorithm>
#include <atomic>
#include <cmath>
#include <vector>

namespace {
template <class T, unsigned N = 256> struct Queue {
  static_assert(std::atomic<unsigned>::is_always_lock_free);
  std::atomic<unsigned> head{0}, tail{0};
  T values[N]{};
  bool push(T value, unsigned reserve = 0) {
    auto i = head.load(std::memory_order_relaxed);
    if (i - tail.load(std::memory_order_acquire) >= N - reserve)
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
// The callback raises a peak and the display takes it.
struct Peak {
  static_assert(std::atomic<float>::is_always_lock_free);
  std::atomic<float> value{0};
  void raise(float v) {
    float old = value.load(std::memory_order_relaxed);
    while (v > old &&
           !value.compare_exchange_weak(old, v, std::memory_order_relaxed)) {
    }
  }
  float take() { return value.exchange(0, std::memory_order_relaxed); }
};
struct Coefficients {
  double b0 = 1, b1 = 0, b2 = 0, a1 = 0, a2 = 0;
  bool passes() const { return b0 == 1 && !b1 && !b2 && !a1 && !a2; }
  // Robert Bristow-Johnson's cookbook filters. Invalid bands pass through.
  static Coefficients of(ShedBand band, double rate, int stage) {
    double hz = band.frequency, q = band.q, db = band.gain;
    bool cuts = band.kind == ShedBandLowCut || band.kind == ShedBandHighCut;
    int stages = cuts ? std::clamp(band.stages, 1, int(ShedStageCount)) : 1;
    if (stage >= stages)
      return {};
    // Butterworth sections for a steeper cut. The width sets the resonance of
    // the sharpest one, so 0.707 stays maximally flat at every slope.
    if (stages > 1) {
      double flat = 1 / (2 * sin((2 * stage + 1) * M_PI / (4 * stages)));
      q = stage == 0 ? flat * q * M_SQRT2 : flat;
    }
    bool shapes = band.kind == ShedBandBell || band.kind == ShedBandLowShelf ||
                  band.kind == ShedBandHighShelf;
    if (band.kind <= ShedBandOff || band.kind > ShedBandNotch ||
        !(hz > 0 && hz < rate / 2 && q > 0 && std::isfinite(db)) ||
        (shapes && db == 0))
      return {};
    double w = 2 * M_PI * hz / rate, c = cos(w), alpha = sin(w) / (2 * q),
           a = pow(10, db / 40), r = 2 * std::sqrt(a) * alpha;
    auto norm = [](double b0, double b1, double b2, double a0, double a1,
                   double a2) {
      return Coefficients{b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0};
    };
    switch (band.kind) {
    case ShedBandBell:
      return norm(1 + alpha * a, -2 * c, 1 - alpha * a, 1 + alpha / a, -2 * c,
                  1 - alpha / a);
    case ShedBandLowShelf:
      return norm(a * ((a + 1) - (a - 1) * c + r),
                  2 * a * ((a - 1) - (a + 1) * c),
                  a * ((a + 1) - (a - 1) * c - r), (a + 1) + (a - 1) * c + r,
                  -2 * ((a - 1) + (a + 1) * c), (a + 1) + (a - 1) * c - r);
    case ShedBandHighShelf:
      return norm(a * ((a + 1) + (a - 1) * c + r),
                  -2 * a * ((a - 1) + (a + 1) * c),
                  a * ((a + 1) + (a - 1) * c - r), (a + 1) - (a - 1) * c + r,
                  2 * ((a - 1) - (a + 1) * c), (a + 1) - (a - 1) * c - r);
    case ShedBandLowCut:
      return norm((1 + c) / 2, -(1 + c), (1 + c) / 2, 1 + alpha, -2 * c,
                  1 - alpha);
    case ShedBandHighCut:
      return norm((1 - c) / 2, 1 - c, (1 - c) / 2, 1 + alpha, -2 * c,
                  1 - alpha);
    default:
      return norm(1, -2 * c, 1, 1 + alpha, -2 * c, 1 - alpha);
    }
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
// Copies a stream into 12 kHz slices that sit on host time. A block's own time
// places its samples, so clocks that drift apart stay together here.
struct Tap {
  static constexpr double grid = ShedSliceRate;
  Queue<ShedSlice, 256> slices;
  double rate = 0, end = 0;
  Coefficients low[2];
  Biquad filters[2][2]{};
  float last[2]{};
  int64_t next = 0;
  ShedSlice slice{-1, {}};

  void write(const float *l, const float *r, int n, double blockRate, double time) {
    if (!(time > 0))
      return;
    if (blockRate != rate) {
      rate = blockRate;
      ShedBand cut{ShedBandHighCut, float(std::min(4800., rate * .4)), 0, .707f, 2};
      for (int i = 0; i < 2; ++i)
        low[i] = Coefficients::of(cut, rate, i);
    }
    // A block that does not follow the last one starts again at its own time.
    if (std::abs(time - end) > .001)
      next = int64_t(std::ceil(time * grid));
    end = time + n / rate;
    const double step = grid / rate;
    double at = time * grid;
    for (int i = 0; i < n; ++i, at += step) {
      float value[2] = {l[i], r[i]};
      for (int c = 0; c < 2; ++c)
        for (int k = 0; k < 2; ++k)
          value[c] = filters[c][k].filter(value[c], low[k]);
      for (; next <= at; ++next) {
        float x = float(std::clamp(1 - (at - next) / step, 0., 1.));
        int64_t index = next / ShedSliceSize;
        if (index != slice.index) {
          if (slice.index >= 0)
            slices.push(slice);
          slice = {index, {}};
        }
        for (int c = 0; c < 2; ++c)
          slice.samples[c][next % ShedSliceSize] = std::lerp(last[c], value[c], x);
      }
      std::copy_n(value, 2, last);
    }
  }
};
constexpr int ShedSections = ShedBandCount * ShedStageCount;
static_assert(ShedSections <= 64);
// One stem's filters, indexed by band slot and stage. Bit n of `live` marks a
// section that changes the sound, so a flat stem runs no filters at all.
struct StemEQ {
  Coefficients k[ShedSections];
  uint64_t live = 0;
};
struct Stereo {
  std::vector<float> l, r;
  Stereo(const float *left, const float *right, int64_t n)
      : l(left, left + n), r(right, right + n) {}
};
struct Voice {
  std::shared_ptr<const Stereo> audio;
  std::unique_ptr<shed::TimeStretcher> engine;
  double pitch = 0;
  float gain = 0, target = 0, step = 0;
  int remaining = 0;
  int64_t offset = 0;
  Biquad eq[2][ShedSections]{};

  // In filter order, one section at a time over the block.
  void equalize(float *a, float *b, int n, const StemEQ &e, uint64_t run) {
    for (; run; run &= run - 1) {
      int k = __builtin_ctzll(run);
      auto c = e.k[k];
      auto &x = eq[0][k], &y = eq[1][k];
      for (int i = 0; i < n; ++i) {
        a[i] = x.filter(a[i], c);
        b[i] = y.filter(b[i], c);
      }
    }
  }
  void clear(uint64_t sections) {
    for (; sections; sections &= sections - 1) {
      int k = __builtin_ctzll(sections);
      eq[0][k] = eq[1][k] = {};
    }
  }

  void configure(double speed, ShedVoice v) {
    if (v.offset != offset)
      engine->reset();
    pitch = v.pitch;
    offset = v.offset;
    engine->setSpeedAndPitch(speed, pitch);
  }
  void setGain(float level, int ramp) {
    if (!ramp) {
      target = gain = level;
      remaining = 0;
    } else if (target != level) {
      remaining = ramp;
      target = level;
      step = (target - gain) / ramp;
    }
  }
};

// The producer owns all storage. A bank crosses the command queue once and
// stays live until the callback releases it after the last crossfade sample.
struct Bank {
  std::atomic<bool> retired{false};
  Voice voices[ShedStemCount];
  std::shared_ptr<const shed::Activity> activity[ShedStemCount];
  int mask = 0;
  void reset() {
    for (auto &v : voices)
      if (v.engine)
        v.engine->reset();
  }
  void setGains(const ShedSettings &s, bool backingPass, int ramp) {
    for (int i = 0; i < ShedStemCount; ++i) {
      if (!voices[i].engine)
        continue;
      bool mute = s.alternatingStem && ((i + 1 == s.alternatingStem) == backingPass);
      voices[i].setGain(mute ? 0 : (mask ? s.voices[i].gain : 1), ramp);
    }
  }
  void configure(const ShedSettings &s, double speed, bool backingPass, int ramp) {
    for (int i = 0; i < ShedStemCount; ++i)
      if (voices[i].engine)
        voices[i].configure(speed, mask ? s.voices[i] : ShedVoice{s.pitch, 1, 0});
    setGains(s, backingPass, ramp);
  }
  // `run` names each stem's sections to filter. A stem whose slot is `tapSlot`
  // also leaves its mono signal in `tap`, after its filters and before its fader.
  bool mix(double pos, double speed, int64_t begin, int64_t period,
           float *l, float *r, int n, Peak *peaks, const StemEQ *eq,
           const uint64_t *run, int tapSlot, float *tap) {
    std::fill_n(l, n, 0);
    std::fill_n(r, n, 0);
    float a[512], b[512];
    float *out[] = {a, b};
    for (auto &v : voices) {
      if (!v.engine)
        continue;
      auto &pcm = *v.audio;
      shed::Source src{{pcm.l.data(), pcm.r.data()},
                       int64_t(pcm.l.size()), begin - v.offset, period};
      if (!mask && speed == 1 && v.pitch == 0) {
        std::copy_n(pcm.l.data() + int64_t(pos), n, l);
        std::copy_n(pcm.r.data() + int64_t(pos), n, r);
        return true;
      }
      if (!v.engine->process(src, pos - v.offset, out, n))
        return false;
      int slot = int(&v - voices);
      if (mask && run[slot])
        v.equalize(a, b, n, eq[slot], run[slot]);
      if (mask && slot == tapSlot)
        for (int i = 0; i < n; ++i)
          tap[i] = (a[i] + b[i]) * .5f;
      float peak = 0;
      for (int i = 0; i < n; ++i) {
        if (v.remaining) {
          v.gain += v.step;
          if (!--v.remaining)
            v.gain = v.target;
        }
        l[i] += a[i] * v.gain;
        r[i] += b[i] * v.gain;
        peak = std::max(peak, std::max(fabsf(a[i]), fabsf(b[i])) * v.gain);
      }
      if (mask)
        peaks[slot].raise(peak);
    }
    return true;
  }
};
struct BeatTable {
  std::vector<int64_t> frames;
  std::vector<uint8_t> sounds;
  std::atomic<bool> retired{false};

  double interval(int64_t frame, double fallback) const {
    if (frames.size() < 2)
      return fallback;
    auto next = std::upper_bound(frames.begin(), frames.end(), frame);
    next = std::clamp(next, frames.begin() + 1, frames.end() - 1);
    return *next - *(next - 1);
  }
};
struct Command {
  Bank *bank;
  ShedSettings settings;
  int64_t frame;
  int playing;
  Coefficients eq[ShedBandCount][ShedStageCount];
  StemEQ stems[ShedStemCount];
  BeatTable *beats = nullptr;
  uint64_t serial = 0;
};
} // namespace

struct AudioTransportGraph {
  double rate;
  std::vector<float> tailL, tailR, historyL, historyR;
  int historyIndex = 0;
  int64_t length;
  std::atomic<bool> failed{false};
  // Input is the sole producer of windows. Odd epochs accept input, even
  // epochs discard it. Never carry partial windows across transport changes.
  static_assert(std::atomic<uint64_t>::is_always_lock_free);
  struct Window { uint64_t epoch; float rms; };
  Queue<Window, 16> windows;
  // The same 20 ms levels for practice time, whatever the transport is doing.
  Queue<ShedLevel, 1024> levels;
  // What the input hears and what the output plays, to tell the player from the
  // song when it comes from speakers.
  std::atomic<bool> tapping{false};
  Tap heard, played;
  double levelEnergy = 0;
  int levelSamples = 0;
  std::atomic<uint64_t> epoch{0}, request{0};
  uint64_t inputEpoch = 0, applied = 0, restarts = 0;
  double energy = 0;
  int samples = 0;
  shed::Listener listener;
  int fading = 0, restartFadeSize;
  void resetListener() {
    listener = {};
    epoch.store((epoch.load() | 1) + 1);
  }
  Queue<Command> commands;
  Queue<ShedStatus> statuses;
  Peak stemPeaks[ShedStemCount], outputPeaks[2];
  std::atomic<float> scope[ShedScopeSize]{};
  std::atomic<unsigned> scoped{0};
  std::atomic<int> scopeSource{0}, scopeShown{0};
  // Each stem's sections to filter. A section that went flat runs one more
  // active block with pass-through coefficients, so its memory drains as the
  // output equalizer's does.
  uint64_t running[ShedStemCount]{};
  bool draining = false;
  Command config{};
  Biquad filters[2][ShedBandCount][ShedStageCount]{};
  int fadeSize, fade = 0, passes = 0;
  int64_t frame = 0;
  double fraction = 0, speed = 1, countdown = 0, beatLength = 0, phase = 0,
         toneGain = 0;
  bool playing = false, paused = false, backingPass = false;
  uint64_t serial = 0; // render thread
  uint64_t sent = 0;   // producer thread
  uint64_t wraps = 0;
  AudioTransportGraph(double sr, const float *l, const float *r, int64_t n)
      : rate(sr), length(n), master(std::make_shared<Stereo>(l, r, n)) {
    restartFadeSize = int(std::round(rate * .08));
    fadeSize = int(std::round(rate * .005));
    tailL.resize(fadeSize);
    tailR.resize(fadeSize);
    historyL.resize(fadeSize);
    historyR.resize(fadeSize);
    config.settings.bpm = 120;
    config.settings.speed = 1;
  }
  // Producer-only state. Reclaim retired banks and build replacements here,
  // never on the render thread.
  std::shared_ptr<Stereo> master, stems[ShedStemCount];
  std::shared_ptr<shed::Activity> activity[ShedStemCount];
  std::vector<std::unique_ptr<Bank>> banks;
  std::unique_ptr<BeatTable> staged;
  std::vector<std::unique_ptr<BeatTable>> tables;
  Bank *submitted = nullptr;
  bool modified = false;
  bool submit(Command cmd) {
    // A table crosses the SPSC queue exactly once. Never replace or reclaim
    // it on a failed push. The consumer only signals its final use.
    std::erase_if(tables, [](auto &p) { return p->retired.load(std::memory_order_acquire); });
    cmd.beats = staged.get();
    if (!enqueue(cmd))
      return false;
    if (staged)
      tables.push_back(std::move(staged));
    return true;
  }
  bool enqueue(Command cmd) {
    const auto &s = cmd.settings;
    // A stalled output can leave a full queue of edits ahead of the stop.
    const unsigned reserveForStop = cmd.playing == 0 && !s.tone ? 0 : 1;
    std::erase_if(banks, [](auto &p) { return p->retired.load(std::memory_order_acquire); });
    if (!submitted || modified || submitted->mask != s.mask) {
      auto next = std::make_unique<Bank>();
      next->mask = s.mask;
      for (int i = 0; i < ShedStemCount; ++i) {
        next->activity[i] = activity[i];
        if (!((s.mask ? s.mask : 1) & (1 << i)))
          continue;
        auto &v = next->voices[i];
        v.audio = s.mask ? stems[i] : master;
        v.engine = shed::makeTimePitch();
        if (!v.audio || !v.engine->prepare(rate, 2, 512))
          return false;
      }
      cmd.bank = next.get();
      banks.push_back(std::move(next));
      if (!commands.push(cmd, reserveForStop)) {
        banks.pop_back();
        return false;
      }
      submitted = cmd.bank;
      modified = false;
      return true;
    }
    return commands.push(cmd, reserveForStop);
  }

  BeatTable *beats = nullptr;
  Bank *current = nullptr, *previous = nullptr;
  int blend = 0;
  void releasePrevious() {
    if (previous)
      previous->retired.store(true, std::memory_order_release);
    previous = nullptr;
    blend = 0;
  }
  void voice(float *l, float *r, int n, int tapSlot, float *tap) {
    const auto &s = config.settings;
    auto mix = [&](Bank *bank, float *a, float *b, int count, int slot) {
      if (!bank->mix(frame + fraction, speed, s.loop ? s.a : 0,
                     s.loop ? s.b - s.a : 0, a, b, count, stemPeaks,
                     config.stems, running, slot, tap))
        failed.store(true, std::memory_order_relaxed);
    };
    mix(current, l, r, n, tapSlot);
    if (previous) {
      float a[512], b[512];
      int count = std::min(blend, n);
      mix(previous, a, b, count, -1);
      for (int i = 0; i < count; ++i) {
        float x = float(fadeSize - blend--) / (fadeSize - 1);
        l[i] = a[i] + x * (l[i] - a[i]);
        r[i] = b[i] + x * (r[i] - b[i]);
      }
      if (!blend)
        releasePrevious();
    }
    if (draining) {
      draining = false;
      for (int i = 0; i < ShedStemCount; ++i)
        running[i] = config.stems[i].live;
    }
  }
  // Mirror the last five milliseconds of rendered audio at the splice. Never
  // pull input beyond B, even when it contains an unrelated transient.
  void transition(bool wrap = false) {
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
    releasePrevious();
    if (current && !wrap) current->reset();
  }
  void apply(Command cmd) {
    if (cmd.frame >= 0 || cmd.playing >= 0)
      serial = cmd.serial;
    const auto &s = cmd.settings;
    auto &old = config.settings;
    bool start = cmd.playing == 1;
    bool restart = start && cmd.frame >= 0;
    bool changed = s.speed != old.speed;
    bool jump = cmd.frame >= 0 || (s.loop && (frame < s.a || frame >= s.b));
    const bool boundary = s.loop != old.loop || (s.loop && (s.a != old.a || s.b != old.b));
    bool practiceChanged = s.alternatingStem != old.alternatingStem;
    if (jump || boundary || practiceChanged)
      backingPass = false;
    if (jump || boundary || practiceChanged || cmd.playing >= 0 || cmd.bank ||
        s.targetStem != old.targetStem || s.holdBeats != old.holdBeats ||
        (s.targetStem && s.voices[s.targetStem - 1].offset != old.voices[s.targetStem - 1].offset)) {
      resetListener();
      fading = 0;
    }
    // Stem Audio Units can change pitch in place. Resetting the whole bank
    // would also splice and re-prime locked drums. The original mix can
    // enter or leave the raw PCM bypass, so keep its transition.
    if (jump || cmd.playing >= 0 || changed || (!s.mask && s.pitch != old.pitch) || boundary)
      transition();
    if (changed || restart || jump || s.passes != old.passes || practiceChanged ||
        (s.alternatingStem && boundary))
      passes = 0;
    if (changed || restart || (old.passes && (!s.passes || (jump && cmd.playing == 0))))
      speed = s.speed;
    if (cmd.frame >= 0) {
      frame = std::min(cmd.frame, length - 1);
      fraction = 0;
    }
    if (s.loop && (frame < s.a || frame >= s.b)) {
      frame = s.a;
      fraction = 0;
    }
    if (cmd.beats) {
      if (beats)
        beats->retired.store(true, std::memory_order_release);
      beats = cmd.beats;
    }
    if (cmd.playing >= 0) {
      playing = start;
      double local = rate * 60 / s.bpm;
      if (beats)
        local = beats->interval(frame, local);
      beatLength = local / speed;
      countdown = start && (restart || !paused) ? std::round(beatLength * s.countIn) : 0;
    }
    if (cmd.playing >= 0)
      paused = !start && cmd.frame < 0;
    if (cmd.bank) {
      releasePrevious();
      previous = current;
      current = cmd.bank;
      if (previous && playing && !restart && countdown <= 0)
        blend = fadeSize;
      else
        releasePrevious();
    } else if (s.mask) {
      for (int i = 0; i < ShedStemCount; ++i)
        if (s.voices[i].offset != old.voices[i].offset) {
          transition();
          break;
        }
    }
    current->configure(s, speed, backingPass,
                       cmd.bank || !playing || restart ? 0 : int(rate * .01));
    for (int i = 0; i < ShedStemCount; ++i) {
      uint64_t live = cmd.stems[i].live, fresh = live & ~running[i];
      for (Bank *bank : {current, previous})
        if (bank)
          bank->voices[i].clear(fresh);
      draining |= (running[i] & ~live) != 0;
      running[i] |= live;
    }
    config = cmd;
  }
  float click(double t) {
    return t < rate * .025 ? float(.28 * sin(t * 2 * M_PI * 1100 / rate) *
                                   exp(-t / (rate * .005)))
                           : 0;
  }
  double pulse(int64_t at) const {
    double regular = rate * 60 / config.settings.bpm;
    return (beats ? beats->interval(at, regular) : regular) / speed;
  }
  bool expectedAt(int64_t position) const {
    const auto &s = config.settings;
    if (!s.targetStem)
      return true;
    int slot = s.targetStem - 1;
    const auto &mask = current->activity[slot];
    return mask && mask->expected(position - s.voices[slot].offset, rate);
  }
  void listen() {
    auto mode = request.load();
    if (mode != applied) {
      applied = mode;
      resetListener();
      fading = 0;
    }
    const auto &s = config.settings;
    if (!(mode & 1) || !playing || !s.loop || countdown > 0 || fading ||
        (s.alternatingStem && !backingPass))
      return;
    auto pass = epoch.load() | 1;
    epoch.store(pass);
    Window w{};
    for (int i = 0; i < 16 && windows.pop(w); ++i) {
      if (w.epoch != pass)
        continue;
      if (listener.observe(w.rms, expectedAt(frame), s.holdBeats * pulse(frame) / rate)) {
        fading = restartFadeSize;
        resetListener();
        ++restarts;
        break;
      }
    }
  }
  void render(float *l, float *r, int remaining, double time) {
    Command cmd{};
    for (int i = 0; i < 256 && commands.pop(cmd); i++)
      apply(cmd);
    const auto &s = config.settings;
    listen();
    const float *blockL = l, *blockR = r;
    const int blockSize = remaining;
    ShedStatus status{};
    status.time = time;
    status.duration = remaining / rate;
    status.from = frame + fraction;
    status.advance = playing && countdown <= 0 ? speed * rate : 0;
    status.end = s.loop ? s.b : length;
    status.back = s.loop ? s.a : -1;
    int source = scopeSource.load(std::memory_order_relaxed);
    int tapSlot = source >= 1 && source <= ShedStemCount && s.mask && current &&
                          current->voices[source - 1].engine
                      ? source - 1 : -1;
    scopeShown.store(tapSlot + 1, std::memory_order_relaxed);
    float tap[512]{};
    while (remaining > 0) {
      int n = std::min(remaining, 512);
      if (fading)
        n = std::min(n, fading);
      bool active = playing && countdown <= 0;
      auto end = s.loop ? s.b : length;
      if (active) {
        n = std::min<double>(
            n, std::max(1., ceil((end - frame - fraction) / speed - 1e-9)));
        // At double speed even a single rest bin can fall between mic
        // observations. Sample the intervening source span at <= 20 ms.
        if (s.targetStem && listener.quiet) {
          int stride = std::max(1, int(rate / (50 * speed)));
          for (int i = 0; i < n; i += stride)
            if (!expectedAt(frame + int64_t(fraction + i * speed)))
              listener.quiet = 0;
        }
        voice(l, r, n, tapSlot, tap);
      } else {
        if (countdown > 0)
          n = std::min<double>(n, countdown);
        std::fill_n(l, n, 0);
        std::fill_n(r, n, 0);
        std::fill_n(tap, n, 0);
      }
      double beat = rate * 60 / s.bpm;
      const auto *grid = active && s.click && beats && !beats->frames.empty()
                             ? &beats->frames : nullptr;
      // One binary search per block handles seeks, loops and table changes.
      size_t next = grid ? std::upper_bound(grid->begin(), grid->end(), frame) -
                               grid->begin() : 0;
      unsigned written = scoped.load(std::memory_order_relaxed);
      float left = 0, right = 0;
      for (int i = 0; i < n; i++) {
        float a = l[i], b = r[i];
        // Store dry history. A second transition during the fade must not
        // feed the previous tail back into itself.
        historyL[historyIndex] = a;
        historyR[historyIndex] = b;
        if (++historyIndex == fadeSize)
          historyIndex = 0;
        if (fade) {
          int j = fadeSize - fade--;
          float x = float(j) / (fadeSize - 1);
          a = std::lerp(tailL[j], a, x);
          b = std::lerp(tailR[j], b, x);
        }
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
        for (int k = 0; k < ShedBandCount; k++)
          for (int j = 0; j < ShedStageCount; j++) {
            a = filters[0][k][j].filter(a, config.eq[k][j]);
            b = filters[1][k][j].filter(b, config.eq[k][j]);
          }
        scope[written++ % ShedScopeSize].store(
            tapSlot < 0 ? (a + b) * .5f : tap[i], std::memory_order_relaxed);
        float cue = 0;
        if (countdown > 0) {
          cue =
              click(fmod(ceil(countdown / beatLength) * beatLength - countdown,
                         beatLength));
          --countdown;
        } else if (grid) {
          const double pos = frame + fraction + i * speed;
          while (next < grid->size() && (*grid)[next] <= pos)
            ++next;
          if (next && beats->sounds[next - 1])
            cue = click((pos - (*grid)[next - 1]) / speed);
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
        auto limit = [](float x) {
          return std::isfinite(x) ? std::clamp(x, -1.f, 1.f) : 0.f;
        };
        float gain = fading ? float(fading - i - 1) / (restartFadeSize - 1) : 1;
        l[i] = gain * limit(a + cue);
        r[i] = gain * limit(b + cue);
        left = std::max(left, fabsf(l[i]));
        right = std::max(right, fabsf(r[i]));
      }
      scoped.store(written, std::memory_order_release);
      outputPeaks[0].raise(left);
      outputPeaks[1].raise(right);
      if (active) {
        double delta = fraction + n * speed;
        auto whole = int64_t(floor(delta + 1e-9));
        frame += whole;
        fraction = std::max(0., delta - whole);
        if (frame >= end) {
          if (s.loop) {
            // The stretcher sees a periodic source, so wraps need no
            // additional pre-roll, even in a large multi-wrap pull.
            transition(true);
            frame = s.a + (frame - end);
            resetListener();
            if (!fading) {
              ++wraps;
              if (s.alternatingStem) {
                // The splice already fades between passes. Keep every stretcher running.
                backingPass = !backingPass;
                current->setGains(s, backingPass, 0);
              }
              // Listen and play at the same speed before the next trainer step.
              if (!backingPass && s.passes > 0 && ++passes >= s.passes) {
                passes = 0;
                if (speed < s.target)
                  speed = std::min(s.target, speed + s.step);
                current->configure(s, speed, backingPass, int(rate * .01));
              }
            }
          } else {
            playing = false;
            frame = 0;
            fraction = 0;
            releasePrevious();
            current->reset();
          }
        }
      }
      if (fading) {
        fading -= n;
        if (!fading) beginRestart();
      }
      l += n;
      r += n;
      remaining -= n;
    }
    if (tapping.load(std::memory_order_relaxed))
      played.write(blockL, blockR, blockSize, rate, time);
    status.frame = frame;
    status.speed = speed;
    status.count = countdown > 0 ? int(ceil(countdown / beatLength)) : 0;
    status.playing = playing;
    status.wraps = wraps;
    status.backingPass = backingPass;
    status.restarts = restarts;
    status.armed = listener.attacks >= 2;
    status.signalPresent = listener.signalPresent();
    status.serial = serial;
    statuses.push(status);
  }
  void beginRestart() {
    releasePrevious();
    current->reset();
    fade = 0;
    frame = config.settings.a;
    fraction = 0;
    beatLength = std::max(1., std::round(pulse(frame)));
    countdown = beatLength * config.settings.restartBeats;
  }
};

AudioTransportGraph *shedCreate(double rate, const float *l, const float *r,
                                int64_t frames) {
  if (!l || !r || frames < 1 || !(rate >= 8000 && rate <= 384000))
    return nullptr;
  return new AudioTransportGraph(rate, l, r, frames);
}
bool shedStage(AudioTransportGraph *g, int slot, const float *l, const float *r, int64_t n) {
  if (slot < 0 || slot >= ShedStemCount || n != g->length || !l || !r)
    return false;
  g->stems[slot] = std::make_shared<Stereo>(l, r, n);
  g->activity[slot] = std::make_shared<shed::Activity>(l, r, n, g->rate);
  g->modified = true;
  return true;
}
void shedUnstage(AudioTransportGraph *g, int slot) {
  if (slot < 0 || slot >= ShedStemCount)
    return;
  g->stems[slot].reset();
  g->activity[slot].reset();
  g->modified = true;
}
bool shedStageBeats(AudioTransportGraph *g, const int64_t *frames, const bool *sounds,
                    int64_t count) {
  if (count < 0 || count > g->length || (count && !frames))
    return false;
  for (int64_t i = 0; i < count; ++i)
    if (frames[i] < 0 || frames[i] >= g->length || (i && frames[i] <= frames[i - 1]))
      return false;
  auto table = std::make_unique<BeatTable>();
  if (count)
    table->frames.assign(frames, frames + count);
  table->sounds.assign(size_t(count), 1);
  if (sounds)
    std::copy_n(sounds, count, table->sounds.begin());
  g->staged = std::move(table);
  return true;
}
void shedListen(AudioTransportGraph *g, bool enabled) {
  g->request.store((g->request.load() & ~uint64_t(1)) + 2 + enabled);
}
#if __has_attribute(nonblocking)
__attribute__((nonblocking))
#endif
void shedInput(AudioTransportGraph *g, const float *l, const float *r,
               int n, double rate, double time) {
  if (!l || !r || !(rate >= 8000 && rate <= 384000))
    return;
  if (g->tapping.load(std::memory_order_relaxed)) {
    float mono[512];
    for (int from = 0; from < n; from += 512) {
      int count = std::min(n - from, 512);
      for (int i = 0; i < count; ++i)
        mono[i] = (l[from + i] + r[from + i]) / 2;
      g->heard.write(mono, mono, count, rate, time > 0 ? time + from / rate : 0);
    }
  }
  const int width = int(std::round(rate / 50));
  for (int i = 0; i < n; ++i) {
    g->levelEnergy += double(l[i]) * l[i] + double(r[i]) * r[i];
    if (++g->levelSamples >= width) {
      g->levels.push({float(std::sqrt(g->levelEnergy / (2 * width))),
                      time > 0 ? int64_t((time + i / rate) * 50) : -1});
      g->levelSamples = 0;
      g->levelEnergy = 0;
    }
  }
  auto pass = g->epoch.load();
  if (!(pass & 1))
    return;
  if (pass != g->inputEpoch) {
    g->inputEpoch = pass;
    g->samples = 0;
    g->energy = 0;
  }
  for (int i = 0; i < n; ++i) {
    g->energy += double(l[i]) * l[i] + double(r[i]) * r[i];
    if (++g->samples == width) {
      float rms = float(std::sqrt(g->energy / (2 * width)));
      g->windows.push({pass, rms});
      g->samples = 0;
      g->energy = 0;
    }
  }
}
void shedTap(AudioTransportGraph *g, bool enabled) { g->tapping.store(enabled); }
bool shedInputSlice(AudioTransportGraph *g, ShedSlice *slice) {
  return g->heard.slices.pop(*slice);
}
bool shedOutputSlice(AudioTransportGraph *g, ShedSlice *slice) {
  return g->played.slices.pop(*slice);
}
int shedInputLevels(AudioTransportGraph *g, ShedLevel *levels, int capacity) {
  int count = 0;
  while (count < capacity && g->levels.pop(levels[count]))
    ++count;
  return count;
}
bool shedFailed(AudioTransportGraph *g) { return g->failed.exchange(false); }
void shedDestroy(AudioTransportGraph *g) { delete g; }
bool shedSend(AudioTransportGraph *g, ShedSettings s, int64_t frame,
              int playing) {
  if (!(s.speed >= .25 && s.speed <= 2 && s.bpm >= 20 && s.bpm <= 400 &&
        fabs(s.pitch) <= 12.51))
    return false;
  if (s.loop && (s.a < 0 || s.b > g->length || s.b <= s.a ||
                 s.b - s.a < std::ceil(g->rate / 20)))
    return false;
  if (s.targetStem < 0 || s.targetStem > ShedStemCount || s.restartBeats < 0 ||
      s.restartBeats > 4 || !(s.holdBeats >= 0 && s.holdBeats <= 4))
    return false;
  if (s.mask < 0 || s.mask >= (1 << ShedStemCount))
    return false;
  if (s.alternatingStem) {
    if (!s.loop || s.alternatingStem < 1 || s.alternatingStem > ShedStemCount)
      return false;
    int target = 1 << (s.alternatingStem - 1);
    if (!(s.mask & target) || !(s.mask & ~target))
      return false;
  }
  for (auto &v : s.voices)
    if (!(fabs(v.pitch) <= 24.51 && v.gain >= 0 && v.gain <= 4 &&
          v.offset >= -g->length && v.offset <= g->length))
      return false;
  Command c{nullptr, s, frame, playing, {}};
  for (int i = 0; i < ShedBandCount; i++)
    for (int j = 0; j < ShedStageCount; j++)
      c.eq[i][j] = Coefficients::of(s.bands[i], g->rate, j);
  for (int stem = 0; stem < ShedStemCount; ++stem) {
    auto &e = c.stems[stem];
    for (int k = 0; k < ShedSections; ++k) {
      e.k[k] = Coefficients::of(s.stemBands[stem][k / ShedStageCount], g->rate,
                                k % ShedStageCount);
      if (!e.k[k].passes())
        e.live |= uint64_t(1) << k;
    }
  }
  const bool moves = frame >= 0 || playing >= 0;
  c.serial = g->sent + moves;
  if (!g->submit(c))
    return false;
  g->sent = c.serial;
  return true;
}
uint64_t shedSerial(const AudioTransportGraph *g) { return g->sent; }
bool shedPoll(AudioTransportGraph *g, ShedStatus *status) {
  return g->statuses.pop(*status);
}
void shedMeters(AudioTransportGraph *g, float stems[ShedStemCount], float output[2]) {
  for (int i = 0; i < ShedStemCount; ++i)
    stems[i] = g->stemPeaks[i].take();
  for (int i = 0; i < 2; ++i)
    output[i] = g->outputPeaks[i].take();
}
void shedScopeSource(AudioTransportGraph *g, int source) {
  g->scopeSource.store(std::clamp(source, 0, int(ShedStemCount)), std::memory_order_relaxed);
}
int shedScope(const AudioTransportGraph *g, float *samples, int count) {
  count = std::clamp(count, 0, int(ShedScopeSize));
  unsigned end = g->scoped.load(std::memory_order_acquire);
  for (int i = 0; i < count; ++i)
    samples[i] = g->scope[(end - count + i) % ShedScopeSize].load(
        std::memory_order_relaxed);
  return g->scopeShown.load(std::memory_order_relaxed);
}
void shedEqResponse(double rate, const ShedBand *bands, int bandCount,
                    const double *hz, float *db, int count) {
  Coefficients filters[ShedBandCount * ShedStageCount];
  bandCount = std::clamp(bandCount, 0, int(ShedBandCount));
  for (int k = 0; k < bandCount * ShedStageCount; ++k)
    filters[k] = Coefficients::of(bands[k / ShedStageCount], rate, k % ShedStageCount);
  for (int i = 0; i < count; ++i) {
    double w = 2 * M_PI * std::min(hz[i], rate / 2) / rate, total = 0;
    for (int n = 0; n < bandCount * ShedStageCount; ++n) {
      auto &k = filters[n];
      auto power = [w](double a, double b, double c) {
        double re = a + b * cos(w) + c * cos(2 * w),
               im = b * sin(w) + c * sin(2 * w);
        return re * re + im * im;
      };
      // Floor a cut's zero so the curve stays finite.
      total += 10 * log10(std::max(1e-12, power(k.b0, k.b1, k.b2)) /
                          power(1, k.a1, k.a2));
    }
    db[i] = float(total);
  }
}
#if __has_attribute(nonblocking)
__attribute__((nonblocking))
#endif
void shedRender(AudioTransportGraph *g, float *l, float *r, int count) {
  g->render(l, r, count, 0);
}
#if __has_attribute(nonblocking)
__attribute__((nonblocking))
#endif
void shedRenderAt(AudioTransportGraph *g, float *l, float *r, int count, double time) {
  g->render(l, r, count, time);
}
