#pragma once
#include <stdbool.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
bool shedStretch(bool apple, double rate, double speed, double pitch,
                 const float *left, const float *right, int64_t frames,
                 float *outL, float *outR, int64_t outputFrames);
#ifdef __cplusplus
}
#endif
