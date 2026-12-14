# M5 verification · 2026-12-14

Apple M4 Pro, arm64, macOS 27.2 (26B123), Xcode 27.0 (27A266), Swift 6.4.
The deployment target and runner transition to macOS 26 belongs to `fix/ci`.
The checks here used this branch’s project and the local toolchain.

## SP-01

The [Spotify Basic Pitch 0.4.0 archive](https://pypi.org/project/basic-pitch/0.4.0/#files)
was 758,279 bytes. Its SHA-256 matched the published digest and registry
`738adb503aae7fdfc7d1e1511aa0ce35052315f260a19531ef4c356708425db0`.
The native download test used temporary storage and rejected a one-byte
mutation on reread. The package compiled as float32 input [1, 43844, 1],
two [1, 172, 88] matrices and a [1, 172, 264] contour matrix.

Release CPU-only trials used a 440 Hz, 0.5 amplitude stereo sine at 44.1 kHz.
The half-open loop [22050, 132300) lasts 2.5 seconds and spans two prediction
windows. Each run began with the archive in memory and used a monotonic clock.
The first run is included. SD is the sample standard deviation.

| Measurement | n | Mean | SD |
|---|---:|---:|---:|
| Core ML prediction calls summed per loop | 5 | 11.65 ms | 0.36 ms |
| Verification through decoded notes, including compilation and resampling | 5 | 241.21 ms | 3.30 ms |

Prediction totals in ms were 12.269, 11.575, 11.362, 11.472 and 11.555.
End-to-end times were 245.812, 236.510, 241.747, 240.857 and 241.109.
All five found MIDI 69 across the window boundary. This checks synthetic
pitch and timing only. Real stem accuracy remains unmeasured.

- `tunedRoll` checks the tuned A4 peak, neighboring bins, opposite-phase
  stereo and positive, negative and out-of-bounds alignment offsets.
  `pitchContour` exercises simultaneous low and high notes, bends and reattack.
- Both Metal panes share the page and vertex coordinate conversion.
  `rollGeometry` checks 3,900 ruler-to-Metal positions across seven zooms
  from 1× to 64×, four playheads and widths 711, 1250 and 3840. All were
  within 0.001 display units. A float32 replay of those coordinates gave
  mean absolute error 0.0000222, SD 0.0000246, maximum 0.000113.
  These are coordinate calculations, without a screenshot comparison.
- `noteInterchange` loads both SMFs through AudioToolbox MusicSequence
  and checks note bytes, onset timing and seconds after a tempo change.
  `trailingRest` reproduced premature end-of-track in both modes and
  passed after the end event moved to the selection boundary.
- `rollKeyboardAndVoiceOver` sends AppKit key events for P, key repeat,
  C and text entry. It checks the roll’s accessibility label, value and
  two actions. A person still needs to listen to VoiceOver.

## YouTube

Before implementation, a native WKWebView with the app ID as base URL
reached IFrame API state 3 then 1 on a muted YouTube API demo video.
The app-level `nativeVideo` check subsequently confirmed playback,
available 0.25× and 2× speeds, 0.5× selection, seek, A–B wrap and pause.
It uses only player state and transport calls. The first pass exposed a
pause race after seeking. The UI now offers Pause while buffering and the
test waits for actual resumed playback. The final online run passed.
Offline fixtures check URL parsing, invalid hosts, paused and ended states,
two-attack arming, silence hold and reset after leaving the loop.
`micPassage` failed before the stale attack history fix and passed afterward.

## Build and packaging

- `xcodegen generate`, `scripts/check-licenses.sh`, the unsigned Release
  command in `.github/workflows/macos.yml` and `scripts/check-render.sh` passed.
- `scripts/test-offline.sh` confirmed socket denial (errno 1). Of 88
  discovered Swift tests, 80 ran and passed, including real offline Core ML
  inference. Eight skipped were two Beat This! reference checks, full-track
  analysis, separation and open benchmarks, MuseScore and the two network
  tests. Both network tests passed separately.
- The offline DSP probe measured four-stem CPU at 6.996% ± 0.232 percentage
  points for Signalsmith and 1.899% ± 0.027 for Bungee (n=5 each, sample SD).
  The allocation control ran before observing zero new/delete calls in the
  probe and one pre-roll across four wraps. Standalone `scripts/test-dsp.sh`
  also passed, with the same counts and CPU of 7.065% ± 0.131 and
  2.057% ± 0.119 percentage points respectively (n=5 per engine).
- Model exclusion rejected known positive controls before checking sources
  and packaged resources. No model binaries were found. The only tracked
  file over 100,000 bytes outside the scanned build inputs was the test
  MusicXML schema. Notices regenerated identically. No direct dependencies
  or unsafe constructs were added. The roll uses the existing scoped
  Metal buffer upload in Wave.swift.
- With both release variables unset, the package script created a DMG with an
  ad-hoc signed app. Its checksum passed. A read-only mount confirmed the app’s strict
  code signature, ad-hoc identity, matching registry and notices and clean
  resource scan. The image was detached after inspection.

## Reproduction

Set SHED_PITCH to a local copy of the pinned wheel. The optional network
checks contact PyPI and YouTube. Leave their flags unset for offline runs.

```sh
SHED_PITCH=/path/to/archive.whl swift test -c release -Xcxx -O3 --filter pitchTiming
SHED_PITCH=/path/to/archive.whl SHED_TEST_AAC=1 SHED_TEST_BUILD=.build/offline scripts/test-offline.sh
scripts/test-dsp.sh
SHED_PITCH_DOWNLOAD=1 SHED_EMBED_TEST=1 swift test --no-parallel -Xcxx -O3 --filter 'pitchNetworkInstall|nativeVideo'
SHED_MUSESCORE4="/Applications/MuseScore 4.app/Contents/MacOS/mscore" swift test --filter museScoreNoteImport
env -u SHED_DEVELOPER_ID -u SHED_NOTARY_PROFILE scripts/package-dmg.sh
```

## Open gates

1. MuseScore 4 was absent. Run the optional MIDI-to-MusicXML smoke test
   with its executable, then inspect both exports, including pickups and
   repeated notes. AudioToolbox import alone cannot confirm MuseScore.
2. Run on the macOS 26 CI toolchain after integration. With authorization
   and credentials, sign and notarize both artifacts and check Gatekeeper
   for the executable and disk image. An ad-hoc image cannot establish this.
3. Complete the combined acceptance session. Check alignment during live
   zoom and drag, transcription on real separated and imported parts,
   keyboard focus, VoiceOver reading order and contrast. Check YouTube
   markers, count-in audibility, speed and seek gaps, mic permission and
   restarts through headphones with a physical mic. M4 local mic work
   remains separate.
