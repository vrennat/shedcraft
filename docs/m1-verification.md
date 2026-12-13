# M1 verification · 2026-12-13

Status is provisional. The unsigned arm64 app builds on Xcode 27.0, Swift 6.4,
macOS 27.2. This run used the managed workspace sandbox. The following
commands passed from an archive of the committed sources.

```sh
scripts/check-licenses.sh
scripts/test-offline.sh --already-restricted
xcodebuild -project Shedcraft.xcodeproj -scheme ShedApp -derivedDataPath .build/Xcode \
  -destination 'generic/platform=macOS' -configuration Release CODE_SIGNING_ALLOWED=NO \
  DEBUG_INFORMATION_FORMAT=dwarf OTHER_SWIFT_FLAGS='$(inherited) -Xfrontend -disable-sandbox' build
```

A loopback connection control returned EPERM before the suite. The host denied
nested sandbox creation, macro-server startup and dSYM generation, hence the
local compiler overrides. The normal build is in README.md. Swift Testing
reported 14 discovered, 13 passed and 1 conditional FLAC benchmark skipped.
The C++ probe also passed. The GPL SPDX control and a separate GNU license
fixture both triggered rejection. All six vendor checksums matched.

| Check | Automated evidence | Remaining |
|---|---|---|
| PB-01 | Five WAV seeks including three returns to frame 137 compare cursor and decoded samples after the fade. | VBR MP3 and 5-minute FLAC attempts failed in system codecs. Exercise the full format list, waveform zoom, scrubbing and anchor in the app. |
| PB-02 | Two-second 440 Hz fixture, ±7 st within 1 cent at unity speed. Frame counts within 0.5% and non-silent tails at 25/50/150%. | Live slider listening and [blind test](bakeoff.md). |
| PB-03 | Detection and snap at −35, −12, +15 and +42 cents within 5 cents. Reference tone checked by zero crossings. | Review on songs with weak or ambiguous tuning. |
| PB-04 | Five 500 ms taps give 120 BPM. Verify marker frame across speed change and reopen, count-in timing and wrap step below 0.001 on ramp fixtures including a post-loop transient. | Listen to real splices and check grid alignment, visual count and named loop recall. |
| PB-05 | CoreMIDI event list parses Note and CC presses, ignores releases and retrieves the learned action. | Exercise pedals with text focus and measure MIDI-to-output, n=10. Test HID shortcuts. |
| PB-06 | Identical stereo channels null below 0.0001 peak. A boosted EQ band increases level. C++ new/delete control succeeded before the callback probe. | Verify all routes on hardware, run RTSan and Instruments for malloc/free, Swift ARC and blocking. |
| PR-02 | Two wraps per step, 100 → 105 → 108 percent, with samples immediately preceding step boundaries. | Listen to transitions at different loop lengths. |
| LF-01 | A 10 s subrange at 50% produces a readable non-silent 20 s WAV within 50 ms. | AAC encode attempt failed in the sandbox. Check M4A and compare mix to playback. |
| LF-02 | Round trip compares state, SHA-256 and mtime. Reject stale saves, invalid EQ, unowned packages, cache symlinks and existing export aliases. | ScopedBookmarksAgent was denied, so the test exercised a standard bookmark fallback. Check scoped resolution, moved files, debounce and undo/redo on a desktop. |

The independent storage review led to exclusive export publication, stale
save detection, protected cache creation, file identity checks, frozen edits
during document switches and Save a Copy conflict recovery. A final finding
about cancelled copy dialogs led to cancelling autosave only after a successful
write. The waveform peak index lives in memory and is recomputed on open.
Playback starts on demand. The initial trainer speed remains the project
setting. Stems and their shortcuts are deferred to M2.

## Measurements and integration runs

- The C++ probe in Tests/ShedDSPTests renders five 938-block trials of 512
  frames at 48 kHz, stereo sine, 50% speed, +7 st and EQ, with loop wraps.
  Process CPU per output duration was **0.993 ± 0.006%** of one core (sample
  SD, n=5). With 50 additional seeks and parameter changes the probe observed
  zero calls to the instrumented scalar C++ new and delete operators. Apple
  Clang rejected RTSan, and Homebrew LLVM was absent. The workflow includes
  the fallback. CI has not run.
- On an unrestricted Mac set SHED_TEST_LAME to the path of an existing local
  test encoder for a generated VBR fixture, SHED_TEST_AAC=1 for M4A and
  SHED_TEST_FLAC to a five-minute FLAC path before running the suite.
  The FLAC test times open to the first **offline** render block. A separate
  n=5 hardware measurement must include device output. AVAudioFile and
  AVAssetReader failed here on the generated FLAC and MP3 fixtures.
- The app and a minimal AppKit bundle aborted during system application
  registration. Window, audio hardware, MIDI latency, cold launch (n=5),
  and the ten-minute HAL overload soak remain unverified. Measure cold launch
  to first visible window, open to first audible output, and pedal press to
  recorded output with a loopback device. Report mean and sample SD separately.
- The unsigned packaging path staged the app and notices. hdiutil returned
  “Device not configured” and diskutil reported DiskManagement unavailable.
  Signing and notarization were excluded. The owner acceptance session moves
  to M5 under DECISIONS.md.
