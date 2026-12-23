# M4 verification · 2026-12-14

Apple M4 Pro, arm64, macOS 27.2 (26B123), Xcode 27.0 (27A266a),
Swift 6.4. All inputs below were synthetic. No microphone was opened.

## PR-01 measurements

| Measurement | n | Mean | Sample SD |
|---|---:|---:|---:|
| Trigger to first nonzero count-in sample | 10 | 80.020833 ms | 0 ms |
| Fade duration | 10 | 80.000 ms | 0 ms |
| Silence required at 120 BPM, 1×, 1.5 beats | 10 | 760 ms | 0 ms |

Each trial created a fresh graph. The input was 44.1 kHz, split into
127 and 755 frame callbacks per 20 ms observation. The output was 48 kHz.
After two attacks the detector waited 38 quiet observations (750 ms
rounded up to a full window). The timer starts at the render sample where
the detector triggers. The test varies the first output pull from 64 to
2,917 frames in steps of 317, verifies every fade sample on a constant
signal, then finds the first nonzero click sample. All ten offsets were
3,841 frames. The sine starts at zero after exactly 3,840 fade frames.
The second click followed 24,000 frames later. Playback returned to A
after two beats, unarmed. One fade crossed B without advancing the trainer.

These are deterministic audio-clock intervals. They exclude input and
output hardware latency, callback scheduling, queue delay and acoustic
propagation. The silence interval is separate from trigger latency.

## Automated checks

- `Tests/ShedDSPTests/Practice.hpp` observed zero restarts in five negative
  cases (disabled, outside a loop, silence, one sustained attack and a
  rapid retrigger). Both linear and exponential releases stayed armed
  without restarting through 65 silent windows. A fresh note followed
  by abrupt silence triggered in both cases. Seek, disarm, count-in and
  loop wrap tests check that stale observations cannot arm a new pass.
- A muted, offset bass with a 70-window noisy rest and a continuously
  active second part produced zero restarts through the rest and the
  first 37 quiet windows after it. Window 38 triggered. The suite also
  checks opposite-polarity channels, 20 ms boundaries, the partial final
  window and positions outside the stem.
- At 2× and 0.5× with a varying beat grid, the 450 and 1,200 ms limits
  triggered after 23 and 60 windows. All three requested clicks used
  the local interval at A adjusted for speed.
- `Tests/ShedTests/Microphone.swift` uses a processing probe initially
  enabled. It verifies the explicit false setter and rejects a stuck-on
  readback. Device doubles cover permission denial, cancellation, failed
  start, interrupted input and toggle-off. Transport constants cover
  Bluetooth, Bluetooth LE, built-in and USB. Project checks cover legacy
  defaults, target selection, alignment, validation and JSON round trips.
- `SHED_TEST_AAC=1 SHED_TEST_BUILD=.build/offline scripts/test-offline.sh`
  verified outbound denial. 72 of 77 Swift tests passed. The five opt-in
  skips were melReference, modelReference, fullTrackAnalysis, splitBenchmark
  and openFiveMinutes. All three M4 Swift tests ran.
- `scripts/test-dsp.sh` passed standalone and in the offline runner. After
  a positive control, the watched input and render calls observed zero
  C++ operator new/delete calls. The standalone four-stem CPU probes
  (n=5 per engine, mean ± sample SD) reported 6.395 ± 0.034% for
  Signalsmith and 1.815 ± 0.014% for Bungee. Four wraps used one pre-roll.
- XcodeGen, `scripts/check-licenses.sh`, the unsigned Release command below
  and `scripts/check-render.sh` passed. The built Info.plist contains
  NSMicrophoneUsageDescription. The arm64 blocks each call only their
  DSP entry point. Apple Clang rejected `-fsanitize=realtime` and a
  Homebrew LLVM installation was unavailable. The allocation probe and
  disassembly cannot establish the absence of all allocator or lock calls.

```sh
xcodegen generate
scripts/check-licenses.sh
xcodebuild -project Shedcraft.xcodeproj -scheme ShedApp -configuration Release -derivedDataPath .build/Xcode -destination 'generic/platform=macOS' CODE_SIGNING_ALLOWED=NO build
scripts/check-render.sh
SHED_TEST_AAC=1 SHED_TEST_BUILD=.build/offline scripts/test-offline.sh
scripts/test-dsp.sh
```

## Unsafe boundaries added

- In Microphone.swift the borrowed opaque graph pointer crosses into the
  Objective-C++ sink. Core Audio property reads use scoped inout addresses
  and explicit byte sizes. Player stops and detaches capture before graph
  destruction. The input callback never enters Swift.
- Render.mm indexes the variable-length AudioBufferList, casts borrowed
  data pointers to float pointers and checks buffer counts, mono planes,
  sizes and nulls. The engine requires planar float32. Only input channels
  one and two are used, duplicating mono.
- Graph.cpp and Practice.hpp read raw PCM arrays by frame, index four
  slots after validation and transfer scalar windows through a bounded
  single-producer/single-consumer queue with lock-free atomic generation
  numbers. Each bank retains immutable masks through its last render.
  Full queues drop new windows. Test-only pointer offsets split fixed
  input arrays and place the synthetic rest within the fixture.

## Remaining checks

Run on macOS 26 with Xcode 26 and repeat the real-time sanitizer job.
On a Mac with headphones or DI, verify permission prompts, input release
on close and disarm, the Bluetooth HFP banner and recovery after switching
devices. Check the dot, keyboard shortcut, MIDI learn, count-in and fade
by ear. Measure physical latency with loopback. After M5 the first tester
should practice real phrases with rests and sustains and tune the hold
and count-in defaults. Noise, bleed and soft attacks may change detection.
Repeat through speakers in a real room: stop mid-phrase, play softly, and
leave the loop running with nobody playing.
