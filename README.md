<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Resources/Brand/logos/lockup-reverse.svg">
  <img src="Resources/Brand/logos/lockup.svg" alt="Shedcraft" width="320">
</picture>

Learn songs by ear. Slow down a recording, loop a phrase, then solo the part
you’re learning or mute it to play along.

[**Download Shedcraft for Mac**](https://github.com/vrennat/shedcraft/releases/latest) · Apple silicon · macOS 26 or later

Open the disk image and drag Shedcraft to Applications. Or install with Homebrew.

```sh
brew install --cask vrennat/tap/shedcraft
```

If Homebrew asks for approval, review the [Shedcraft cask](https://github.com/vrennat/homebrew-tap/blob/main/Casks/shedcraft.rb).
To trust just this cask, run `brew trust --cask vrennat/tap/shedcraft`, then retry the install.

## First use

Open a recording with Command-O or drop it on the welcome window. The first
import downloads up to 143 MB of [models](Models/registry.json)
for notes, beats and stem separation. The app includes its main instrument
model, so you can separate a song even if the download fails. Once the
models are installed, all analysis works offline. Your audio stays on your Mac. After a network
interruption, a retry resumes from the last complete chunk. **Cancel**
stops analysis and discards the current partial download.

You can play, slow down and loop a song while it’s being analyzed. If a
download fails, the other stages can still finish. When you’re back online,
use **Analyze → Detect Beats** or **Separate Stems** to retry, or press P
and choose **Download Basic Pitch…** for notes.

Shedcraft is early. Project formats and settings may change between versions.
Keep your original recordings. If you also use an older version, choose
**Save a Copy…** before editing a project from it.

## Opening a song

Click **Choose file…** to open a recording or a .shed project. You can also
[paste a YouTube link](#youtube-songs) to start a download.

Recents shows the waveform, loop, key, tempo and position for each song.
Click a row to pick up where you left off, or its play button to start
playing. Shedcraft remembers the analysis, saved loops, speed, pitch and mix
even if you haven’t saved a project. If import stopped before the chart was
ready, reopening the recording resumes analysis and keeps your manual timing.

To remove a song, click × or right-click and choose **Remove from Recents…**.
If you confirm, the library deletes the recording’s saved loops, edits and mix. Your audio and any saved .shed projects stay on disk.

The library lives in `~/Library/Application Support/Shedcraft/Library`.
Shedcraft skips unreadable entries and moves corrupt song packages to
`Set aside` before saving fresh state. If a song uses a newer project format,
Shedcraft asks you to update and leaves the song in place. If a library write fails, Shedcraft
warns you, tries to keep a recovery copy and asks you to save a project before
leaving the song if the problem persists.

## Practice

Click the waveform to set your return point (the anchor). Drag across the
main waveform to loop a phrase of at least 50 ms. Drag its edges to adjust it
or Shift-drag to scrub. To save a phrase, click the bookmark beside B, name
it and click **Save loop**. Click outside the loop to leave it.

| Shortcut | Action |
|---|---|
| Space / Shift-Space | Play or stop at the anchor / pause or resume in place |
| W / Return | Set the anchor / return to it |
| I / O / L | Set loop start / set loop end / toggle looping |
| Delete (Backspace) | Restart from the loop start or anchor with the selected count-in, or delete a selected piano roll note |
| `-` / `=` / `0` | Change speed by 5 percentage points (Option for 1) / reset to 100% |
| `;` / `'` | Transpose by a semitone (Option for 5 cents) |
| K / Shift-K | Toggle metronome / toggle two-beat count-in |
| Command-Shift-P | Start or stop a practice session |
| B / M / Shift-M | Tap tempo and add a beat marker / mark a bar / mark a section |

Connect MIDI devices before opening a track. Choose an action in Settings → MIDI learn and
press a note or controller. Bindings persist across projects. They stay active
during text entry. Keyboard shortcuts yield to the text editor.

Command-S creates a .shed project. It takes the recording’s place in Recents
and autosaves after three seconds of inactivity. If a save conflicts with
another edit on disk, use **Save a Copy…** to keep both versions. After a
crash, choose **Recover** on launch and save the recovered copy as a new
project. If Shedcraft loses access to the recording, select the original
file again. Shedcraft verifies its contents and audio format.

**Upgrading from 0.1.1 or 0.1.0** · Shedcraft reads your existing projects.
The first save or autosave in place writes format 4 and keeps the old metadata
inside the package, as `project-v3.json` from 0.1.1 or `project-v2.json` from
0.1.0. To use that snapshot in the older version, duplicate the project in
Finder, choose **Show Package Contents** on the copy and replace `project.json`
there with the snapshot. Avoid switching between app versions on the same
library. 0.1.1 leaves upgraded songs alone and asks you to update. 0.1.0 can
move them to `Set aside` and start a fresh mix.

Command-E offers audio, chart and detected-note formats. Export audio to a
new WAV or M4A file. The click, count-in and reference tone are monitor-only.

To trade passes with the recording, loop a phrase and choose **Stems** in
**Mix**. Open **…** on the part you want to learn, choose **Listen, then play**,
and start playback. The first pass solos that part. The next plays the other
parts so you can take its place. The speed trainer counts each pair as one pass.
Click **×** beside the part name to return to your mix. Exports use your saved
mix settings.

## Hands-free practice

Headphones or a direct instrument input work best. Choose the input in macOS Sound
settings. A Bluetooth headset mic can switch playback to mono. Prefer the
built-in mic or a USB interface.

1. Play an A–B loop. Open the arrow beside the **Auto** mic button and
   choose the part you’re practicing. A single muted part is the initial
   target. **Whole loop** works without stems but can’t recognize rests in
   your part.
2. Turn on **Mic Auto-Restart** with Command-Shift-L or a learned MIDI pedal.
   Allow microphone access. The mic icon changes to a waveform when it hears you.
3. Play two distinct notes to arm each pass. Stop mid-phrase and the loop
   fades, counts you in and returns to A. Adjust **Dropout** (1.5 beats,
   limited to 450–1200 ms) and **Restart count-in** (2 beats) in the same popover.
   The manual count-in stays independent.

Turn the mic off with the same shortcut. Projects remember your settings
and open with Auto-Restart off. Shedcraft neither saves nor sends mic audio.

## Practice sessions

Click **Practice** above the waveform to see how much of your practice time you
spend playing. Shedcraft listens through the mic, with or without the recording
running, and shows the percentage in the button. Rests under three seconds count
as playing. Click again to stop and see the total.

Open the arrow beside the button to set an **Idle alert**. It plays a sound once
when you haven’t played for 1 to 15 minutes, and again only after you’ve played
some more. It starts turned off.

A session carries on when you open another song. A steady hum or fan is ignored.

The arrow also shows how long you practiced on each of the last seven days and
how much of that was playing. The small arrows go to earlier weeks. Shedcraft
saves only each day’s total, in its library on your Mac, and never sends it
anywhere. When no session is running, **Clear…** deletes it.

You can play along with speakers. Shedcraft knows what it is playing and takes
that out of what the mic hears. It learns your room in the first few seconds,
which can count as playing. Headphones are more exact, above all when the
speakers are loud enough to distort or you play much more quietly than they do.
Mic Auto-Restart works the same way. Through speakers it starts listening after
about 6 seconds, needs notes at least half as loud as the song at the mic, and
misses a stop now and then rather than restarting while you play.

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

Set the meter, tap a tempo and place bar one, or choose **Analyze → Detect Beats** to run Beat This! again. Shift-drag a barline on the numbered ruler
to lock it. Locked bars appear in orange. Use `[` and `]` to step by bar.

If the click runs at half or twice the speed of the song, click **BPM** and
choose **×2** or **÷2**. Sections and locked bars stay where they are. If the
beats were detected, detecting them again keeps your choice.

Detection fills in beats that are hard to hear, so the metronome keeps going
through a quiet bar. Where a longer passage has no steady beat, the metronome
goes silent, its icon dims and the beat lines disappear. Bars there are a guess.
Lock one to bring the metronome back around it.

**Analyze → Analyze Chords & Sections** charts the song on the current grid.
Run it again after editing the timing. It uses Bass and the accompanying
instruments. If a required part is missing or imported, it
uses the recording. You can do this offline with a manual grid.

Click a section above the overview to loop it. `Option+[` and `Option+]`
move the loop between sections. Drag a divider to a barline or hold Option
while dragging for a free cut. Right-click a section to rename, split, merge
or delete it. Deleting a section gives its time to a neighbor and keeps all
the audio. For an exact cut, choose **Markers → Split Section at Playhead**.
This also works before analysis.

Loops made by clicking a section follow its boundaries, including saved loops.
A–B ranges you draw yourself stay in place. Command-Z undoes one edit at a time.
Once you edit the layout, running analysis again keeps your section boundaries.

Press C to show or hide the chart. Choose Concert, Roman or Nashville, and
use the Key menu to change the current section, key segment or whole song.
Click a key in the chart to edit that segment, or right-click a section name
to set its key. Roman and Nashville follow those changes. Section headings
show the progression in the selected notation. A count such as ×4 means four
passes, and = Intro means the same progression appeared in the intro.
Click a bar to play from it. To correct a chord, double-click it or press
Command-K at the playhead. Type a Concert symbol at the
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
opening screen, or use **File → Add from YouTube…** (Command-Y) and click
**Download**. Shedcraft saves the audio to `~/Music/Shedcraft` and opens it
like any local recording. Live streams are unsupported. Use only recordings
you have the right to download under YouTube’s terms.

## Tempo

A newly opened recording gets a tempo and a first downbeat estimated without a
model. The estimate assumes a steady tempo and can be off by half or double,
or place the downbeat on the wrong beat. Click **BPM** for **×2** and **÷2**, drag
the value, use manual tempo, or run Detect Beats for a grid that follows tempo
changes.

## Stems and pitch

New songs use **Auto**. Open **Mix** (or **Original**) at the bottom of the
window to hear the original, switch channels, or choose a part. Auto keeps
parts that sound active. It adds **Other** if what's left sounds like an
instrument without a fader, or if it found just one part. If what's left sounds
like room sound and leakage, Auto gives it back to the parts it came from. It
can judge this wrong. Either way, with all faders at 0 dB and flat EQ, generated
parts add back up to the recording.

- **Isolate Instrument** solos an existing part or extracts a new one from
  Other. Without Other, it splits the recording again to look for the part.
  Click **S** to hear the band again or **M** to practice without that part.
  A quiet instrument can be missed or leak into another part.
- [Auto](docs/auto-stems.md) can separate drums, bass, vocals, guitar,
  piano, horns, bowed strings, organ and synth. Try **Isolate Instrument**
  if a part you want is missing.
- Opening an older mix keeps its existing tracks. **Separate Again** runs
  Auto on the original recording. If Auto misses a part with edits or a
  practice target, Shedcraft keeps your previous mix.
- **Replace from File…** changes one part. Open **…** beside that part
  for **Auto-align** (within two seconds) or **Offset in frames**.
  Positive values delay the part. Imported tracks prevent a full split.
  You can still isolate an instrument from an unmodified Other track.
  Command-Z restores the previous mix.

Drag a stem’s level bar to adjust its volume. Double-click to return to
0 dB. Press E to open the equalizer. **All** shapes the whole mix. Choose a
stem above the curve or **… → Edit equalizer** to shape just that instrument.
Changing a stem’s EQ switches playback to stems. A dot and an EQ tag mark
active bands. **Bypass** and **Flat** apply to the selected equalizer.

Click **Speed** to set the loop trainer. Drag a speed, tempo or pitch value
to adjust it, click to type or double-click to reset. Each stem follows the
song’s speed. **Follow pitch shift** starts off for drums and on for other
parts, so you can change keys without transposing the drums. **Octave up**
raises just the bass. Audio exports use the selected mix, including EQ,
bass octave and pitch settings. Playback and export use Apple’s AUTimePitch.

| Shortcut | Action |
|---|---|
| Command-1 through 6 | Solo drums, bass, vocals, other, guitar or piano |
| Option-1 through 6 | Mute the corresponding part |
| Command-Shift-D | Toggle Follow pitch shift for drums, initially off |
| Command-8 | Toggle bass up one octave |

Keep external stem originals. The project cache holds aligned WAVs and
waveform peaks. If stem files are missing, the player uses the original
recording until you separate again or reimport the missing parts.

The app includes a converted subset of [MVSep Mega](docs/auto-stems.md).
It can also use a separately downloaded model. The Demucs maintainer says
the [license for the weights is unclear](https://github.com/adefossez/demucs/blob/829d21890023800713e5dd231c67e43ecc06069b/README.md#L319-L326).
See the [six-stem model notes](docs/six-stem.md) for provenance and earlier
measurements.

## Feedback and updates

Shedcraft sends no automatic diagnostics. Choose **Help → Send Feedback…**
(Command-Shift-F) to review what goes with your message. Screenshots are off
by default. **Shedcraft → Settings… → Reset Feedback ID** changes the ID for
future [feedback](docs/feedback.md). It leaves earlier messages in place.

Use **Shedcraft → Check for Updates…** to check GitHub for a newer release.

## Building from source

Shedcraft is licensed under [Apache-2.0](LICENSE).

With Xcode 26+ selected, run from the repository root.

```sh
swift test
xcodebuild -project Shedcraft.xcodeproj -scheme ShedApp -derivedDataPath .build/Xcode CODE_SIGNING_ALLOWED=NO build
open .build/Xcode/Build/Products/Debug/Shedcraft.app
```

The checked-in project shares the SwiftPM sources. After changing project.yml
or adding source files, regenerate with XcodeGen 2.49 (`xcodegen generate`).

Debug and `swift run` builds use `Library (development)` alongside the installed
app’s library. Set `SHED_LIBRARY=/absolute/path` to pick another location.
Tests always use a temporary folder.

## Verification and packaging

```sh
scripts/check-licenses.sh
scripts/test-offline.sh
scripts/test-dsp.sh --rtsan
```

The offline runner checks for an explicit socket denial before running Swift
Testing and the C++ render probe. Set `SHED_TEST_OUTPUT=1` to exercise the
Mac’s active audio output as CI does. Use `--already-restricted` inside an existing
outbound-denied sandbox. RTSan requires a compatible Clang or Homebrew LLVM 20+.
See the [M1 results and manual checks](docs/m1-verification.md),
[M2 results](docs/m2-verification.md), [M3 results](docs/m3-verification.md),
[M4 results](docs/m4-verification.md), [M5 results](docs/m5-verification.md) and [blind listening results](docs/bakeoff.md).

The following commands score tempo, beats, chords, keys and sections against public datasets.

```sh
scripts/eval-data.py fetch
scripts/eval-data.py convert
SHED_EVAL="${SHED_DATA:-/Volumes/thunderbay/datasets/mir}/eval/rwc" swift test -Xswiftc -O -Xcxx -O3 --filter accuracy
```

Data goes to `$SHED_DATA`, which defaults to `/Volumes/thunderbay/datasets/mir`,
and the default sets need about 45 GB with archives and unpacked copies. Keep it
out of the repository. Several licenses in [the manifest](scripts/eval-data.json)
forbid commercial use or redistribution.

The [release guide](docs/RELEASING.md) covers `scripts/release.sh`.

Set `SHED_MEGA_PACKAGE` to the Mega model as described in the
[release guide](docs/RELEASING.md). Run `scripts/package-dmg.sh` without
signing variables for a local image in .build/distribution. It is signed with
your Developer ID if this Mac has one, so macOS asks for the microphone once and
not after every build. Otherwise the signature is ad hoc. Move an existing image
before rerunning. For an authorized release, SHED_DEVELOPER_ID selects a
Developer ID Application identity and SHED_NOTARY_PROFILE selects a stored
notarytool keychain profile.
Supplying both submits the app and disk image to Apple, staples each ticket
and checks Gatekeeper. Regenerate the notices after registry changes with
`scripts/generate-notices.sh > ThirdPartyNotices.md` after editing the static
credits in `scripts/notices-base.md` as needed.
Keep credentials outside the repository.
