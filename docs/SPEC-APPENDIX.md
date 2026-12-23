# Shedcraft Specification Appendix (v2 Reference)

*Reference material for the coding agent (`gpt-6.3-astra`). Read when implementing `ShedCore` types and persistence (§A.1, §A.3), keyboard/MIDI bindings (§A.2), post-v1 hooks (§A.4), user workflows (§A.5), or dependency/license checks (§A.6). Where anything here conflicts with [SPEC.md](SPEC.md), [SPEC.md](SPEC.md) governs.*

---

## A.1 Data Model Sketch (`ShedCore`, v1 Scope)

Keep domain types flat, `Codable`, `Sendable`, and anchored exclusively in primary-source sample frames (`Int64`). The coding agent owns exact field details provided the twelve invariants in §A.3 hold.

```swift
// SPDX-License-Identifier: Apache-2.0
import Foundation

public struct Project: Codable, Sendable, Identifiable {
    public static let currentSchemaVersion = 3
    public internal(set) var schemaVersion = Self.currentSchemaVersion
    public var id: UUID
    public var title: String
    public var createdAt: Date
    public var updatedAt: Date
    public var primarySource: AudioSourceRef
    public var separationModel = SeparationModel.four
    public var stems: [StemTrack] = []
    public var transport: TransportState = .init()
    public var conditioning: ConditioningState = .init()
    public var beatGrid: BeatGrid?
    public var sections: [SongSection] = []
    public var chords: [ChordEvent] = []
    public var keys: [KeySegment] = []
    public var markers: [Marker] = []
    public var savedLoops: [SavedLoop] = []
    public var chordDisplayMode: ChordDisplayMode = .concert
    public var practiceConfig: PracticeListenConfig = .init()
}

public struct AudioSourceRef: Codable, Sendable {
    public var displayName: String
    public var originalPathHint: String
    public var bookmarkData: Data?           // Security-scoped bookmark to read-only user file
    public var sha256: String
    public var sampleRate: Int               // e.g., 44100 or 48000
    public var channelCount: Int
    public var frameCount: Int64
    public var detectedTuningCents: Double   // Relative to A4 = 440.0 Hz
}

public struct TransportState: Codable, Sendable {
    public var speedRatio: Double = 1.0      // Clamped [0.25 ... 2.00]
    public var pitchSemitones: Int = 0       // Clamped [-12 ... +12]
    public var pitchCents: Double = 0.0      // Clamped [-50.0 ... +50.0]
    public var snapToA440: Bool = false
    public var anchorFrame: Int64 = 0
    public var activeLoopRange: ClosedRange<Int64>?
    public var loopEnabled: Bool = false
    public var metronomeEnabled: Bool = false
    public var countInBeats: Int = 2         // 0 = off, 1..4 beats
    public var speedTrainerEnabled: Bool = false
    public var speedTrainerStepPercent: Double = 5.0
    public var speedTrainerLoopsPerStep: Int = 3
    public var speedTrainerTargetRatio: Double = 1.0
}

public struct ConditioningState: Codable, Sendable {
    public enum ChannelMode: String, Codable, Sendable {
        case stereo, monoSum, leftOnly, rightOnly, centerCancelKaraoke
    }
    public var channelMode: ChannelMode = .stereo
    public var eqEnabled: Bool = false
    public var eq5BandGainsDB: [Float] = [0, 0, 0, 0, 0] // 80, 250, 1k, 4k, 12k Hz, [-15 ... +15 dB]
}

public struct StemTrack: Codable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case drums, bass, vocals, other, guitar, piano }
    public var id: UUID
    public var kind: Kind
    public var label: String
    public var generatorID: String           // "htdemucs_v4" or "external"
    public var cacheRelativePath: String     // "cache/stems/drums.wav"
    public var alignmentOffsetFrames: Int64 = 0
    public var gainDB: Double = 0.0          // [-96.0 ... +12.0]
    public var isMuted: Bool = false
    public var isSoloed: Bool = false
    public var followsGlobalPitch: Bool      // false when kind == .drums; true otherwise
    public var octaveUpMonitor: Bool = false // +12 st audition toggle for bass
}

public struct BeatGrid: Codable, Sendable {
    public var generatorID: String           // "beat_this_small0" or "manual"
    public var sourceSHA256: String
    public var meterNumerator: Int = 4
    public var meterDenominator: Int = 4
    public var beats: [BeatAnchor]
}

public struct BeatAnchor: Codable, Sendable {
    public var sourceFrame: Int64
    public var barNumber: Int                // 1-indexed (0 for pickup beats)
    public var beatInBar: Int                // 1-indexed
    public var isDownbeat: Bool
    public var isUserLocked: Bool = false
}

public struct SongSection: Codable, Sendable, Identifiable {
    public var id: UUID
    public var label: String                 // Defaults to "A", "B", "A'", user-renamable ("Verse 1")
    public var startFrame: Int64
    public var endFrame: Int64
    public var startBar: Int
    public var endBar: Int
    public var isUserEdited: Bool = false
}

public enum ChordDisplayMode: String, Codable, Sendable { case concert, roman, nashville }

public struct ChordEvent: Codable, Sendable, Identifiable {
    public var id: UUID
    public var startFrame: Int64
    public var endFrame: Int64
    public var barNumber: Int
    public var beatInBar: Double
    public var rootPitchClass: Int           // 0 = C ... 11 = B (stored un-transposed)
    public var quality: String               // "maj", "m", "7", "m7", "maj7", "dim", "m7b5", "sus4"...
    public var bassPitchClass: Int?
    public var isUserEdited: Bool = false
}

public struct KeySegment: Codable, Sendable, Identifiable {
    public var id: UUID
    public var startFrame: Int64
    public var endFrame: Int64
    public var tonicPitchClass: Int          // 0..11
    public var isMinor: Bool
}

public struct Marker: Codable, Sendable, Identifiable {
    public enum Tier: String, Codable, Sendable { case section, measure, beat }
    public var id: UUID
    public var tier: Tier
    public var label: String
    public var sourceFrame: Int64
}

public struct SavedLoop: Codable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var startFrame: Int64
    public var endFrame: Int64
}

public struct PracticeListenConfig: Codable, Sendable {
    public var targetStemID: UUID?           // nil = unmasked active across whole loop
    public var dropoutHoldBeats: Double = 1.5
    public var countInBeats: Int = 2
    public var silenceThresholdDBFS: Float = -42.0
}
```

---

## A.2 Canonical Keyboard & Foot-Pedal Shortcut Map

Single shortcut specification for Shedcraft v1 (zero duplicate bindings). Single-letter keys stay active in the document window except while a text field holds editing focus; `CoreMIDI` pedals fire unconditionally regardless of focus.

| Action | Default Key | MIDI Pedal Preset ("3-Pedal Trio") |
|---|---|---|
| Play / Stop & Return to Anchor | `Space` | **Pedal 2** (Middle) |
| Play / Pause in Place | `Shift+Space` | — |
| Rewind to Anchor | `Return` | **Pedal 1** (Left) |
| Set Anchor at Current Playhead | `W` | — |
| Step Back 1 Bar / Forward 1 Bar (moves anchor) | `[` / `]` | **Pedal 3** (Right = Forward 1 Bar) |
| Loop Previous Section / Next Section | `Option+[` / `Option+]` | Bindable via MIDI Learn |
| Set Loop Start (`A`) / Set Loop End (`B`) at Playhead | `I` / `O` | Bindable via MIDI Learn |
| Toggle Active Loop On / Off | `L` | Bindable via MIDI Learn |
| Speed `-5%` / `+5%` (`Option` for `±1%`) | `-` / `=` (`Option+-` / `Option+=`) | Bindable via MIDI Learn |
| Reset Speed to `100%` | `0` | — |
| Pitch `-1 st` / `+1 st` (`Option` for `±5¢`) | `;` / `'` (`Option+;` / `Option+'`) | — |
| Reset Pitch to `0 st, 0¢` | `\` | — |
| Toggle `Drums` Follow-Pitch Lock | `Cmd+Shift+D` | — |
| Solo Stem `1..6` (`Drums`, `Bass`, `Vocals`, `Other`, `Guitar`, `Piano`) | `Cmd+1` .. `Cmd+6` | Bindable via MIDI Learn |
| Mute Stem `1..6` (`Drums`, `Bass`, `Vocals`, `Other`, `Guitar`, `Piano`) | `Option+1` .. `Option+6` | Bindable via MIDI Learn |
| Toggle `+8va` Bass Audition | `Cmd+8` | — |
| Drop / Tap Measure Marker | `M` | — |
| Drop / Tap Beat Marker | `B` | — |
| Drop Section Marker | `Shift+M` | — |
| Toggle Metronome / Toggle Count-In | `K` / `Shift+K` | — |
| Edit Chord Symbol at Playhead / Beat | `Cmd+K` | — |
| Show / Hide Chord Chart Pane | `C` | — |
| Show / Hide CQT Piano Roll Pane (M5) | `P` | — |
| Arm / Disarm Mic Auto-Restart (M4) | `Cmd+Shift+L` | Bindable via MIDI Learn |
| Manual Loop Restart with Count-In | `Backspace` | Bindable via MIDI Learn |
| Open Export Sheet (Audio / MusicXML / MIDI / PDF) | `Cmd+E` | — |

*(Standard macOS shortcuts `Cmd+O`, `Cmd+S`, `Cmd+Z`, `Cmd+Shift+Z`, `Cmd+P`, and `Cmd+,` keep system behavior.)*

---

## A.3 Persistence Invariants, `.shed` Package Layout & Model Registry

### Twelve Data & Persistence Invariants

1. Persisted positions (`BeatAnchor`, `SongSection`, `ChordEvent`, `Marker`, `SavedLoop`) are primary-source sample frames (`Int64`), never stretched seconds.
2. Source audio opens read-only (`O_RDONLY`) via security-scoped bookmarks + `SHA-256`; Shedcraft never mutates user audio files.
3. VBR formats (`MP3`, `M4A`) decode to sample-indexed PCM on open so seeking to `sourceFrame` is exact.
4. Projects are macOS directory packages (`Song.shed/`) holding `project.json` (`schemaVersion: 3`) and recomputable `cache/` (`NSURLIsExcludedFromBackupKey = true`).
5. Saves use a temporary file and atomic rename, debounced autosave (`3 s` idle), and `UndoManager`. A format upgrade preserves the previous JSON before replacing it.
6. Cached stem WAVs (`cache/stems/*.wav`) match exact `primarySource.frameCount` and `sampleRate`.
7. Cached analysis outputs record `generatorID` and input `SHA-256`; user-edited chords, sections, and locked barlines (`isUserEdited` / `isUserLocked`) survive re-analysis.
8. Concert tuning snap (`pitchCents = -detectedTuningCents`) applies in the render graph without altering stored `sourceFrame`s or concert `ChordEvent` roots.
9. Display chord transposition is derived dynamically from `(ChordEvent, KeySegment, pitchSemitones)`.
10. Downloadable weights live in `~/Library/Application Support/Shedcraft/Models/<model-id>/`, verified by `SHA-256` against `Models/registry.json` before activation.
11. Deleting all downloaded weights leaves M1 playback, bundled `Beat This!`, DSP chords/sections, Chord Chart export, mic auto-restart, and bundled `Basic Pitch` operational.
12. The app opens `0` network sockets except for model downloads in `ModelDownloadManager` (at import) and the YouTube tools the user starts.

### Project Package (`UTType("org.shedcraft.project")`, conforms to `com.apple.package`)

```text
SongName.shed/
├── project.json                 # Current state (schemaVersion: 3)
├── project-v2.json              # Original metadata after an upgrade in place
└── cache/                       # NSURLIsExcludedFromBackupKey = true; safe to delete & rebuild
    ├── peaks.bin                # Multi-resolution float16 min/max waveform peaks
    ├── cqt.bin                  # Cached CQT frames for M5 piano roll (created on demand)
    └── stems/
        ├── drums.wav            # 16-bit or 24-bit PCM WAV, exact frameCount of primarySource
        ├── bass.wav
        ├── vocals.wav
        ├── other.wav
        ├── guitar.wav           # Optional six-part mix
        ├── piano.wav            # Optional six-part mix
        └── envelopes.bin        # 50 Hz float32 RMS curves per stem for M4 Expected-Activity Mask
```

### Project compatibility

`Project.currentSchemaVersion` changes when an older app could misinterpret or
discard saved work. It is independent of the app version. Read the top-level
integer before decoding the body. Keep the version key stable across formats.

| Format | Reader behavior |
| --- | --- |
| 1 | Development builds used several incompatible layouts. Direct the user to the original build. |
| 2 | Read 0.1.0 and preview files in memory. Missing Auto and section fields keep their legacy behavior. |
| 3 | Read 0.1.1 files in memory: Auto layouts, section edits and loop linkage. Every beat is steady. |
| 4 | Read and write Auto layouts without Other, passages with no steady beat, and doubled or halved beats. |
| Later | Ask the user to update. Preserve the package, including library and recovery copies. |

All reads go through `ProjectDocument` in `PackageStore.swift`. Add a decoding
path for each supported schema when bumping the version. For incompatible
fields, decode the old shape explicitly before constructing a current project.
Conversions must preserve IDs and sample positions, pass validation and give
the same result on every read for conflict checks. Keep a fixture produced by
the previous release in `Tests/Fixtures` and run `swift test --filter ProjectFormatTests`.

On the first save in place, preserve the previous metadata next to
`project.json`. Existing identical backups are reused. A different previous
revision gets a unique suffix. The package continues to share its cached audio.
To restore, duplicate the package and replace `project.json` in the duplicate
with the desired backup. Later edits are absent from that snapshot.

### Downloadable Model Manifest (`Models/registry.json` — zero weight binaries in Git)

```json
{
  "registryVersion": 1,
  "models": [
    {
      "id": "htdemucs_v4_4stem",
      "displayName": "HTDemucs v4 (4-Stem Separation)",
      "url": "https://<pinned-release-url>/htdemucs_v4_f16.safetensors",
      "sha256": "<64-hex-sha256>",
      "sizeBytes": 89128960,
      "codeLicense": "MIT",
      "weightsLicenseSummary": "Upstream Demucs weights license is unstated ('not clear' per upstream README; trained on research-only / CC BY-NC-SA MUSDB18-HQ). Downloaded optionally for personal/research use.",
      "upstreamURL": "https://github.com/adefossez/demucs"
    }
  ]
}
```

---

## A.4 Deferred Backlog (`v1.x`, `v2`, `Later`) & Naming Collision Notes

| Target | ID | Feature | Notes |
|---|---|---|---|
| `v1.x` | `NT-02` | Recording-synced score & tab viewer | MusicXML / Guitar Pro via `alphaTab` (`MPL-2.0`) or `OSMD` (`BSD-3`), synced to `BeatGrid` ([DECISIONS.md](DECISIONS.md#L10)). |
| `v1.x` | `PB-09` | Synced variable-speed video pane | `AVFoundation` `.mp4`/`.mov` locked to `sourceFrame` with edge-drag crop onto hands. |
| `v1.x` | `SP-02` | Short-slice FFT spectrum & keyboard | `< 2 s` slice peak inspection over `C1–C7` keyboard with click-to-audition reference tones. |
| `v1.x` | `SP-03` | Narrowband band-pass scrub | `Option`-drag pitch band in Piano Roll to solo a frequency register on dense voicings. |
| `v1.x` | `LF-03` | Transcribe! `.xsc` read-only importer | Migrate markers, saved loops, tuning offset, and text blocks from `.xsc` files. |
| `v1.x` | `LF-04` | External user-installed `yt-dlp` helper | Invoke user `/opt/homebrew/bin/yt-dlp` via explicit `argv` (zero bundled downloader code). |
| `v1.x` | `PR-07` | Rolling practice take ring buffer & A/B | Pre-allocated 3-pass mic buffer to audition last pass vs target stem; Sparkle 2 updater. |
| `v1.x` | `NT-04` | Timed lyric / text blocks | Bar-anchored text/lyric lane imported or typed alongside chord blocks. |
| `v2` | `NT-03` | Integrated notation & guitar tab editor | Step-time/MIDI entry, key-aware enharmonics, fretboard solver, blended synth ([DECISIONS.md](DECISIONS.md#L10)). |
| `Later` | `PR-03..06` | Wake words, knocks, heatmaps, Earned Tempo, Wait Mode | `SFSpeechRecognizer` wake words, double-knock triggers, stumble heatmaps, mastery speed steps, online-DTW (`pymatchmaker`) Wait Mode. |

**Name candidates checked (2026-12-13):** Search template validated first against 6 known-positive collisions (`Earshed`, `Headchart`, `Shedloop`, `Stavecraft`, `EarBench`, `Pinblock`, all disqualified). **Shedcraft** *(working choice)*: zero music/audio/software hits (physical garden-shed builders only). **Staffwright**: zero hits across industries. **PickupBar**: zero app hits (`Pickup Music` lesson site exists). **Chartbench**: academic LLM chart benchmark only. **BarCue**: billiard cues only.

---

## A.5 Core User Workflows

**Workflow 1 — Practice a hard section hands-free in another key:**
1. Open a local song file; waveform playback starts immediately while background analysis maps beats, chords, and sections.
2. Click `Download Stem Model` once (if not installed) to separate `Drums`, `Bass`, `Vocals`, and `Other` in the background.
3. Click a section block on the form strip to loop it, set speed to `65%`, and shift pitch `-2 st`; drums remain at original pitch while harmonic stems shift in phase.
4. Boost the target stem to learn the part by ear, then mute it to play its slot through headphones or an audio interface.
5. Enable `Mic Auto-Restart` and play along; stopping mid-phrase triggers an `80 ms` fade, a tempo-matched count-in, and a restart from bar 1 of the loop.

**Workflow 2 — Map a song's chords, progressions, and form:**
1. Open a track, review detected tuning, tempo, meter, key, and `A/B/C` sections, and click `Snap to A440` if off concert pitch.
2. Play through downbeat markers, dragging bar 1 or any drifted barline into place to lock the grid.
3. Switch to **Chord Chart** to read bar-aligned chords grouped by section with Roman-numeral progression headers (`A: i – VI – III – VII`).
4. Double-click any section header to rename it (`Verse`, `Chorus`) or edit misheard chord symbols inline.
5. Print a vector PDF lead chart or export **MusicXML 4.0** and **MIDI** into MuseScore.

---

## A.6 Dependency, Model Licensing & Disqualified Components

| Component | Role | Code License | Weights / Training-Data License | Distribution & Notes |
|---|---|---|---|---|
| Apple SDKs (`CoreAudio`, `AVFoundation`, `Accelerate`, `CoreML`, `Metal`, `CoreMIDI`) | Audio I/O, `AUTimePitch`, `vDSP`, ANE/GPU inference, MIDI | macOS SDK | System-provided | **System** (`0 MB` bundle cost). |
| `mlx-swift` + `demucs-mlx-swift` | Metal tensor runtime & Swift HTDemucs port (`kylehowells/demucs-mlx-swift`) | `MIT` | N/A (reads downloaded weights) | **Bundled** (vendor & pin commit; package `mlx.metallib`); M2 benchmark vs Core ML. |
| First-Party DSP MIR | A440, `ChordViterbiDSP`, Krumhansl key, chroma SSM + Foote sections | `Apache-2.0` | Calibrated on `CC0` McGill Billboard + synthetic audio | **Bundled** offline chords, key, and `A/B/C` sections (`0` downloads). |
| `Beat This!` (`small0`) | Variable-tempo beat & downbeat tracking (no DBN) | `MIT` | **Explicit `MIT` grant** (CPJKU copyrighted-audio disclaimer) | **Bundled** (`~8.1 MB` FP32 to Core ML via `Scripts/convert-beat-this.py`); include notice. |
| `Basic Pitch` | Polyphonic note + pitch-bend contour detection (`SP-01`) | `Apache-2.0` | **Explicit `Apache-2.0` grant** (trained partly on `NC` MAESTRO/MedleyDB) | **Bundled** (`~742 KB` official Core ML `.mlpackage` from `spotify/basic-pitch`). |
| `HTDemucs v4` (`htdemucs_6s`) | 6 stems including guitar and piano | MIT | Unclear per maintainer | [Optional download](six-stem.md). |
| `HTDemucs v4` (`htdemucs`) | 4-stem separation (`drums`, `bass`, `vocals`, `other`) | `MIT` | **Unclear** (README "not clear"; `MUSDB18-HQ` research-only/`NC`) | **1-Click Optional Download ONLY** (`~85 MB`); show personal/research-use sheet. |
| `BTC` (`BTC-ISMIR19`) | Optional large-vocabulary transformer chords (`AN-02`) | `MIT` | **Unstated** (`CC BY-NC-SA` Isophonics + UsPop/RWC labels) | **1-Click Optional Download ONLY**; verify vs Python reference before registry entry. |

**Disqualified or deferred components:**
- **Excluded for `GPL` / `AGPL` / `LGPL` conflict:** `Rubber Band` (`GPL-2.0+` / commercial), `Essentia` (`AGPL-3.0`), `YourMT3` (`GPL-3.0`), `LilyPond` (`GPL-3.0`), `Chordino` / `chord-extractor` (`GPL`), `Verovio` (`LGPL-3.0`), `GStreamer` (`LGPL-2.1+`).
- **Excluded from v1 for `NC` weights, unclear provenance, or heavy porting:** `SongFormer` (`CC-BY-4.0` code + `MuQ` `CC-BY-NC-4.0` weights), `All-In-One` (unstated weights + `madmom` `CC-BY-NC-SA` + `NATTEN`), `BS-RoFormer` community checkpoints (conflicting `MIT` vs `CC-BY-NC-SA` labels), `ChordFormer` (paper only, no public weights), `autochord` (unmaintained TensorFlow), `VexFlow 5` (deferred; use `alphaTab` or `OSMD` in `v1.x`), `Sparkle 2` (defer until second public release), and bundled `yt-dlp`.
