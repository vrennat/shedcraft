<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Resources/Brand/logos/lockup-reverse.svg">
  <img src="Resources/Brand/logos/lockup.svg" alt="Shedcraft" width="320">
</picture>

Learn songs by ear.

An offline music practice player for Apple Silicon, macOS 26+. Apache-2.0.

Shedcraft is early. Expect breaking changes to the project file format and
settings between versions; older projects may not open.

With Xcode 26+ selected, run from the repository root.

```sh
swift test
xcodebuild -project Shedcraft.xcodeproj -scheme ShedApp -derivedDataPath .build/Xcode CODE_SIGNING_ALLOWED=NO build
open .build/Xcode/Build/Products/Debug/Shedcraft.app
```

The checked-in project shares the SwiftPM sources. After changing project.yml
or adding source files regenerate with XcodeGen 2.49 (`xcodegen generate`).

## Opening a song

An empty window shows a link field and the songs you opened before. Paste a
YouTube link into the field to download it (see [YouTube songs](#youtube-songs)),
use Choose file…, or drop a recording or project anywhere on the window.

Every song you open is remembered, saved or not: its beats, chords, sections and
stems, and how you left it (loop, saved loops, speed, pitch, mix and position).
Each row shows the song's waveform with the loop you were practicing, its key,
tempo and length, and where you left off. Click a row to open the song as you
left it, or its play button to open it and start playing. Reopening a known
recording restores everything without analyzing it again. If its import was cut
short, the rest of it runs again; a tempo or bar one you set by hand is kept. A song whose file has moved out of reach is
listed as not found. Remove a row with its × button or the context menu; this
forgets the library's copy of the song's state and never touches your files.

The library lives in `~/Library/Application Support/Shedcraft/Library`. Debug
and `swift run` builds use `Library (development)` next to it, tests use a
temporary folder, and `SHED_LIBRARY=/absolute/path` picks another location.
Entries from an older format, or ones that cannot be read, are skipped; a
song's stored state that cannot be read is moved to `Set aside` there, not
deleted. If the library cannot be written, for example on a full disk, the song
counts as unsaved until a later write succeeds: Shedcraft says so, keeps a
recovery copy, and asks to save it as a project before closing or quitting.

## Practice

Open a local recording with Command-O. Click either waveform to move the tape
anchor. Drag to create a loop of at least 50 ms, drag its edges to adjust it, or Shift-drag to scrub.
Space plays or stops at the
anchor. Shift-Space pauses in place. I and O set loop points, L toggles looping,
and Backspace restarts with the selected count-in unless a roll note is selected. B taps the tempo and adds
a beat marker. M adds a bar and Shift-M adds a section. The manual grid defaults
to four beats per bar. See [the shortcut map](docs/SPEC-APPENDIX.md#a2-canonical-keyboard--foot-pedal-shortcut-map)
for the transport controls.

Connect MIDI devices before opening a track. Choose an action in Settings → MIDI learn and
press a note or controller. Bindings persist across projects. They stay active
during text entry. Keyboard shortcuts yield to the text editor.

A recording you have not saved as a project keeps its state in the library,
so closing it never asks to save. Command-S creates a new .shed package and
enables autosave after three seconds of inactivity; from then on the project
holds the state and takes the recording's place in the list. Edits to a
project also create a recovery copy between autosaves, and closing a project
with unsaved edits asks first. After a crash, choose Recover on launch and save
the recovered copy as a new project. Keep the source recording. If access
is lost, select it again. Shedcraft checks its SHA-256 and decoded format.
Save a Copy preserves a separate project after a conflict.
Command-E offers audio, chart and detected-note formats. Export audio to a **new** WAV or M4A
path. The active trainer speed applies during playback. The click, count-in and reference tone are monitor-only.

## Hands-free practice

Use headphones or a direct instrument input. Choose the input in macOS Sound
settings. A Bluetooth headset mic can switch playback to mono. Prefer the
built-in mic or a USB interface.

1. Play an A–B loop. Open the arrow beside **Mic Auto** in the loop bar and choose the part you are practicing.
   A single muted part is the initial target. **Whole loop** works without
   stems or downloads, but cannot recognize rests in the missing part.
2. Turn on **Mic Auto-Restart** with Command-Shift-L or a learned MIDI pedal.
   Allow microphone access. The dot fills when the loop detects input.
3. Play two distinct notes to arm each pass. Stop mid-phrase and the loop
   fades, counts you in and returns to A. Adjust **Dropout** (1.5 beats,
   limited to 450–1200 ms) and **Restart count-in** (2 beats) in the same popover.
   The manual count-in stays independent.

Turn the mic off with the same shortcut. Projects remember your settings
and always open with the mic off. Shedcraft neither saves nor sends mic audio.

## Timeline

- Drag the numbered ruler down to zoom in and up to zoom out. Drag sideways
  in the same gesture to pan. Click to seek.
- Drag the overview box to move the window. Drag either edge to resize it.
- Scroll horizontally or vertically to pan. Pinch or hold Command or Option
  while scrolling to zoom around the pointer.
- Command-Plus and Command-Minus zoom at the playhead, or at the center if the
  playhead is offscreen. Z fits A–B and X restores the previous window.
- F toggles Follow. Panning pauses it until you play again or press F.

## Beats and chord charts

Set the meter, tap a tempo and place bar one, or choose **Analyze > Detect Beats** to
use Beat This! after an optional download. Shift-drag a barline on the numbered
ruler above the zoomed waveform to lock it. Locked bars appear in orange.
Use `[` and `]` to step by bar.

Importing a song finds its beats, chords, sections and stems. The **Analyze**
menu runs any of these again. **Analyze Chords & Sections** charts the song on
the current grid.
Chord analysis uses Bass and Other, plus Guitar and Piano for six-part mixes.
It falls back to the recording when a required part is missing or imported. This works offline with a manual grid. Run it
again after changing the timing. Click a section above the overview to loop it. `Option+[` and `Option+]`
move the loop between sections.

Press C to show or hide the chart. Choose Concert, Roman or Nashville, and
use the Key menu to change the current section, key segment or whole song.
Click a key in the chart to edit that segment, or right-click a section name
to set its key. Roman and Nashville follow those changes. Section headings
show the progression in the selected notation. A count such as ×4 means four
passes, and = Intro means the same progression appeared in the intro.
Click a bar to play from it. Double-click a chord, or
press Command-K at the playhead, to correct it: type a Concert symbol at the
current transposition (for example Ebm7, C/E or N.C.) or pick a variant. Return
saves, Escape cancels and Command-Z undoes. Double-click a section name to
rename it. Reanalysis preserves committed edits.

Option-Command-Plus and Option-Command-Minus in the View menu make the chart's
text larger or smaller, and Option-Command-0 returns to the default. (Command-Plus
and Command-Minus zoom the waveform.) Rows hold as many bars as fit with every
chord at that size, so a smaller window or larger text shows fewer bars per row
rather than shrinking the chords. Drag the line between the waveform and the
chart, notation or piano roll, or the top edge of the equalizer, to resize them. The chart
size and both splits are kept for every song across launches, and a split saved
in a large window is held to what fits in a smaller one.

Command-P prints the chart. Command-E offers a vector PDF in the displayed
notation, MusicXML 4.0 with chord symbols and rehearsal marks, or MIDI with
chord notes, tempo changes and section markers. Choose a new file. MusicXML
and MIDI use transposed Concert pitch. Chart exports cover the full song
at source timing regardless of practice speed.

## Piano roll, notation and note export

Press **P** for the piano roll, **N** for notation or **C** for the chart.
Press the same key again to hide the view. Use the part buttons to show
the original recording, aligned stems or a combination. Note detection
runs locally in the background for the parts you show.

In the roll, click a note to select it. Drag to move it, drag its right edge
to resize it, or press Delete to remove it. Escape clears the selection.
Double-click or Option-click empty space to add an eighth note. Show just
one part to target it when adding notes. Edits snap to sixteenths on the
local beat grid. Command-Z undoes one edit at a time. The project keeps
each edited part through analysis. **Analyze → Retranscribe Visible Parts**
replaces those parts when the new transcription succeeds.

The roll shares the waveform’s ruler, playhead and navigation. Drag empty
space to set a loop. Drag or scroll on the piano keys to move vertically.
Pinch or Command/Option-scroll there to zoom. Double-click the keys or
choose **Fit keys** to reset. VoiceOver reads sounding notes.

Notation follows playback and marks the active loop. Click the score to
seek. The staff shows the recording’s pitches and chords. Guitar and bass
tab use standard tuning and up to 24 frets when all shown pitches fit.
The numbers suggest one fingering. A × marks a chord that cannot fit on
separate strings.

Choose **Export** in either view or use the Notes formats in Command-E.
MusicXML includes the staff and chords. Raw MIDI preserves timing at
120 BPM. Beat-quantized MIDI snaps to beats and follows tempo changes.
All three use source pitch and clip to the active A–B loop, including
notes held over its boundaries. Turn off Loop for the whole recording.
Choose a new destination.

## YouTube songs

Install yt-dlp and a JavaScript runtime once (`brew install yt-dlp deno`).
Shedcraft bundles neither. Paste an HTTPS video link into the field on the
opening screen, or use File → Add from YouTube (Command-Y) and choose Download. The audio is saved to `Music/Shedcraft`
and opens like any local recording, with the waveform, markers, pitch, stems
and analysis. Live streams are not supported. YouTube's terms restrict
downloading; use only recordings you have the right to download.

## Tempo

A newly opened recording gets a tempo and a first downbeat estimated without a
model. The estimate assumes a steady tempo and can be off by half or double,
or place the downbeat on the wrong beat. Drag or click the BPM value, use manual
tempo, or run Detect Beats for a grid that follows tempo changes.

## Stems and pitch

The mixer sits at the bottom of the window. Each stem's bar is its level
meter and fader, and the … button beside M and S opens pitch following, octave up, its
equalizer and file replacement. **Mix** switches between stems and the original and sets the
channel mode. Click the amber channel indicator to restore stereo. Press E or
choose **EQ** to open the equalizer above the mixer. Drag a number to adjust it, click to type or
double-click to reset. Tempo, speed and pitch share that control at the top of
the window, with step buttons on hover. Click the **Speed** label for the loop
trainer.

The equalizer edits one of five sets of bands, chosen with the buttons above
the curve: **All** shapes everything you hear after the stems are summed, and
**Drums**, **Bass**, **Vocals** and **Other** shape one stem before the sum.
**Edit equalizer** in a stem's options opens it on that stem. A dot on a button,
and an EQ tag on the stem's strip, mark bands that change the sound; they are
faint while bypassed. **Bypass** and **Flat** act on the set being edited. While
a stem is edited, the spectrum shows that stem after its own equalizer and
before its fader. Stem equalizers apply only while the stems play, so with the
original playing only **All** is heard, and changing a stem's band switches to
the stems. They are saved with the song and with projects, and exports
include them.

Shedcraft uses Apple’s AUTimePitch for playback and export. Each stem follows
the song’s speed. **Follow Global Pitch** starts off for drums and on for the
other stems, so you can change keys without transposing the drums.

New songs use four stems. In **Mix** (or **Original**), choose **6 stems** and
run separation to add Guitar and Piano. The [six-stem download](docs/six-stem.md)
is 66 MB. A new split replaces all parts, including imported files.
Undo restores the previous set. To replace just one, pick it under
**Replace a stem with a file**.
Auto-align searches two seconds either side of the original timing.
Click the arrows beside an imported part and enter an offset in source frames to adjust it manually. Positive values
delay the stem. Separated stems play by default. With all parts at unity and their equalizers flat they add up to the
recording, because whatever the model loses goes into Other. **Original mix**
bypasses the mixer. Exports follow
the selected mix, including the bass octave and pitch locks.

**Separate Stems** uses an optional HTDemucs download. A retry after a network interruption resumes at
the last complete range. Cancel discards the partial download. See the
[installed-model measurements](docs/m2-verification.md) for timing and
memory use. No weights ship in the app. Imported parts and the practice player work without a model.

| Shortcut | Action |
|---|---|
| Command-1 through 6 | Solo drums, bass, vocals, other, guitar or piano |
| Option-1 through 6 | Mute the corresponding part |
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
[M4 results](docs/m4-verification.md), [M5 results](docs/m5-verification.md) and [blind listening results](docs/bakeoff.md).

To score tempo, beats, chords, keys and sections against public datasets:

```sh
scripts/eval-data.py fetch
scripts/eval-data.py convert
SHED_EVAL="${SHED_DATA:-/Volumes/thunderbay/datasets/mir}/eval/rwc" swift test -Xswiftc -O -Xcxx -O3 --filter accuracy
```

Data goes to `$SHED_DATA`, which defaults to `/Volumes/thunderbay/datasets/mir`,
and the default sets need about 45 GB with archives and unpacked copies. Keep it
out of the repository. Several licenses forbid commercial use or redistribution;
see [the manifest](scripts/eval-data.json).

Releases are cut with `scripts/release.sh`; the steps are in [docs/RELEASING.md](docs/RELEASING.md).

Run `scripts/package-dmg.sh` without release variables for an ad-hoc signed local
image in .build/distribution. Move an existing image before rerunning. For an
authorized release, SHED_DEVELOPER_ID selects a Developer ID Application
identity and SHED_NOTARY_PROFILE selects a stored notarytool keychain profile.
Supplying both submits the app and disk image to Apple, staples each ticket
and checks Gatekeeper. Regenerate the notices after registry changes with
`scripts/generate-notices.sh > ThirdPartyNotices.md` after editing the static
credits in `scripts/notices-base.md` as needed.
Keep credentials outside the repository.
