# M2 verification · 2026-12-13

The unsigned arm64 Release app builds headlessly on macOS 27.2 with Swift
6.4. No GUI or audio device was opened. Real inference is verified
below. Hardware and reference comparisons remain open. Use the [M1 sandbox build flags](m1-verification.md) when dSYM or macro
sandbox creation is blocked.

## M2 follow-up

The unsigned Release app and the Release render-block inspection passed.
SwiftPM Release passed with `-debug-info-format none` after the sandbox
denied dSYM generation.
The serial Swift run discovered 43 tests. **40 passed, two opt-in benchmarks
skipped and one failed**. The drum-lock test passed its Signalsmith and Bungee
checks, then AudioComponentFindNext returned no AUTimePitch component in the
sandbox. The Apple case remains enabled for a desktop run. The real archive
test ran. A missing archive skips only that test. The license gate passed.

- `scripts/check-render.sh` rejected the original arm64 Player.o thunk
  (Swift retain at 0x1a74, release at 0x1a98). The Release Objective-C++
  source block has one direct call to shedRender and no indirect calls.
- A counting stretcher in `scripts/test-dsp.sh` measured four pre-rolls
  before and one after in a single 4,800-frame pull at 48 kHz, 200% speed,
  four 50 ms wraps. The original 12-frame loop exceeded 4.85 peak with a
  0.25 constant input during a sequence of short selections. Tests now
  reject 2–2,399 frame examples at 48 kHz, limit the 2,400-frame splice
  to 0.25001 and clip a −1.5 input at −1. The trainer retains its speed
  and partial pass count across pause and resume.
- A 10 ms Signalsmith hop replaces 20 ms. Before, +7 st on 440 Hz missed
  by 1.82 and 1.54 cents at 25% and 50%. Both ±7 st are now within one
  cent at 25%, 50% and 100% in this fixture. The four-voice CPU cost
  increased from 3.584 ± 0.028% to 6.285 ± 0.101% of a core (n=5 each).
  Right-only tuning and MIDI CC press/release tests also failed before
  the changes and pass now.
- Headless Session tests use a transport spy. They failed on seek undo
  and missing snapshots for a loop and 12 rapid marker edits in both
  untitled and saved sessions. They now reopen the snapshot before the
  three-second autosave, check unsaved stem recovery after releasing
  the editor without close, and verify cleanup and conflict handling.
  A separate review prompted active-session locking, deferral during a
  Finder open and a legacy no-edit round trip. The launch prompt and a
  forced process crash have not been exercised interactively.
- Injected failure of scoped bookmark creation caught the original empty
  fallback options. Lost-source tests verify reselection, rejection of a
  different recording and reopening after saving a replacement bookmark.
  Live scoped access still requires a desktop test.

## Earlier M2 checks

- `scripts/test-offline.sh --already-restricted` observed EPERM on the
  loopback socket control. Swift Testing discovered 29 tests, 27 passed,
  and the opt-in FLAC and split benchmarks were skipped. The split fixture
  was measured separately. Unrestricted parallelism across the audio
  fixtures stalled in this sandbox. After grouping the stem cases in a
  serialized suite, three ordinary parallel runs completed with the same
  results. The exact cause of the stall is unresolved.

- The license gate rejects a GPL fixture, checks the exact five upstream
  references to other licenses, enforces MPL-only Eigen build flags and
  compares 446 pinned vendor and font files. The app's Resources directory
  contained AppIcon.icns, Assets.car and registry.json. The catalog matched
  the Tape deck source. Proofs, HTML previews and weights stay outside it.
- Local file fixtures exercise successful range transfer, interrupted retry,
  oversized partial recovery, cancel, bad digest, tampering after install,
  path escape and redirect rejection. A generated ZIP tests extraction to
  fixed paths. Live network transport still needs a real run.
- The split fixture substitutes a deterministic stereo copy for each model
  output pair. The 8.123-second 48 kHz test crosses the model window boundary,
  converts to 44.1 kHz and back, writes four 24-bit WAVs and checks each
  decoded rate and frame count. Additional checks cover cancellation,
  positive and negative external alignment, padding, peaks reuse and cache
  deletion, Save a Copy, schema 1 defaults, mix state and export.
- A fresh-context review prompted regression tests for a concurrent JSON
  edit during cache publication, failed first save and oversized partial
  download. All three cases failed before the fixes. The follow-up review
  also prompted explicit job cancellation and cleanup on quit.

## Drum lock and performance

**AUTimePitch follow-up · 2026-12-15.** On Apple Silicon running macOS 27.2,
the same four-stem fixture passed with AUTimePitch alone. At both 50% and
100% speed, shifting by −3 semitones left every drum sample bit-identical
to the zero-shift render at that speed. All five clicks matched at each
speed, and the 440 Hz channel shifted by −300 cents within 2 cents. The
same bit comparison passed when the key changed during the second click
of ongoing playback. Previously that edit reset the entire bank. The graph
now changes stem pitch in place. A separate test changes pitch, switches
from original to stems and mutes a stem while checking transport and ramps.

### Historical M2 measurements

The stereo fixture isolates five decaying 1.2 kHz clicks on the left and
440 Hz on the right across four stem voices. Compare against zero shift at
the same speed. Each locked drum channel was sample-identical including all
five detected onsets. The sine estimates use positive-going zero crossings.
These are deterministic checks.

| Speed | Signalsmith shift | Bungee shift | Maximum onset difference |
|---|---:|---:|---:|
|50%|−299.887 cents|−300.005 cents|0 frames|
|100%|−299.984 cents|−299.999 cents|0 frames|

The switch test checks the cursor after 120 consecutive 512-frame pulls,
including changes of engine, source mix, a mute ramp and one wrap. The C++
probe measures process clock per rendered second, 938 × 512 stereo frames per
trial at 48 kHz, 50% speed, −3 st on three parts, drums locked, one EQ band.
The follow-up run measured **6.285 ± 0.101%** of one core for
Signalsmith and **1.739 ± 0.007%** for Bungee, n=5 per engine, mean ±
sample SD. The scalar new/delete control counted one of each before the
probe. It counted zero of either during the instrumented pulls, including
50 additional switch and seek iterations. This does not cover malloc,
Objective-C, Core Audio overloads or Swift ARC. Apple Clang rejected RTSan
and the Homebrew LLVM fallback was absent.
See the [blind protocol and single-engine timing](bakeoff.md).

`scripts/measure-split.sh fixture` runs five separate optimized test
processes. Five minutes of constant 44.1 kHz stereo PCM through the fake
predictor, overlap mixing and four WAV writes, hashes and readbacks took
**0.671 ± 0.129 s**. Process high-water RSS was **1148.325 ± 0.732 MiB**,
maximum **1149.453 MiB**. Both are n=5, mean ± sample SD. RSS includes the
test runner and fixture creation. These numbers exclude neural inference.

## Installed HTDemucs · 30 seconds

The [pinned zoo index](https://huggingface.co/mlboydaisuke/coreml-zoo/blob/0ec3e8810048ca0c5f86ef598942634306a9e2f3/models.json)
matches the installed 79,076,395-byte ZIP and registry SHA-256. Its FP32
label and the [single-input conversion script](https://github.com/john-rocky/CoreML-Models/blob/master/conversion_scripts/convert_htdemucs.py)
do not describe this file. The archive and live runtime expose Float16
(type 65552). The original runner failed on the missing spectral input.
The graph computes and reverses separate mean/std normalization for both
branches. Following [HTDemucs](https://github.com/facebookresearch/demucs/blob/main/demucs/htdemucs.py)
and [its FFT helper](https://github.com/facebookresearch/demucs/blob/main/demucs/spec.py),
we pass waveform and unitary complex STFT (periodic Hann, 4096/1024,
reflection, L real/imag then R real/imag). The inverse restores zero
Nyquist and two zero frames at each end. Add the time branch in model
order drums, bass, other, vocals before the 25% segment overlap blend.
The app still maps its mixer slots by kind.

Run `scripts/measure-split.sh /absolute/path/to/mix.wav`. In this sandbox
set TMPDIR to a writable directory under .build for Core ML compilation.
The supplied CC0 stereo WAV has 1,323,000 frames at 44.1 kHz and SHA-256
`7b57bbe48e5c4a286e5b6926dd63d52f5d9b1ba8825b9996e50ec41532aeda88`.
Three fresh optimized test processes on this arm64 Mac, CPU only.
Figures are mean ± sample SD, n=3.

| Metric | Trial 1 | Trial 2 | Trial 3 | Mean ± SD |
|---|---:|---:|---:|---:|
| Five synchronous predictions (s) | 12.770 | 13.139 | 12.946 | 12.951 ± 0.185 |
| Whole split (s) | 15.057 | 15.372 | 15.217 | 15.215 ± 0.157 |
| Peak RSS (MiB) | 6681.594 | 6735.031 | 6723.547 | 6713.391 ± 28.129 |

Whole split includes unpack, compile, load, transforms, blending and
four WAV writes and readbacks. RSS includes the runner and input.
The summed WAVs had relative RMS error of 2.60% left and 2.76% right
on the first trial. The installed-model test uses a four-second generated
stereo phrase (3.61% and 2.58%, limit 10%). A separate two-second
110/440 Hz hard-panned sine pair gave 28.49% and 34.06%. The network
does not guarantee mixture consistency. No residual was redistributed.
Reconstruction alone cannot establish source identity or separation quality.

## Full songs · 2026-12-15

Mac16,11 (M4 Pro), `hw.memsize` 68,719,476,736 bytes (64 GiB), macOS 27.2.
Pinned HTDemucs, CPU only, 44.1 kHz stereo. Mean ± sample SD across fresh
optimized Swift test processes. Split runs from archive read and verification
through compilation, prediction and overlap blending. Process wall and peak
RSS (`/usr/bin/time -l`, maximum resident set size) include decoding and
scoring. Both stop short of residual correction, WAV staging and playback.

| Input | n | Windows | Split (s) | Process wall (s) | Peak RSS (MiB) | Max (MiB) |
|---|---:|---:|---:|---:|---:|---:|
| A · 3:10.3 | 3 | 33 | 10.18 ± 0.50 | 11.12 ± 0.68 | 966.8 ± 4.4 | 971.3 |
| B · 4:38.5 | 3 | 48 | 13.22 ± 0.26 | 14.31 ± 0.27 | 1100.3 ± 0.6 | 1100.9 |
| C · 9:06.6 | 3 | 94 | 25.91 ± 1.57 | 27.61 ± 1.57 | 1557.1 ± 5.8 | 1563.6 |
| C · first 0:30 | 3 | 5 | 2.76 ± 0.24 | 3.35 ± 0.20 | 688.1 ± 3.6 | 691.9 |
| C · first 6:00 | 3 | 62 | 17.82 ± 1.82 | 19.11 ± 1.84 | 1248.1 ± 3.3 | 1251.8 |

**Order confirmed.** Bass had the highest power share below 250 Hz on A/B/C
(43/93/98%). Drums led 10 ms onset similarity to the mix only on B (0.80).
Centered 200–4000 Hz energy overlapped for vocals (79/89/98%) and other
(92/91/97%). A separate control summed four labeled HTDemucs FT
estimates in memory. Each raw output best matched its own input by stereo
cosine similarity. Studio isolation quality remains untested.

| Model pair | Kind | Mixer slot (zero-based) | Match | Best other match |
|---|---|---:|---:|---:|
| 1 | drums | 0 | 0.997 | 0.020 |
| 2 | bass | 1 | 0.997 | 0.032 |
| 3 | other | 3 | 0.991 | 0.140 |
| 4 | vocals | 2 | 0.996 | 0.120 |

`SegmentPipeline` already uses 7.8 s windows with 25% overlap. RSS grew
99 MiB/min from A to C, close to the 101 MiB/min for the mix and eight
Float32 output channels. Smaller chunks would leave those buffers intact.
The earlier 6713 MiB mean peak did not recur. Input and staging differed.

**8 GB is a plausible minimum** for six minutes on a lightly loaded Mac.
Only 64 GiB was tested. Allow for WAV readback and the playback graph's
copies (606 MiB for five stereo tracks). Under pressure macOS can
[compress or swap](https://support.apple.com/guide/activity-monitor/view-memory-usage-actmntr1004/mac).
`Mixer.swift` reports thrown errors and automatic import continues to charting.
There is no low-memory retry. An allocation failure can terminate the process.

Set `SHED_STEM_PROJECT` to a local project or `SHED_STEM_REFERENCES` to a
folder of aligned WAVs named by kind. Run each timed command three times
per song after building. The excerpt runs used a temporary input length cap.

```sh
swift build --build-system native --build-tests -Xswiftc -O -Xcxx -O3 -debug-info-format none
/usr/bin/time -l swift test --build-system native --skip-build --disable-xctest --filter measureRawStems
swift test --build-system native --skip-build --disable-xctest --filter checkStemOrder
```

## Connected Mac and hardware gates

1. Check redirects, range responses, weight rights and isolated stem identity
   against PyTorch. The index lists vocals before other, unlike HTDemucs.
2. Exercise download, interruption, cancel and separation while playing.
   Run `scripts/measure-split.sh /absolute/path/to/song.wav` after installation.
   Use three 3–5 minute songs including a five-minute fixture. Also run
   `SHED_SPLIT_BENCH=/absolute/path/to/song.wav swift test --filter splitBenchmark`
   for repeated loads in one process. Measure cold and warm MLX and
   self-converted Core ML against PyTorch FP32, per-stem null residual and
   bass SDR below 200 Hz. No MLX dependency or weights were available here.
3. Check live pitch changes and drum lock by ear with AUTimePitch,
   bass audition, imported offsets, MIDI and text focus. Run a human
   listening test. Measure 10 minutes of four-stem shifted playback with HAL
   overload monitoring, and run RTSan on supported LLVM. Validate window
   layout, quit during separation, scoped bookmarks and signed packaging.
