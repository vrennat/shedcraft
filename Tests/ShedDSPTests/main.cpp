#include "ShedDSP.h"
#include <cassert>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <new>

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

int main() {
  constexpr int rate = 48000;
  static float signal[rate], left[512], right[512];
  for (int i = 0; i < rate; i++)
    signal[i] = .25f * std::sin(2 * M_PI * 440 * i / rate);
  auto graph = shedCreate(rate, signal, signal, rate);
  assert(graph);
  ShedSettings s{};
  s.speed = .5;
  s.pitch = 7;
  s.loop = true;
  s.b = rate;
  s.bpm = 120;
  s.eq[1] = 3;
#ifndef RTSAN
  watching = true;
  ::operator delete(::operator new(100));
  watching = false;
  assert(allocations == 1 && deletions == 1);
  allocations = deletions = 0;
#endif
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
  std::printf("DSP CPU n=5 %.3f ± %.3f %%\n", total / 5,
              std::sqrt((sumSquares - total * total / 5) / 4));
  for (int i = 0; i < 50; i++) {
    s.speed = .25 + .25 * (i % 8);
    s.pitch = (i % 25) - 12;
    assert(shedSend(graph, s, i * 500, 1));
#ifndef RTSAN
    watching = true;
#endif
    shedRender(graph, left, right, 512);
#ifndef RTSAN
    watching = false;
#endif
  }
  shedDestroy(graph);
#ifndef RTSAN
  std::printf("operator new %d, delete %d\n", allocations, deletions);
  assert(allocations == 0 && deletions == 0);
#endif
}
