#include "../../Sources/ShedDSP/Practice.hpp"
#include <algorithm>

namespace {
constexpr int hz = 48000, tick = hz / 50, length = 4 * hz;
float mix[length], part[length], mic[882], out[length], other[length];

struct Trial {
  AudioTransportGraph *graph;
  ShedSettings s{};
  ShedStatus status{};
  double clock = 1;
  // The song in the input, and whether the room is known.
  float song = 0;
  bool loud = true, learned = true;
  Trial() {
    std::fill_n(mix, length, .25f);
    graph = shedCreate(hz, mix, mix, length);
    assert(graph);
    shedTap(graph, true);
    s.speed = 1;
    s.loop = true;
    s.a = 4800;
    s.b = length;
    s.bpm = 120;
    s.holdBeats = 1.5;
    s.restartBeats = 2;
  }
  ~Trial() {
    assert(!shedFailed(graph));
    shedDestroy(graph);
  }
  void render(int n) {
    assert(n <= length);
#ifndef RTSAN
    watching = true;
#endif
    shedRenderAt(graph, out, other, n, clock);
#ifndef RTSAN
    watching = false;
#endif
    clock += double(n) / hz;
    assert(shedPoll(graph, &status));
  }
  void start(bool enabled = true) {
    shedListen(graph, enabled);
    assert(shedSend(graph, s, s.a, 1));
    render(tick);
  }
  void input(float level) {
    std::fill_n(mic, 882, level);
#ifndef RTSAN
    watching = true;
#endif
    shedInput(graph, mic, mic, 127, 44100, clock);
    shedInput(graph, mic + 127, mic + 127, 755, 44100, clock + 127 / 44100.);
#ifndef RTSAN
    watching = false;
#endif
    ShedLevel heard;
    while (shedInputLevels(graph, &heard, 1))
      shedHear(graph, {heard, std::sqrt(std::max(0.f, heard.level * heard.level - song * song)),
                       song, loud, learned});
  }
  void play(float level, int windows = 1) {
    while (windows--) {
      input(level);
      render(tick);
    }
  }
  // The player or what is left of the song, on top of the song.
  void over(float level, int windows = 1) { play(std::hypot(song, level), windows); }
  void phrase() {
    play(.2f, 5);
    play(0, 3);
    assert(!status.armed);
    play(.2f);
    assert(status.armed && status.signalPresent);
  }
};

void practice() {
  // Anti-phase, fractional final bin and both edges of an exact 20 ms rest.
  std::fill_n(mix, tick * 2 + 1, .1f);
  std::fill_n(part, tick * 2 + 1, -.1f);
  std::fill_n(mix + tick, tick, 0.f);
  std::fill_n(part + tick, tick, 0.f);
  shed::Activity mask(mix, part, tick * 2 + 1, hz);
  assert(mask.rms.size() == 3 && mask.expected(tick - 1, hz));
  assert(!mask.expected(tick, hz) && !mask.expected(2 * tick - 1, hz));
  assert(mask.expected(2 * tick, hz) && !mask.expected(-1, hz));
  assert(!mask.expected(2 * tick + 1, hz));

  for (int scenario = 0; scenario < 5; ++scenario) {
    Trial t;
    if (scenario == 1) t.s.loop = false;
    t.start(scenario != 0);
    if (scenario < 2) {
      t.play(.2f, 5);
      t.play(0, 3);
    }
    if (scenario != 2)
      t.play(.2f, 12);
    if (scenario == 4) { // One retrigger inside the refractory period.
      t.start();
      t.play(.2f);
      t.play(0);
      t.play(.2f);
    }
    t.play(0, 70);
    assert(!t.status.armed && !t.status.restarts);
  }
  for (int linear = 0; linear <= 1; ++linear) {
    Trial t;
    t.start();
    t.phrase();
    if (linear) {
      for (int k = 19; k >= 0; --k) t.play(.01f * k);
    } else {
      for (float level = .18f; level > .0001f; level *= .9f)
        t.play(level);
    }
    t.play(0, 65);
    assert(t.status.armed && !t.status.signalPresent && !t.status.restarts);
    t.play(.18f, 4);
    t.play(0, 38);
    assert(t.status.restarts == 1);
  }
  {
    Trial t;
    t.s.b = t.s.a + 12 * tick;
    t.start();
    t.phrase();
    t.play(0, 2);
    assert(t.status.wraps == 1 && !t.status.armed);
    t.play(0, 60);
    assert(t.status.restarts == 0);
  }
  {
    Trial t;
    t.start();
    t.phrase();
    t.play(0, 37);
    t.input(0);
    assert(shedSend(t.graph, t.s, t.s.a, -1));
    t.render(tick);
    assert(!t.status.armed && !t.status.restarts);
    t.phrase();
    shedListen(t.graph, false);
    t.play(0, 50);
    assert(!t.status.armed && !t.status.restarts);
  }
  {
    // A muted bass has a noisy rest from tick 30 through 99 relative
    // to A. The audible stem stays active. Hold must start over at 100.
    Trial t;
    std::fill_n(part, length, .2f);
    std::fill_n(part + 30 * tick, 70 * tick, .015f);
    assert(shedStage(t.graph, 0, mix, mix, length));
    assert(shedStage(t.graph, 1, part, part, length));
    t.s.mask = 3;
    t.s.voices[0].gain = 1;
    t.s.voices[1].offset = t.s.a;
    t.s.targetStem = 2;
    t.start();
    t.phrase();
    t.play(0, 90 + 37);
    assert(!t.status.restarts && t.status.armed);
    t.play(0);
    assert(t.status.restarts == 1);
  }
  for (int fast = 0; fast <= 1; ++fast) {
    Trial t;
    t.s.speed = fast ? 2 : .5;
    t.s.restartBeats = 3;
    int64_t grid[] = {4800, 19200, 48000, 76800};
    assert(shedStageBeats(t.graph, grid, nullptr, 4));
    t.start();
    t.phrase();
    t.play(0, (fast ? 23 : 60) - 1);
    assert(!t.status.restarts);
    t.play(0);
    assert(t.status.restarts == 1);
    t.render(3 * tick);
    assert(t.status.frame == t.s.a && t.status.count == 3);
    int beat = fast ? 7200 : 28800;
    t.render(3 * beat);
    assert(t.status.count == 0 && t.status.frame == t.s.a);
    for (int i = 0; i < 3; ++i)
      assert(out[i * beat + 1] > .01f);
  }
  for (int scenario = 0; scenario < 5; ++scenario) {
    // Speakers. The song never stops, and leaves a little when taken out.
    Trial t;
    t.song = .2f;
    t.learned = scenario != 1;
    t.start();
    t.over(0, 10);
    // Traces of drums are not notes. Neither is anything softer than the song.
    for (int i = 0; i < 4; ++i) {
      t.over(scenario == 2 ? .12f : .3f, 5);
      t.over(.02f, 5);
    }
    assert(t.status.armed == (scenario != 2) && !t.status.restarts);
    if (scenario == 3) { // Still there, only softer.
      t.over(.09f, 60);
      assert(t.status.signalPresent && !t.status.restarts);
    } else if (scenario == 4) { // Short traces only slow it down.
      for (int i = 0; i < 6; ++i) {
        t.over(.02f, 8);
        t.over(.1f, 2);
      }
      assert(t.status.restarts == 1);
    } else {
      t.over(.02f, 60);
      assert(t.status.restarts == (scenario == 0));
    }
  }
  for (int loud = 0; loud <= 1; ++loud) {
    // Headphones, before the room is known. A silent input shows that the song
    // is not in it, unless the song is just soft.
    Trial t;
    t.learned = false;
    t.start();
    t.phrase();
    t.loud = loud;
    t.play(0, 39);
    assert(t.status.restarts == loud);
  }
  double sum = 0, sum2 = 0;
  for (int i = 0; i < 10; ++i) {
    Trial t;
    t.s.b = t.s.a + (i == 0 ? 49 : 150) * tick;
    t.s.passes = 1;
    t.s.target = 2;
    t.s.step = .1;
    t.start();
    t.phrase();
    t.play(0, 37);
    assert(!t.status.restarts);
    t.input(0);
    // Trigger at sample zero of this pull. Split the fade at different
    // buffer boundaries, then locate the first nonzero click sample.
    int split = 64 + 317 * i;
    constexpr int fade = 3840;
    t.render(split);
    assert(t.status.restarts == 1 && !t.status.armed);
    for (int j = 0; j < split; ++j)
      assert(std::abs(out[j] - .25 * (1. - double(j) / (fade - 1))) < 1e-6);
    t.render(fade - split + 32);
    int j = 0;
    for (; j < fade - split; ++j)
      assert(std::abs(out[j] - .25 * (1. - double(j + split) / (fade - 1))) < 1e-6);
    while (j < fade - split + 32 && out[j] == 0) ++j;
    assert(j + split == fade + 1);
    double ms = (j + split) * 1000. / hz;
    sum += ms;
    sum2 += ms * ms;
    assert(t.status.count == 2 && t.status.frame == t.s.a);
    t.input(.2f);
    t.render(48000 - 32);
    assert(out[24000 - 32 + 1] > .01f);
    assert(!t.status.count && !t.status.wraps && t.status.speed == 1);
    t.render(1);
    assert(out[0] == .25f && t.status.frame == t.s.a + 1);
    t.play(0, 65);
    assert(!t.status.armed && t.status.restarts == 1);
  }
  std::printf("Trigger to first click sample n=10 %.6f ± %.6f ms\n",
              sum / 10, std::sqrt(std::max(0., sum2 - sum * sum / 10) / 9));
}
}
