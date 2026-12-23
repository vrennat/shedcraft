#pragma once
#include <stdbool.h>
#include <stdint.h>
#ifdef __OBJC__
@class AVAudioSinkNode, AVAudioSourceNode, AVAudioFormat;
#endif
#ifdef __cplusplus
extern "C" {
#endif
typedef struct AudioTransportGraph AudioTransportGraph;
enum {
  ShedBandOff,
  ShedBandBell,
  ShedBandLowShelf,
  ShedBandHighShelf,
  ShedBandLowCut,
  ShedBandHighCut,
  ShedBandNotch
};
enum { ShedStemCount = 10 };
// A cut can stack up to four second-order sections.
enum { ShedBandCount = 16, ShedStageCount = 4 };
typedef struct {
  int kind;
  float frequency, gain, q;
  int stages; // cuts only: 12 dB per octave each
} ShedBand;
typedef struct {
  double pitch;
  float gain;
  int64_t offset;
} ShedVoice;
typedef struct {
  int mask;
  ShedVoice voices[ShedStemCount];
  double speed, pitch, bpm, step, target;
  int64_t a, b, grid;
  int passes, mode, countIn;
  ShedBand bands[16]; // indexed by the band's stable slot
  // Each stem's own bands, applied before the stems are summed. Ignored while
  // the original recording plays.
  ShedBand stemBands[ShedStemCount][16];
  bool loop, click, tone;
  int targetStem; // 0 for whole loop, otherwise slot + 1
  double holdBeats;
  int restartBeats;
  int alternatingStem; // 0 off, otherwise listen to slot + 1 then play against the rest
} ShedSettings;
typedef struct {
  int64_t frame;
  double speed;
  int count;
  bool playing;
  uint64_t wraps, restarts;
  bool armed, signalPresent, backingPass;
  // The block this status closes, so a reader can place the playhead between
  // blocks: it starts at source position `from` at host time `time` (seconds,
  // 0 when unknown) and lasts `duration` seconds, moving `advance` source
  // frames per second. Past `end` it continues at `back`, or stops if -1.
  double time, duration, from, advance;
  int64_t end, back;
  // How many seeks, plays and pauses the block includes, see shedSerial.
  uint64_t serial;
} ShedStatus;
AudioTransportGraph *shedCreate(double rate, const float *l, const float *r,
                                int64_t frames);
#ifdef __OBJC__
AVAudioSinkNode *shedSinkNode(AudioTransportGraph *, double inputRate)
    __attribute__((ns_returns_retained));
AVAudioSourceNode *shedSourceNode(AudioTransportGraph *, AVAudioFormat *)
    __attribute__((ns_returns_retained));
#endif
// Stage a copy on the producer thread. The next send publishes all changes.
bool shedStage(AudioTransportGraph *, int slot, const float *l, const float *r, int64_t n);
// Drop a producer-side slot. Banks already playing retain their own references.
void shedUnstage(AudioTransportGraph *, int slot);
// On the producer, stage strictly increasing source positions for the next
// successful send. An empty table restores the constant tempo fallback. The
// metronome is silent on beats marked false. Null sounds them all.
bool shedStageBeats(AudioTransportGraph *, const int64_t *frames, const bool *sounds,
                    int64_t count);
// Stop the input producer before disabling or destroying the graph.
void shedListen(AudioTransportGraph *, bool enabled);
// The input's RMS level over 20 ms, the slice it ended in, or -1 when the host
// time is unknown, and the pass over the loop it belongs to.
typedef struct {
  float level;
  int64_t slice;
  uint64_t pass;
} ShedLevel;
// Take the levels since the last call, oldest first. One consumer thread.
// About 20 seconds are kept.
int shedInputLevels(AudioTransportGraph *, ShedLevel *levels, int capacity);
// What is known about a level.
typedef struct {
  ShedLevel level;
  // The level without the song, and the song's own over about 0.2 seconds.
  float rest, song;
  // The app plays about as loud as it did lately.
  bool loud;
  // Enough of the song was heard to trust `rest` and `song`.
  bool learned;
} ShedHeard;
// Hand a level back to the loop restart, on the same thread and in the same order.
void shedHear(AudioTransportGraph *, ShedHeard heard);
// `time` is the host time of the first sample in seconds, 0 when unknown.
void shedInput(AudioTransportGraph *, const float *left, const float *right,
               int frames, double inputRate, double time);
// 20 ms of sound at 12 kHz. Slice n starts n * 20 ms into host time, so the
// input and the output line up even when their clocks or rates differ. A
// skipped index is a gap. The input is mono, in the first channel.
enum { ShedSliceRate = 12000, ShedSliceSize = 240 };
typedef struct {
  int64_t index;
  float samples[2][ShedSliceSize];
} ShedSlice;
// Start or stop taking slices. In memory only, about 5 seconds of each.
void shedTap(AudioTransportGraph *, bool enabled);
// One consumer thread, oldest first.
bool shedInputSlice(AudioTransportGraph *, ShedSlice *);
bool shedOutputSlice(AudioTransportGraph *, ShedSlice *);
bool shedFailed(AudioTransportGraph *);
void shedDestroy(AudioTransportGraph *);
// -1 leaves frame or playing unchanged. Settings are copied.
bool shedSend(AudioTransportGraph *, ShedSettings, int64_t frame, int playing);
bool shedPoll(AudioTransportGraph *, ShedStatus *);
// On the producer, the sends that carried a seek, play or pause. A status with
// an older serial describes audio from before the latest one.
uint64_t shedSerial(const AudioTransportGraph *);
// Linear peaks since the previous call. Stems are after their equalizers and
// faders, the output is what reaches the device.
void shedMeters(AudioTransportGraph *, float stems[ShedStemCount], float output[2]);
enum { ShedScopeSize = 4096 };
// What shedScope reads: 0 for the output after the equalizer, without click or
// tone, or a stem's slot + 1 for that stem after its own equalizer and before
// its fader. A stem that is not playing leaves the output in its place.
void shedScopeSource(AudioTransportGraph *, int source);
// The newest mono samples, oldest first. Returns the source of the newest
// block. For display only: a block being written may be torn.
int shedScope(const AudioTransportGraph *, float *samples, int count);
// Combined gain in decibels of the equalizer bands at each frequency.
void shedEqResponse(double rate, const ShedBand *bands, int bandCount,
                    const double *hz, float *db, int count);
void shedRender(AudioTransportGraph *, float *, float *, int frames);
// The same, for a block whose first sample plays at host time `time`.
void shedRenderAt(AudioTransportGraph *, float *, float *, int frames, double time);
// Offline only. The caller supplies a beat of stereo audio and two 12-bin
// outputs, ordered C through B. The bank is reused for the whole recording.
typedef struct ShedChroma ShedChroma;
ShedChroma *shedChromaCreate(double rate, double tuningCents);
void shedChromaRead(const ShedChroma *, const float *left, const float *right,
                    int64_t frames, float *chroma, float *bass);
void shedChromaDestroy(ShedChroma *);
double shedTuning(const float *, const float *, int64_t frames, double rate);
#ifdef __cplusplus
}
#endif
