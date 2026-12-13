#pragma once
#include <stdbool.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
enum { ShedSignalsmith, ShedApple, ShedBungee };
bool shedStretch(int engine, double rate, double speed, double pitch,
                 const float *left, const float *right, int64_t frames,
                 float *outL, float *outR, int64_t outputFrames);

typedef struct AudioTransportGraph AudioTransportGraph;
typedef struct {
  double speed, pitch, bpm, step, target;
  int64_t a, b, grid;
  int passes, mode, countIn;
  float eq[5];
  bool loop, click, tone;
} ShedSettings;
typedef struct {
  int64_t frame;
  double speed;
  int count;
  bool playing;
  uint64_t wraps;
} ShedStatus;
AudioTransportGraph *shedCreate(double rate, const float *l, const float *r,
                                int64_t frames);
void shedDestroy(AudioTransportGraph *);
// -1 leaves frame or playing unchanged. Settings are copied.
bool shedSend(AudioTransportGraph *, ShedSettings, int64_t frame, int playing);
bool shedPoll(AudioTransportGraph *, ShedStatus *);
void shedRender(AudioTransportGraph *, float *, float *, int frames);
double shedTuning(const float *, int64_t frames, double rate);
#ifdef __cplusplus
}
#endif
