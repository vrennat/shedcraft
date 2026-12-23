# M3 verification · 2026-12-13

Apple M4 Pro, macOS 27.2 (26B123), arm64, Swift 6.4. The automated checks
ran headlessly. Desktop, hardware and musician acceptance remain open.

## Full-track analysis

The recording was the entire 61.25 s stereo file `fs726747-hq.ogg` from
the local listening fixtures. Its SHA-256 is
`eca105824d5037a308317efec6f64a9b5ae574471eaae62ca818805f6b21d472`.
FFmpeg decoded 2,940,000 frames per channel at 48 kHz to a float WAV.
Neither audio nor model data belongs in Git.

The Release test uses a monotonic wall clock. It starts with an open track
and the pinned Beat This! final0 archive already in memory. Each trial starts
from the original project and includes archive verification and unpacking,
model loading, mel extraction, CPU inference, postprocessing, grid installation,
chord, key and section analysis, and applying the result. The timer excludes
audio decoding, initial tuning detection, disk reads of the model archive,
UI, autosave and export. Five consecutive trials share a process without a
discarded warm-up. The test validates the fifth MusicXML export after timing.

| Release batch | Five wall times (seconds) | Mean ± sample SD |
|---|---|---|
| Final, with post-run XML validation | 2.349, 2.520, 2.246, 2.316, 2.601 | **2.406 ± 0.148 s** |
| Earlier, before adding post-run validation | 2.506, 2.812, 2.876, 2.375, 2.667 | 2.647 ± 0.208 s |

Every run returned 64 beats, 64 chord events, one key and three sections.
The measurements cover one recording on one machine. Variation between
batches does not establish a speed improvement.

Reproduce locally from the repository root with a new output path.

```sh
mkdir -p .build
ffmpeg -nostdin -v error -i "$HOME/Developer/_notes/scratch/shedcraft-listen/downloads/fs726747-hq.ogg" -c:a pcm_f32le .build/fs726747.wav
SHED_BEAT_REF="$HOME/.worktrees/shedcraft/m3-ref" SHED_CHART_WAV="$PWD/.build/fs726747.wav" swift test -c release --no-parallel -Xcxx -O3 --filter fullTrackAnalysis
```

## Accuracy and interchange

- The mel front end had mean absolute error 3.45e-7 and maximum 2.24e-5.
  Against upstream PyTorch final0, pooled beat and downbeat F1 were both
  100% at ±70 ms across seven clips (357 beats, 154 downbeats, per-clip
  sample SD 0 percentage points). These are model agreement scores.
- **Synthetic WCSR** was 100% (19.04 of 19.04 s across 41 events, n=5
  rendered fixtures, mean 100%, sample SD 0 percentage points). The test
  compares exact Concert symbols including bass and N.C. using known beat
  positions. It provides no estimate of accuracy on real recordings.
- `chartXML` invokes `xmllint --nonet --noout --schema Tests/Fixtures/musicxml/musicxml.xsd chart.musicxml`
  with absolute paths. The fixtures cover pickup timing, partial beats,
  the eleven chord qualities, slash bass, silence, transposition, escaped
  text and non-ASCII rehearsal marks. A deliberately invalid kind must
  fail validation. Its diagnostic in the test log is expected.
- `chartMIDI` loads independent 4/4 and 6/8 exports in AudioToolbox
  MusicSequence. It checks the 3 s duration through a tempo change,
  intermediate beat times, UTF-8 section marker events and transposed
  chord and bass note bytes.
- `chartPDF` reads single-page and multipage output with PDFKit and
  extracts chord and section text on the first and last pages. A single
  AppKit PDF operation originally made one tall page. The exporter now
  draws each page with NSPrintOperation and combines the vector pages.
- `chartEditor` checks half-open row selection, grid interpolation via
  a ruler position, lock undo, transposed edits, a pitch change during
  entry, refreshed chord IDs, and changed chord and section boundaries.
  It uses a transport spy.

## Build and regression checks

- `xcodegen generate` and `scripts/check-licenses.sh` passed, including
  the vendor inventory and license rejection control.
- `SHED_BEAT_REF="$HOME/.worktrees/shedcraft/m3-ref" swift test --no-parallel -Xcxx -O3`
  passed 66 of 69 discovered tests. The timing test ran separately in
  Release. The opt-in separation and five-minute open benchmarks skipped.
- `SHED_TEST_AAC=1 SHED_TEST_BUILD=.build/offline scripts/test-offline.sh`
  confirmed outbound denial. It passed 64 of 69 tests, skipping the same
  three tests and the two reference-only checks.
- `scripts/test-dsp.sh` passed. The render probe observed zero calls to
  operator new or delete and one pre-roll across four wraps. The local
  Apple Clang rejected `-fsanitize=realtime` and Homebrew LLVM was absent,
  so RTSan remains a CI check.
- The unsigned Release build in `.github/workflows/macos.yml` passed.
  `scripts/check-render.sh` confirmed a single direct call to
  `_shedRender` from the arm64 source-node render block.

## Desktop and hardware checks still open

1. Open the MusicXML in MuseScore 4. Inspect pickups, irregular measures,
   chord placement and rehearsal marks. Import the MIDI in a DAW and
   compare section marker times to the recording.
2. On the desktop, check scrolling and focus while playing, the C and
   Command-K shortcuts, Return, Escape and undo. Drag barlines at several
   zoom levels, click the section strip and try the bracket shortcuts.
   Exercise the Command-E save panels and Command-P print dialog, including
   paper margins, dense bars and long section names.
3. Listen through a physical output while looping, locking a bar and
   analyzing. Check MIDI pedal input during text editing. The first tester
   still needs to chart and export a song they are learning.

## Chord extensions · 2026-12-15

The recognizer, editor and chart writers share 18 qualities, including 6, m6,
add9, 9, maj9, m9 and 7sus4. Elevenths and thirteenths have no separate
templates. They fold into the underlying seventh or ninth when those notes
win the match. There is no evidence here that adding 11 and 13 would preserve
accuracy. A dominant isolated bass pitch can supply a non-chord slash note.
The mix alone still needs a chord tone for an inversion.

The interchange test reads transposed symbols back with XMLDocument, PDFKit
and AudioToolbox, then parses them as Concert edits. MIDI carries text events
alongside the notes. MusicXML uses added degrees for add9 and 7sus4. These
checks cover Shedcraft's output, not third-party engraving or a file import UI.

## Local keys and labeled recordings · 2026-12-15

The detector compares four- and eight-bar windows on either side of a
downbeat. Both sides need a score margin and multiple changes that favor
their own scale. It estimates the key again over each resulting span. This
can miss shorter modulations, relative keys and sparse harmony. Synthetic
checks cover C–D–C, C–G, a borrowed F minor, and a held C across a key edit.

I ran `AccuracyEval.swift` on the complete RWC and Schubert folders named by
the local dataset setup, before (86fba73) and after the chord and key changes.
Each recording contributes one time-weighted score to the mean. Values are
mean ± sample SD. The last column gives approximate sample variances, squared
from the scorer's rounded SD. Schubert has two performances of each of 24
pieces. RWC has no key labels in this conversion.

| Dataset | Recordings | Metric | Before | After | Variance before → after |
|---|---:|---|---:|---:|---:|
| RWC | 100 | Chord root | 0.689 ± 0.161 | 0.694 ± 0.160 | 0.0259 → 0.0256 |
| RWC | 100 | Major/minor | 0.632 ± 0.175 | 0.636 ± 0.177 | 0.0306 → 0.0313 |
| Schubert | 48 | Chord root | 0.664 ± 0.104 | 0.661 ± 0.108 | 0.0108 → 0.0117 |
| Schubert | 48 | Major/minor | 0.617 ± 0.114 | 0.613 ± 0.117 | 0.0130 → 0.0137 |
| Schubert | 48 | Weighted key | 0.696 ± 0.203 | 0.725 ± 0.186 | 0.0412 → 0.0346 |

These are development results. I used the Schubert scores to revise the
detector after a first pass scored 0.456 ± 0.185 on key (n = 48). The chord
results move in opposite directions across datasets. The major/minor scorer
now counts the new qualities by their thirds. Neither chord metric scores
the exact extensions or inversions. The key score weights time in each key,
so it does not measure boundary precision. Neither dataset establishes a
general accuracy gain. The five synthetic fixtures on both builds scored
18.12/19.04 seconds, mean 0.943 ± 0.129 per fixture, missing Dsus4 and Dsus2.

Both runs used the original mix and estimated tempo grid, with a fresh test
home and no installed beat model or stems. No downloads were needed.
`Names.swift` scores section names, outside this comparison.

```sh
mkdir -p .build/home
export CFFIXED_USER_HOME="$PWD/.build/home" SHED_LIBRARY="$PWD/.build/home/library"
for set in rwc schubert; do
  SHED_EVAL="/Volumes/thunderbay/datasets/mir/eval/$set" swift test -Xswiftc -O -Xcxx -O3 --scratch-path .build/eval-build --filter accuracy
done
```

## Steady beat path · 2026-12-23

`BeatPath` replaces upstream's peak picking. Both pickers read the same Beat
This! activations. F1 is at ±70 ms. CMLt is the share of beats in correct
unbroken runs at the annotated tempo. A gap is a missing beat, per 100 beats.
Values are the mean ± sample SD per song.

| Dataset | n | Picker | F1 | CMLt | Gaps |
|---|---|---|---|---|---|
| RWC Pop | 100 | Peaks | 0.993 ± 0.010 | 0.985 | 0.18 ± 0.46 |
| | | Path | 0.993 ± 0.015 | 0.985 | 0.00 ± 0.00 |
| Ballroom | 137 | Peaks | 0.984 ± 0.027 | 0.960 | 0.27 ± 1.35 |
| | | Path | 0.985 ± 0.029 | 0.962 | 0.00 ± 0.00 |

The path closes the gaps without a measurable change in accuracy. F1 fell by
more than 0.02 on six songs and rose by as much on six. The largest fall was
0.08 on RWC P034, where the path keeps the faster pulse through a passage
annotated at half of it. The path was tuned on these songs, so they are not an
independent test.

The seven PyTorch reference clips were not used for tuning. PyTorch's own picks
on them have gaps of up to 9.6 times the median beat. The path's widest is 1.06
times. They have no human annotations, so this shows continuity, not accuracy.

The clip that prompted the change, a live jazz recording at about 280 BPM,
went from 10.8 gaps per 100 beats to none (n = 1, no annotations). The path
settles on its half-note pulse.

The metronome goes silent for 20 of 43,999 beats on RWC (two songs), none of
9,017 on Ballroom, and 577 of 9,998 on Schubert songs with free tempo (21 of 48
songs). Ten of the 20 RWC beats were right. Schubert has no beat annotations,
so its silent passages are unverified.

`modelReference` had failed since 2026-12-14, when the app began averaging a
second pass and choosing barlines for a whole song. It now compares one pass,
read with upstream's peak picker, so it checks the Core ML port alone.
