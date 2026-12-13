#include "ShedDSP.h"
#include "TimeStretcher.hpp"
#include <algorithm>
#include <cassert>
#include <cstdio>

namespace {
int primes = 0;
struct Probe : shed::TimeStretcher {
  bool prime = true;
  bool prepare(double, int, int) override { return true; }
  void setSpeedAndPitch(double, double, bool) override {}
  int latencyFrames() const override { return 0; }
  void reset() override { prime = true; }
  bool process(shed::Source source, double frame, float **out, int n) override {
    if (prime) ++primes;
    prime = false;
    for (int c = 0; c < 2; ++c)
      std::fill_n(out[c], n, 0.f);
    return true;
  }
};
}
std::unique_ptr<shed::TimeStretcher> shed::makeEngine(int) {
  return std::make_unique<Probe>();
}
int main() {
  float left[4800]{}, right[4800]{};
  auto g = shedCreate(48000, left, right, 4800);
  ShedSettings s{};
  s.bpm = 120;
  s.speed = 2;
  s.loop = true;
  s.b = 2400;
  assert(shedSend(g, s, 0, 1));
  shedRender(g, left, right, 4800);
  ShedStatus state{};
  assert(shedPoll(g, &state) && state.wraps == 4);
  shedDestroy(g);
  std::printf("Pre-rolls in four wraps: %d\n", primes);
  return primes != 1;
}
