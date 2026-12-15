# Shedcraft — Product & Technical Specification

*Version: 2.0 · Date: 2026-12-13 · Status: Lean Spec for Owner Review & Codex Execution*
*Platform: Native macOS 15+ (`arm64`) · Distribution: Direct `.dmg` (No App Store) · Working License: Apache-2.0*

Shedcraft is a free, open-source, native macOS practice and ear-transcription app for local audio files. It matches the core transport, looping, tuning, and marker ergonomics of Seventh String's Transcribe! while adding local 4-stem mixing, beat/chord/section mapping, a playhead-synced chord chart with MIDI/MusicXML/PDF export, and two capabilities missing from existing tools: **drum-locked pitch shifting** (transpose a song's key while keeping drums at original pitch and sample-aligned) and **stem-gated mic auto-restart** (restart a practice loop with a count-in when you stop playing mid-phrase, without firing on rests or sustains). Everything runs offline on Apple Silicon with no account, cloud upload, or telemetry.

---

## 1. v1 Scope, the first tester Traceability & Non-Goals

### 1.1 One-Page v1 Scope

| ID | MS | Trace | v1 Capability | Acceptance Check & Measurement |
|---|---|---|---|---|
| `PB-01` | M1 | Base | Open `AVFoundation` audio (`WAV`, `AIFF`, `CAF`, `FLAC`, `ALAC`, `MP3`, `M4A`, `.mp4`/`.mov` audio); zoomed + overview waveform; click/drag seek; tape-anchor play/stop. | Repeated seeks to `sourceFrame` `K` (incl. VBR MP3) have `0` sample drift; measure and report 5-min FLAC open-to-play latency (`n=5`, mean ± sd). |
| `PB-02` | M1 | the first tester #5 | Independent real-time speed (`25–200%`) and pitch (`±12 st`, `±50¢`) behind `TimeStretcher`. | Engine picked by M1 blind test at `25/50/70%`; duration within `±0.5%` at `25/50/150%`; `440 Hz` sine `±7 st` within `±1¢`; live sliders move click-free. |
| `PB-03` | M1 | Base | Global tuning offset detection (`±50¢`, `A = xxx.x Hz`) on import; 1-click `Snap to A440` + reference tone. | Recovers synthetic detuned fixtures (`-35¢` to `+42¢`) within `±5¢`; enabling snap brings output within `±5¢` of `440.0 Hz`. |
| `PB-04` | M1 | Base, the first tester #1 | Drag A–B loop (`5 ms` equal-power crossfade), saved named loops, section/bar/beat markers, tap tempo, beat-grid metronome, count-in. | Loop wrap has no step `> -60 dBFS`; marker `sourceFrame`s stay invariant across speed changes; 5 taps at `500 ms` yield `120.0 ± 0.5 BPM`. |
| `PB-05` | M1 | Base | Single-key transport/loop/stem hotkeys + `CoreMIDI` Note/CC learn (HID keystroke pedals work natively). | Bound MIDI CC toggles transport while a text field holds focus; measure and report MIDI-to-audio response (`n=10`, mean ± sd). |
| `PB-06` | M1 | Base | Channel matrix (Stereo, Mono Sum, L-only, R-only, Side/Center-Cancel Karaoke) + 5-band biquad EQ. | Identical `L == R` signal attenuated `>= 70 dB` in center-cancel mode; `0` heap allocations on the audio thread. |
| `PR-02` | M1 | Base | Classic speed trainer stepping loop speed `+N%` (`1–10%`) every `N` completed passes up to target speed. | Unit test verifies exact `speedRatio` increments on loop wrap boundaries and clamping at target speed. |
| `LF-01` | M1 | Base | Offline processed audio bounce of active loop or full track (speed, pitch, stem mix, EQ) to `WAV` or `M4A`. | Exporting a `10.0 s` loop at `50%` speed writes a valid `20.00 ± 0.05 s` audio file. |
| `LF-02` | M1 | Base | `.shed` directory package (`project.json` + `cache/`), security-scoped source bookmark, atomic debounced autosave, `UndoManager`; offline default. | Save/reopen restores state identically without altering source `mtime` or `SHA-256`; test suite passes with outbound network blocked. |
| `ST-01` | M2 | the first tester #3 | 1-click pinned HTTPS `htdemucs` download (`SHA-256` + license sheet); background 4-stem split with progress/cancel; gain/mute/solo/`+8va` bass; external stem import. | All 4 stem WAVs match `primarySource.frameCount` (`0` mismatch); bad `SHA-256` rejected; cancel deletes `.tmp`; measure and report split time (`n=5`, mean ± sd) and peak RSS. |
| `ST-02` | M2 | the first tester #6 | Drum-locked pitch shift: per-stem `Follow Global Pitch` toggle (`Drums` off default, harmonic stems on) via matched-latency stretchers. | Drum-click + `440 Hz` sine at `-3 st`: click pitch unchanged, sine `-300 ± 2¢`, click onsets within `<= 1 ms` of unshifted render at `50%` and `100%` speed. |
| `ST-03` | M2 | Tanner | Optional [six-stem separation](six-stem.md) with Guitar and Piano. Four remains the default. | Verify raw outputs against PyTorch, unity reconstruction and switching in both directions. |
| `AN-01` | M3 | the first tester #1, #2 | Bundled `Beat This!` (`small0` Core ML) variable-tempo beat/downbeat grid, meter selector, draggable user-locked barlines. | Core ML matches upstream PyTorch `small0` beat F1 within `±1%` on 5 fixtures; dragging bar `K` locks it and re-interpolates unlocked beats between locks. |
| `AN-02` | M3 | the first tester #2 | Beat-aligned chords (bundled CQT-Viterbi DSP; optional `BTC` download), key estimate, inline edit, per-section Roman progressions + Concert/Roman/Nashville toggle. | Emits beat-snapped `ChordEvent`s; `-2 st` global shift transposes Concert labels (`Fm7` to `Ebm7`) with Roman fixed; measure and report WCSR on CC0 Billboard subset. |
| `AN-03` | M3 | the first tester #1 | Beat-synchronous chroma self-similarity + Foote novelty downbeat-aligned repetition blocks (`A`, `B`, `C`, user-renamable). | Sections tile `[0, frameCount]` contiguously on downbeats with `0` overlap; clicking any section block sets `activeLoop` to `[startFrame, endFrame]`. |
| `NT-01` | M3 | the first tester #4 | Playhead-synced section/bar Chord Chart, vector PDF print, MusicXML 4.0 (`<harmony>`, `<rehearsal>`) and tempo-mapped MIDI export. | `.musicxml` passes MusicXML 4.0 XSD validation and opens in MuseScore 4 with bars, chords, and rehearsal marks; `.mid` opens with tempo map and markers. |
| `PR-01` | M4 | the first tester #7 | Stem-gated mic auto-restart (headphones/DI): arms after `>= 2` player onsets; fades + count-in restarts loop on mid-phrase silence while target stem mask `E(t) = 1`. | Scripted envelope suite: `0` restarts unarmed, during rests (`E(t) = 0`), or monotonic sustain decay; restarts on mid-phrase dropout; `VoiceProcessingIO == false`. |
| `SP-01` | M5 | Base, the first tester #4 | Bar-aligned Metal CQT spectrogram piano roll + on-demand bundled `Basic Pitch` (Core ML) note contours on stem/loop; raw or beat-quantized `.mid` export. | Piano roll stays horizontally aligned with waveform barlines across zoom levels; `.mid` opens in MuseScore 4; measure and report inference time (`n=5`, mean ± sd). |

### 1.2 the first tester Traceability, Baseline Omissions & v1 Non-Goals

- **the first tester's wishes ():** All items map to the `Trace` column above (`Base` = modernize Transcribe! slow-down workflow via `PB-01..06`, `PR-02`, `LF-01..02`, `SP-01`; `the first tester #1` auto-sections & looping = `AN-01`, `AN-03`, `PB-04`, with neural `Verse/Chorus` labels deferred past v1 due to `NC` `MuQ`/`madmom` weights; `the first tester #2` chords & progression map = `AN-02`, `NT-01`; `the first tester #3` boost parts without EQ = `ST-01`, with optional 6-stem `ST-03` in `v1`; `the first tester #4` integrated notation = staged per [DECISIONS.md](DECISIONS.md#L10) into `NT-01` + `SP-01` in `v1`, synced score/tab viewer `NT-02` in `v1.x`, and notation/tab editor `NT-03` in `v2`; `the first tester #5` time-stretch = `PB-02`; `the first tester #6` drum-locked pitch = `ST-02`; `the first tester #7` mic stop auto-restart = `PR-01`).
- **Transcribe! parity, deferrals & permanent drops:** `v1` covers Transcribe! 9.30+ core practice parity (including external stem import). Deferred to `v1.x`: synced video pane with crop (`PB-09`), short-slice FFT spectrum keyboard (`SP-02`), narrowband band-pass scrub (`SP-03`), read-only `.xsc` import (`LF-03`), timed lyric/text blocks (`NT-04`), and direct mic track creation. Dropped permanently: audio-CD playback, scripting/command files, speech-dictation pedals, GStreamer/DVD subtitle de-blurring, `.xsc` export, and v1 Windows/Linux builds.
- **v1 Non-goals:** Staff/tab editing (`NT-03`), MusicXML/score viewing (`NT-02`), speaker-mode echo cancellation, Bluetooth HFP/A2DP latency tiering, voice wake words, double-knock triggers, stumble heatmaps, Earned Tempo mastery gating, MIDI Wait Mode (`PR-03..06`), rolling practice-take ring buffer (`PR-07`), 31-band graphic EQ, accounts/cloud/telemetry/paid tiers, or any bundled YouTube downloader/player.
- See [SPEC-APPENDIX.md](SPEC-APPENDIX.md) §A.4 for the post-v1 backlog and §A.5 for end-to-end user workflows.

---

## 2. Binding Decisions & Constraints

All binding owner decisions live in [DECISIONS.md](DECISIONS.md) (**Tanner, 2026-12-13**) and govern every technical choice:

1. **Platform & distribution:** Native macOS first (Swift + C++ DSP + Core ML / MLX), shipped as a direct `.dmg` with no Mac App Store build (avoids App Sandbox blocks on `CoreMIDI`, external helpers, and shared model storage).
2. **Free, open-source licensing:** Free forever with no paid tier, subscription, or accounts. Repo license is `MIT` or `Apache-2.0` (working choice `Apache-2.0`; §6 Q2). Linked code dependencies must be `MIT`/`Apache-2.0`-compatible (`MIT`, `Apache-2.0`, `BSD-2/3`, `ISC`, `MPL-2.0`, `OFL-1.1`, `CC0-1.0`); `GPL`/`AGPL` code and `LGPL` dynamic-plugin frameworks are barred.
3. **Model-weight bundling rule:** Record both code license and weights/training-data license for every model. Bundle only weights carrying an explicit permissive grant (`Beat This!` MIT, `Basic Pitch` Apache-2.0). Keep unclear, unstated, research-only, or `NC` weights (`HTDemucs`, `BTC`, `RoFormer`) as 1-click user downloads outside Git and the `.dmg`.
4. **Staged notation, local-only audio & original UI:** Notation ships as `v1` chord chart + MIDI/MusicXML/PDF export (`NT-01`), `v1.x` synced viewer (`NT-02`), and `v2` editor (`NT-03`). Never bundle `yt-dlp` or download online audio (`LF-04` external helper deferred to `v1.x`; §6 Q5). Use an original identity (`Shedcraft`; §6 Q3) and single-window UI.
5. **Evidence rule:** Performance and ML accuracy figures stay **measure and report** (sample size `n`, mean ± sd) unless they are deterministic correctness checks.

---

## 3. Architecture Essentials

### 3.1 Platform Floor, UI Split & Modules

Target **macOS 15.0+ (Sequoia)** on **Apple Silicon (`arm64`, M1+)** with **Swift 6** strict concurrency; dropping `x86_64` simplifies `mlx-swift` unified-memory execution and halves binary size. SwiftUI `Canvas` inside `ScrollView` contends on scrub/pinch gestures and drops frames on 60–120 Hz multi-minute waveforms, so Shedcraft uses an **AppKit** `NSDocument` / `NSSplitViewController` shell with **Metal (`MTKView`)** for the zoomed waveform, overview strip, and M5 CQT piano roll, paired with **SwiftUI** (`NSHostingView`, `@Observable`) for the toolbar, stem mixer, M3 Chord Chart, and sheets. v1 ships zero `WKWebView` or JavaScript bundles.

| Target | Language | Responsibility & Dependency Boundary |
|---|---|---|
| `ShedCore` | Swift 6 | Domain models (`Codable`, `Sendable`), `.shed` I/O, MusicXML 4.0 `<harmony>` & MIDI writers, key/Roman math, undo. (`Foundation` only.) |
| `ShedDSP` | C++20 + `Accelerate` | `TimeStretcher` engines, multi-stem render callback, crossfader, 5-band EQ, M/S matrix, A440, CQT, mic stop detector, `SPSCQueue`. (Zero Swift/ObjC.) |
| `ShedAudio` | Swift 6 + Core Audio | `AVAudioEngine`/`AVAudioSourceNode`, duplex mic setup, BT HFP input check, `AVFoundation` decode & offline bounce, `CoreMIDI` learn. (`ShedCore`, `ShedDSP`.) |
| `ShedAnalysis` | Swift 6 + Core ML/MLX | `ModelDownloadManager`, `AnalysisActor`, `BeatTracker`, `ChordRecognizer`, `SectionSegmenter`, `StemSeparator`, `NoteTranscriber`. (`ShedCore`, `ShedDSP`.) |
| `ShedApp` | Swift 6 (AppKit/Metal/SwiftUI) | Document window, `MTKView` waveform & piano roll, SwiftUI toolbar/mixer/Chord Chart, `NSPrintOperation` PDF print, settings. |

### 3.2 Audio Graph & Real-Time Thread Rules

Separate `AVAudioPlayerNode`s cannot hold sub-millisecond phase alignment across 4 stems during live speed, pitch, or loop jumps. One C++20 `AudioTransportGraph::render` callback inside a single `AVAudioSourceNode` drives all active stems from one master `Int64` `sourceFrame` cursor. Decode active audio and stems into contiguous RAM buffers (16-bit PCM or float32; 5 min × 4 stereo stems at 48 kHz int16 is ~230 MB) or stream via a pre-allocated ring buffer (no `mmap` loop-pinning threads in v1). For **drum-locked pitch (`ST-02`)**, run every active stem through its own `TimeStretcher` instance with identical block/window latency at `speedRatio`; stems with `Follow Global Pitch = false` (`Drums` default) pass `pitchSemitones = 0` for sample-matched group delay.

**Five mandatory real-time audio-thread rules:**
1. **No heap activity:** Zero `malloc`, `new`, `free`, Swift COW copies, or ARC retain/release in render or mic callbacks; pre-allocate buffers in `prepare(maxFrames:sampleRate:)`.
2. **No locks or blocking:** Zero mutexes, `os_unfair_lock`, `DispatchQueue.sync`, ObjC message sends, Swift `actor` hops, file I/O, or logging.
3. **Lock-free crossing:** UI-to-audio uses `std::atomic` scalars or bounded `SPSCQueue<AudioCommand>`; audio-to-UI (`sourceFrame`, meters, restart triggers) uses `SPSCQueue<AudioTelemetry>` polled at display refresh.
4. **Click-free transitions:** `5 ms` equal-power crossfades on loop wraps and seeks; `10 ms` linear ramps on stem gain/mute/solo changes.
5. **Sanitizer verification:** Run `ShedDSPTests` with `-fsanitize=realtime` (RTSan) under Xcode `clang` if supported, otherwise Homebrew LLVM 20+ in CI.

### 3.3 Engine Protocols & Core AI Seam

- **`TimeStretcher` (C++ interface):** `prepare(sampleRate, channels, maxBlockFrames)`, `setSpeedAndPitch(speedRatio, semitones, preserveFormants)`, `latencyFrames()`, `process(...)`, `reset()`. Wraps `SignalsmithStretch`, `Bungee`, and Apple `AUTimePitch` in M1 so one flag swaps engines.
- **ML protocols (`Sendable` Swift):** `StemSeparator`, `BeatTracker`, `ChordRecognizer`, `NoteTranscriber`. On macOS 15+, bundled small models (`Beat This!`, `Basic Pitch`) run on `CoreML`, while separation runs via vendored `kylehowells/demucs-mlx-swift` (`MIT`, bundling `mlx.metallib`) benchmarked in M2 against Core ML `htdemucs` (`onnxruntime` + CoreML EP remains a fallback). Isolating inference behind these four protocols lets Shedcraft add `@available(macOS 27, *)` **Apple Core AI** (`torch.export`) runners later without touching domain or UI code.

### 3.4 Stem-Gated Mic Auto-Restart (`PR-01`, M4)

v1 scopes `PR-01` to **headphones or direct instrument/line input** (zero speaker bleed):
1. **Input hygiene:** Set `AVAudioInputNode.isVoiceProcessingEnabled = false` so macOS voice processing does not attenuate sustained notes. Warn if the selected input is a Bluetooth headset mic (which drops Bluetooth output from stereo A2DP to mono HFP) and recommend a built-in or USB mic.
2. **Expected-Activity Mask `E(t) in {0, 1}`:** Pre-compute a `50 Hz` RMS envelope per stem. For the muted/targeted stem, `E(t) = 1` where stem RMS exceeds an adaptive noise floor (`-40 dBFS` default) and `0` on rests (`E(t) = 1` across the loop when no stems exist).
3. **Arming & dropout:** Each loop pass starts unarmed and arms after `>= 2` distinct player note onsets. While armed and `E(t) = 1`, if player RMS stays below the silence floor—and is not a smooth, monotonically decaying sustain—for the hold window (`1.5` beats default, clamped `[450 ms, 1200 ms]`), fade playback over `80 ms`, play a `2-beat` tempo-matched count-in, and restart at `activeLoop.startFrame`.

### 3.5 Persistence Essentials & Single-Window UX

- **Persistence essentials:** All stored positions are primary-source `Int64` sample frames. User audio opens read-only (`O_RDONLY`) via security-scoped bookmarks + `SHA-256` (VBR formats decode to sample-indexed PCM on open). `Song.shed/` stores atomic `project.json` (`schemaVersion: 1`, `3 s` debounced autosave, `UndoManager`, no WAL/migrator in v1) and recomputable `cache/` (`NSURLIsExcludedFromBackupKey = true`); `isUserEdited`/`isUserLocked` edits survive re-analysis, and `SHA-256`-verified optional weights live in `~/Library/Application Support/Shedcraft/Models/<model-id>/` with `0` unsolicited network sockets. See [SPEC-APPENDIX.md](SPEC-APPENDIX.md) §A.1 for `ShedCore` types and §A.3 for all 12 persistence invariants, `.shed` tree, and `Models/registry.json` schema.
- **Original single-window UX:** (1) **Top Toolbar:** Play/Stop-to-Anchor, Bar/Beat/time readout, Speed (`25–200%`), Pitch/Tuning (`±12 st`, `±50¢`, `Snap to A440`), Metronome/Count-in, `Mic Auto-Restart` pill + input level dot. (2) **Form & Loop Strip:** full-song overview waveform with clickable `A/B/C` blocks and saved-loops shelf. (3) **Collapsible Left Sidebar:** 4-stem mixer (Gain, `M`, `S`, `Follow Pitch`, Bass `+8va`, `Download / Separate Stems`) + Master 5-band EQ and Mono/Karaoke. (4) **Main Vertical Split:** upper Metal Zoomed Waveform (draggable barlines, markers, inline chords, A–B handles) and lower switchable SwiftUI **Chord Chart** (section bar grid, Roman progression header, Concert/Roman/Nashville toggle) or M5 Metal **CQT Piano Roll**. (5) **Accessibility:** high-contrast Dark/Light Okabe-Ito palettes, visual count-in flash, `NSAccessibility` labels, and the canonical keyboard/MIDI pedal map in [SPEC-APPENDIX.md](SPEC-APPENDIX.md) §A.2.

---

## 4. Dependencies, Models & Licensing Summary

- **System & bundled code:** Apple SDKs (`CoreAudio`, `AVFoundation`, `Accelerate`, `CoreML`, `Metal`, `CoreMIDI`), `Signalsmith Stretch` (`MIT`), `Bungee` (`MPL-2.0` file-level copyleft, compatible with `Apache-2.0`/`MIT`), vendored `mlx-swift` + `kylehowells/demucs-mlx-swift` (`MIT`, bundling `mlx.metallib`), and first-party DSP MIR (`Apache-2.0`, chord templates calibrated only on `CC0` McGill Billboard + synthetic audio).
- **Bundled model weights (explicit permissive grants):** `Beat This! small0` (`MIT` code and weights, ~8.1 MB Core ML converted from official checkpoint via `Scripts/convert-beat-this.py`, with CPJKU training-audio notice) and Spotify `Basic Pitch` (`Apache-2.0` code and weights, ~742 KB official Core ML `.mlpackage`).
- **1-click optional user downloads only (never in Git or `.dmg`):** `HTDemucs v4` (`MIT` code; upstream weights license "not clear" / `MUSDB18-HQ` research-only, ~85 MB, pre-download personal/research-use disclosure) and optional `BTC-ISMIR19` (`MIT` code; unstated weights license, verified against Python reference before registry inclusion).
- See [SPEC-APPENDIX.md](SPEC-APPENDIX.md) §A.6 for the full license audit table and disqualified components (`GPL`/`AGPL`/`LGPL` and `NC`/unverified exclusions).

---

## 5. Milestones & Verification Gates

There is no infrastructure-only `M0`. Every milestone ships a runnable `Shedcraft.app` for the first tester, gated by CI checks.

### M1 — Practice Player & Time-Stretch Bake-Off (No ML)
- **Day-1 Spike:** Implement `TimeStretcher` for `Signalsmith Stretch`, `Bungee`, and `AUTimePitch`. Render randomized blind WAV triplets at `25%`, `50%`, and `70%` speed on 3 clips (drum groove, acoustic guitar, exposed vocal) and measure/report CPU load (`n=5`, mean ± sd). Tanner and the first tester pick the default (and optional scrub) engine; log choice, clip notes, and author in `docs/decisions-log.md`.
- **Deliverables:** `ShedCore`, `ShedDSP`, `ShedAudio`, `ShedApp` (macOS 15+, `arm64`); single-callback C++20 `AVAudioSourceNode`; `PB-01..06`, `PR-02`, `LF-01..02`; `Scripts/check-licenses.sh` CI gate (verified first against a known-positive mock `GPL-3.0` fixture).
- **Exit Gates:** All §1.1 checks for `PB-01..06`, `PR-02`, `LF-01..02`; 10-min looped soak with `0` Core Audio overload callbacks (`xruns`); RTSan pass on `ShedDSPTests`; full test suite passes under outbound-network sandbox denial (verified first against a known-positive socket attempt); independent `adversarial-reviewer` check on `.shed` persistence and source immutability. Measure and report (`n=5`, mean ± sd): cold launch time, 5-min FLAC open-to-play latency, single-stem DSP CPU %. **Human gate:** the first tester practices one real song for 20 min on a signed/notarized build (§6 Q1) and lists top 3 annoyances; fix all 3 before M2.

### M2 — 1-Click Demucs Stems & Drum-Locked Pitch Shift
- **Day-1 Spike:** Separate three 3–5 min songs with vendored `demucs-mlx-swift` (`htdemucs` 4-stem) vs self-converted Core ML `htdemucs`. Measure and report wall-clock time (`n=5`, mean ± sd, cold/warm), peak RSS, and per-stem null residual / `< 200 Hz` bass SDR vs upstream PyTorch FP32; choose one backend behind `StemSeparator` and log in `docs/decisions-log.md`.
- **Deliverables:** `ShedAnalysis`; `ModelDownloadManager` + `Models/registry.json` (pinned HTTPS URL, `SHA-256`, pre-download license sheet, resume/cancel, `Application Support`, `0` weights in Git/`.dmg`); background 4-stem split + seamless mix-to-stems switch; `ST-01` (incl. manual/cross-correlation external stem offset) and `ST-02`.
- **Exit Gates:** All §1.1 checks for `ST-01..02`; 10-min 4-stem shifted soak with `0` audio overloads; independent `adversarial-reviewer` check on model download verification and path handling. Measure and report (`n=5`, mean ± sd): 5-min 4-stem split time, peak RSS, 4-stem real-time DSP CPU %. **Human gate:** the first tester transposes a real song `-2 st` with drums locked, boosts a buried guitar/keyboard part, and confirms bleed/transient artifacts suit daily practice.

### M3 — Beats, Chords, Progression Map & Chord Chart Export
- **Deliverables:** `AN-01` (`Beat This! small0` Core ML conversion, editable barlines, meter changes), `AN-02` (`ChordViterbiDSP`, key estimator, optional `BTC` download), `AN-03` (`A/B/C` repetition sections), `NT-01` (SwiftUI Chord Chart, Roman progressions, inline chord edit, `NSPrintOperation` vector PDF, MusicXML 4.0 + MIDI export).
- **Exit Gates:** All §1.1 checks for `AN-01..03`, `NT-01`. Measure and report: full-track analysis wall-clock time (`n=5`, mean ± sd) and chord WCSR on CC0 McGill Billboard subset. **Human gate:** the first tester charts and exports chords for a song he is learning.

### M4 — Stem-Gated Mic Auto-Restart & Practice Polish
- **Deliverables:** `PR-01` (headphones/DI duplex input with `VoiceProcessingIO = false`, Bluetooth HFP mic warning banner, `50 Hz` stem Expected-Activity Mask `E(t)`, `>= 2`-onset arming, sustain-decay guard, hold timer, `80 ms` fade + count-in + loop restart, UI controls for target stem, dropout beats, count-in beats).
- **Exit Gates:** All §1.1 checks for `PR-01`. Measure and report: trigger-to-count-in latency (`n=10`, mean ± sd). **Human gate:** the first tester practices a loop hands-free via headphones or audio interface and tunes default hold/count-in thresholds.

### M5 — Basic Pitch Piano Roll, Release Packaging & Final v1 Sign-Off
- **Deliverables:** `SP-01` (Metal CQT piano roll + bundled official `Basic Pitch` Core ML on selected stem/range + raw/beat-quantized `.mid` export); final keyboard/VoiceOver pass; Developer ID signing + notarization script (`Scripts/package-dmg.sh`), `README.md`, generated `ThirdPartyNotices.md`.
- **Exit Gates:** All §1.1 checks for `SP-01`; `spctl --assess --type execute` passes on notarized `.app`/`.dmg`; full test suite passes offline; `0` binary weights `> 100 KB` outside explicit permissive bundled `.mlmodelc` packages. **Human gate:** Full v1 acceptance session with the first tester.

---

## 6. Open Questions for Tanner

Ordered by downstream impact (one-way setup and identity decisions first):

1. **Developer ID notarization for the first tester's M1–M5 builds (affects M1 CI immediately):** Ad-hoc builds are free locally, but Gatekeeper blocks downloaded `.dmg`s on the first tester's Mac without `xattr -cr` or System Settings bypasses; notarization needs Tanner's Apple Developer ID certificate (`USD 99/yr`) and App Store Connect API credentials. *Recommendation:* Enable **Developer ID signing and notarization in M1**.
2. **Repository license — `Apache-2.0` vs `MIT` (one-way once external PRs land):** `MIT` is shorter; `Apache-2.0` links cleanly with `MIT`, `BSD`, and `MPL-2.0` (`Bungee`) while adding an explicit patent grant and patent-litigation termination clause. *Recommendation:* Confirm **`Apache-2.0`**.
3. **Product name & identifiers — `Shedcraft` (`org.shedcraft.macos`, `.shed`) (one-way at v1 release):** `Shedcraft` has zero music/software collisions (physical garden-shed builders only; Appendix §A.4), whereas `Staffwright` and `PickupBar` have zero cross-industry hits. *Recommendation:* Keep **`Shedcraft`** (switch to `Staffwright` before M5 only if cross-industry uniqueness matters).
4. **`v1.x` synced score/tab viewer (`NT-02`) — `alphaTab` (`MPL-2.0`) vs `OSMD` (`BSD-3`):** `alphaTab` renders staff + tab, imports `.gp` + MusicXML, and has a sync cursor, but v1.9+ draws a small `alphaTab.net` credit on scores `> 10` bars or `> 2` tracks and plans a `CPAL-1.0` move (existing `MPL-2.0` releases stay `MPL-2.0`). `OSMD` has no badge but supports MusicXML only with weaker tab. *Recommendation:* Target a **pinned `MPL-2.0` `alphaTab`** release if the credit badge is acceptable; else **`OSMD`**.
5. **External `yt-dlp` helper (`LF-04`) timing — `v1` vs `v1.x`:** [DECISIONS.md](DECISIONS.md#L6) allows calling a user-installed `yt-dlp`, saving Terminal steps at the cost of external-process UI/error handling in v1. *Recommendation:* Defer `LF-04` to **`v1.x`** and keep v1 strictly local files (with a 3-line `yt-dlp` doc snippet).

---

## 7. Sources

- Local inputs: [DECISIONS.md](DECISIONS.md), 
- Transcribe! baseline & history: https://www.seventhstring.com/xscribe/overview.html · https://www.seventhstring.com/xscribe/history.html
- Time-stretchers: https://github.com/Signalsmith-Audio/signalsmith-stretch (`MIT`, `0.75–1.5x` guidance) · https://github.com/bungee-audio-stretch/bungee (`MPL-2.0`)
- Demucs & MLX Swift: https://github.com/adefossez/demucs · https://huggingface.co/adefossez/HTDemucs/discussions/1 · https://github.com/kylehowells/demucs-mlx-swift · https://github.com/ml-explore/mlx-swift
- MIR models: https://github.com/CPJKU/beat_this (`MIT` code & weights) · https://github.com/spotify/basic-pitch (`Apache-2.0` Core ML) · https://github.com/jayg996/BTC-ISMIR19 (`MIT` code, unstated weights)
- Apple WWDC26 Machine Learning / Core AI: https://developer.apple.com/wwdc26/guides/machine-learning/
- Open-source prior art: https://github.com/beyond009/prisjam · https://github.com/jacob-delgado/practicekit
- `v1.x` notation candidates: https://github.com/opensheetmusicdisplay/opensheetmusicdisplay (`OSMD`) · https://www.alphatab.net/docs/attribution (`alphaTab` v1.9+ attribution)
