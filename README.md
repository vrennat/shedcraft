<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Resources/Brand/logos/lockup-reverse.svg">
  <img src="Resources/Brand/logos/lockup.svg" alt="Shedcraft" width="320">
</picture>

Learn songs by ear.

An offline music practice player for Apple Silicon, macOS 26+. Apache-2.0.

With Xcode 26+ selected, run from the repository root.

```sh
swift test
xcodebuild -project Shedcraft.xcodeproj -scheme ShedApp -derivedDataPath .build/Xcode CODE_SIGNING_ALLOWED=NO build
open .build/Xcode/Build/Products/Debug/Shedcraft.app
```

The checked-in project shares the SwiftPM sources. After changing project.yml
or adding source files regenerate with XcodeGen 2.49 (`xcodegen generate`).

## Practice

Open a local recording with Command-O. Click either waveform to move the tape
anchor. Drag to create a loop of at least 50 ms, drag its edges to adjust it, or Shift-drag to scrub.
Pinch the main waveform or use the zoom slider. Space plays or stops at the
anchor. Shift-Space pauses in place. I and O set loop points, L toggles looping,
and Backspace restarts with the selected count-in. B taps the tempo and adds
a beat marker. M adds a bar and Shift-M adds a section. The manual grid defaults
to four beats per bar. See [the shortcut map](docs/SPEC-APPENDIX.md#a2-canonical-keyboard--foot-pedal-shortcut-map)
for the transport controls.

Connect MIDI devices before opening a track. Choose an action in MIDI learn and
press a note or controller. Bindings persist across projects. They stay active
during text entry. Keyboard shortcuts yield to the text editor.

Command-S creates a new .shed package and enables autosave after three seconds
of inactivity. Edits also create a recovery copy before the first save
and between autosaves. After a crash, choose Recover on launch and save
the recovered copy as a new project. Keep the source recording. If access
is lost, select it again. Shedcraft checks its SHA-256 and decoded format.
Save a Copy preserves a separate project after a conflict.
Command-E offers audio, chart and detected-note formats. Export audio to a **new** WAV or M4A
path. The active trainer speed applies during playback. The click, count-in and reference tone are monitor-only.

## Hands-free practice

Use headphones or a direct instrument input. Choose the input in macOS Sound
settings. A Bluetooth headset mic can switch playback to mono. Prefer the
built-in mic or a USB interface.

1. Play an A–B loop. In the sidebar choose the part you are practicing.
   A single muted part is the initial target. **Whole loop** works without
   stems or downloads, but cannot recognize rests in the missing part.
2. Turn on **Mic Auto-Restart** with Command-Shift-L or a learned MIDI pedal.
   Allow microphone access. The dot fills when the loop detects input.
3. Play two distinct notes to arm each pass. Stop mid-phrase and the loop
   fades, counts you in and returns to A. Adjust **Dropout** (1.5 beats,
   limited to 450–1200 ms) and **Restart count-in** (2 beats) in the sidebar.
   The manual count-in stays independent.

Turn the mic off with the same shortcut. Projects remember your settings
and always open with the mic off. Shedcraft neither saves nor sends mic audio.

## Beats and chord charts

Set the meter, tap a tempo and place bar one, or choose **Detect Beats** to
use Beat This! after an optional download. Drag a barline on the numbered
ruler above the zoomed waveform to lock it. Locked bars appear in orange.
Use `[` and `]` to step by bar.

Choose **Analyze Chords & Sections** to chart the original mix on the current
grid. This works offline with a manual grid. Run it again after changing the
timing. Click a section above the overview to loop it. `Option+[` and `Option+]`
move the loop between sections.

Press C to show or hide the chart. Choose Concert, Roman or Nashville, and
set the key if needed. Click a chord or press Command-K at the playhead.
Type a Concert symbol at the current transposition (for example Ebm7, C/E
or N.C.). Return saves, Escape cancels and Command-Z undoes. Edit a section
name in its header and press Return. Reanalysis preserves committed edits.

Command-P prints the chart. Command-E offers a vector PDF in the displayed
notation, MusicXML 4.0 with chord symbols and rehearsal marks, or MIDI with
chord notes, tempo changes and section markers. Choose a new file. MusicXML
and MIDI use transposed Concert pitch. Chart exports cover the full song
at source timing regardless of practice speed.

## Piano roll and note export

Press P to switch to the piano roll or hide it. C switches back to the chart.
Choose the original or an aligned stem. Blue shows tuned constant-Q energy
from A0 to C8 at source pitch. The roll shares the waveform’s barlines, zoom,
seek and loop gestures. Use the VoiceOver Actions menu to step by bar.

Turn on Loop to transcribe A–B only. Otherwise **Detect notes** uses the
whole source. On first use, review the Basic Pitch license and choose
**Download model**. The app verifies the pinned Spotify archive and runs
Core ML locally. The spectrogram works without it. Yellow traces show
detected notes and pitch movement. VoiceOver reads sounding note names.
Results stay in memory for that source and range. Export before closing.

Choose **Export MIDI** or Command-E. Raw MIDI preserves timing at 120 BPM.
Beat-quantized MIDI snaps to the current grid and follows tempo changes.
Both start at the selection origin, preserve trailing rests and use source
note numbers. Pitch curves are visual only. Choose a new destination.

## YouTube practice

Use File → Practice with YouTube (Command-Y). Paste an HTTPS video link and
choose Load video. This opens YouTube’s official online player in a separate
window. YouTube controls availability, seeking precision and playback rates
within 0.25–2×. Use Space, I, O, L, M and Backspace for playback, boundaries,
looping, markers and restart. Set a count-in and tempo for restarts. Markers
are temporary. A–B loops can have a gap while YouTube seeks.

Use headphones and a hardware microphone. With a loop enabled, Command-Shift-L
arms mic restart. Two attacks followed by 0.8 seconds of quiet restart the
loop without stem gating. Only input levels drive this control. Shedcraft
never captures or stores YouTube media. For waveform, pitch, stems, drum lock,
beat or chord analysis, open a local recording you have rights to use.
The [yt-dlp helper](https://github.com/yt-dlp/yt-dlp) is external.

## Stems and pitch

Settings selects the stretch engine for new recordings. The sidebar changes it
on this song, including during a loop. Projects remember the selection.
Signalsmith is the default. Bungee and Apple's AUTimePitch are alternatives.

Use **Import stem** to load each part into Drums, Bass, Vocals or Other.
Auto-align searches two seconds either side of the original timing.
Enter an offset in source frames to adjust it manually. Positive values
delay the stem. **Play original mix** bypasses the mixer. Exports follow
the selected mix, including the bass octave and pitch locks.

**Separate Stems** uses an optional HTDemucs download. Review the license
sheet before downloading. A retry after a network interruption resumes at
the last complete range. Cancel discards the partial download. See the
[installed-model measurements](docs/m2-verification.md) for timing and
memory use. No weights ship in the app. Imported parts and the practice player work without a model.

| Shortcut | Action |
|---|---|
| Command-1 through 4 | Solo drums, bass, vocals or other |
| Option-1 through 4 | Mute the corresponding part |
| Command-Shift-D | Toggle Follow Global Pitch for drums, initially off |
| Command-8 | Toggle bass up one octave |

Keep external stem originals. The project cache holds aligned WAVs and
waveform peaks. If stem files are missing, the player uses the original
recording until you separate again or reimport the missing parts.

The development diagnostics controls are in Settings. This build has a no-op
telemetry client.

## Verification and packaging

```sh
scripts/check-licenses.sh
scripts/test-offline.sh
scripts/test-dsp.sh --rtsan
```

The offline runner checks for an explicit socket denial before running Swift
Testing and the C++ render probe. Use `--already-restricted` inside an existing
outbound-denied sandbox. RTSan requires a compatible Clang or Homebrew LLVM 20+.
See the [M1 results and manual checks](docs/m1-verification.md),
[M2 results](docs/m2-verification.md), [M3 results](docs/m3-verification.md),
[M4 results](docs/m4-verification.md), [M5 results](docs/m5-verification.md) and [blind listening protocol](docs/bakeoff.md).

Run `scripts/package-dmg.sh` without release variables for an ad-hoc signed local
image in .build/distribution. Move an existing image before rerunning. For an
authorized release, SHED_DEVELOPER_ID selects a Developer ID Application
identity and SHED_NOTARY_PROFILE selects a stored notarytool keychain profile.
Supplying both submits the app and disk image to Apple, staples each ticket
and checks Gatekeeper. Regenerate the notices after registry changes with
`scripts/generate-notices.sh > ThirdPartyNotices.md` after editing the static
credits in `scripts/notices-base.md` as needed.
Keep credentials outside the repository.
