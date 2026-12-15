#include "ShedDSP.h"
#include <cassert>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <ctime>
#include <new>
#include <initializer_list>

#ifndef RTSAN
static bool watching = false;
static int allocations = 0, deletions = 0;
void *operator new(std::size_t n) {
  if (watching)
    ++allocations;
  if (auto p = std::malloc(n))
    return p;
  throw std::bad_alloc();
}
void operator delete(void *p) noexcept {
  if (watching)
    ++deletions;
  std::free(p);
}
void operator delete(void *p, std::size_t) noexcept { ::operator delete(p); }
#endif

#include "Practice.hpp"
int main() {
  constexpr int rate = 48000;
  static float signal[rate], left[512], right[512];
  for (int i = 0; i < rate; i++)
    signal[i] = .25f * std::sin(2 * M_PI * 440 * i / rate);
  auto graph = shedCreate(rate, signal, signal, rate);
  assert(graph);
  ShedSettings s{};
  s.speed = .5;
  s.loop = true;
  s.b = rate;
  s.bpm = 120;
  s.bands[1] = {ShedBandBell, 250, 3, 1};
#ifndef RTSAN
  watching = true;
  ::operator delete(::operator new(100));
  watching = false;
  assert(allocations == 1 && deletions == 1);
  allocations = deletions = 0;
#endif
  practice();
  for (int i = 0; i < ShedStemCount; ++i) {
    assert(shedStage(graph, i, signal, signal, rate));
    s.voices[i] = {i ? -3.0 : 0.0, .25f, 0};
    s.stemBands[i][i] = {ShedBandBell, 500.f * (i + 1), 4, 1};
  }
  s.mask = (1 << ShedStemCount) - 1;
  s.targetStem = ShedStemCount;
  s.click = true;
  int64_t beats[] = {0, 10000, 28000, 41000};
  assert(shedStageBeats(graph, beats, 4));
  s.pitch = -3;
  for (int engine : {ShedSignalsmith, ShedBungee}) {
    s.engine = engine;
    double total = 0, sumSquares = 0;
    for (int trial = 0; trial < 5; trial++) {
      assert(shedSend(graph, s, 0, 1));
      auto begin = std::clock();
      for (int i = 0; i < 938; i++) {
#ifndef RTSAN
        watching = true;
#endif
        shedRender(graph, left, right, 512);
#ifndef RTSAN
        watching = false;
#endif
        ShedStatus status;
        assert(shedPoll(graph, &status));
        assert(std::isfinite(left[511]) && status.frame >= 0 &&
               status.frame < rate);
      }
      double cpu =
          100. * (std::clock() - begin) * rate / CLOCKS_PER_SEC / (938 * 512);
      total += cpu;
      sumSquares += cpu * cpu;
    }
    std::printf("%s six-stem CPU n=5 %.3f ± %.3f %%\n", engine == ShedBungee ? "Bungee" : "Signalsmith", total / 5,
                std::sqrt((sumSquares - total * total / 5) / 4));
  }
  assert(!shedFailed(graph));
  for (int i = 0; i < 50; i++) {
    s.speed = .25 + .25 * (i % 8);
    beats[1] = 10000 + i;
    assert(shedStageBeats(graph, beats, 4));
    s.pitch = (i % 25) - 12;
    s.engine = i % 2 ? ShedSignalsmith : ShedBungee;
    s.voices[1].pitch = s.pitch + 12.5;
    s.stemBands[i % ShedStemCount][5] = i % 3 ? ShedBand{ShedBandLowCut, 100, 0, .7f, 4} : ShedBand{};
    shedScopeSource(graph, i % (ShedStemCount + 1));
    assert(shedSend(graph, s, i % 3 ? -1 : i * 500, -1));
#ifndef RTSAN
    watching = true;
#endif
    shedRender(graph, left, right, 512);
#ifndef RTSAN
    watching = false;
#endif
  }
  assert(!shedFailed(graph));
  shedDestroy(graph);
#ifndef RTSAN
  std::printf("operator new %d, delete %d\n", allocations, deletions);
  assert(allocations == 0 && deletions == 0);
#endif
}
