# Practice player decisions

## Time stretching · 2026-12-15 · Tanner

Apple AUTimePitch is the sole stretch and pitch processor for playback and
export. This supersedes the provisional M1 default and M2 engine selection.
The [blind comparison](bakeoff.md) gave Apple a narrow lead. Removing two
dependencies was the deciding factor. See [amendment 11](DECISIONS.md).

## M2 · 2026-12-13 · Tanner

- Use the Tape deck pack for the icon, paint orange controls and README
  lockup with “Learn songs by ear.” Artwork is Apache-2.0. Fonts retain OFL.
  Preserve the accessible data colors. Keep proofs and web previews out of builds.
- Never distribute weights, including permissively licensed ones. Offer a
  license sheet and opt-in pinned HTTPS download, verifying SHA-256 before
  use under ~/Library/Application Support/Shedcraft/Models/<id>/.

## M2 implementation · 2026-12-13 · Codex

- Use a provisional CPU-only Core ML runner behind StemSeparator. A
  [revisioned model index](https://huggingface.co/mlboydaisuke/coreml-zoo/blob/0ec3e8810048ca0c5f86ef598942634306a9e2f3/models.json)
  supplies a byte count and SHA-256. The sandbox lacks MLX, weights and a
  PyTorch reference. No comparative quality or runtime decision is final.
  Validate the pin and compare the backends before release.
- Use immutable, UUID-qualified stem WAV names to keep undo and interrupted
  saves from replacing an earlier mix. Preserve M1's 128-frame absolute
  waveform peaks in a checksummed float32 file keyed to the decoded source.

## M3 · 2026-12-13 · Codex

- Use Beat This! final0 for the optional beat tracker. The existing
  [MIT Core ML conversion](https://huggingface.co/jessengatai/supracut-beat-this/tree/33fe1a5a3edb44f6063d71e549d8ea774a41eaa1)
  matches the supplied PyTorch reference model and avoids a conversion
  toolchain or new hosting. Pin revision, length and SHA-256 in the registry.
  Load the verified precompiled bundle directly. Tanner’s no-weights rule
  applies to both models. Without a download, use manual tempo and bar one.
- Use a linear-phase windowed-sinc resampler in the beat front end to
  approximate upstream soxr HQ without a new dependency. A short input to
  upstream has exactly six context frames at each end. The pinned fixed
  tensor lacks a length input. With plain zero fill, pooled beat/downbeat
  F1 was 97.11% / 94.50% over seven reference clips. Mask excess positions
  at temporal attention and convolution inputs in the temporary MIL program
  for clips shorter than 1,488 mel frames. This preserves the precompiled
  interface and weights and requires no compilation. The mask is specific
  to this pin. Recheck all seven fixtures before changing models.
  With the mask, beat and downbeat F1 were both 100% on each clip
  (n=7, SD 0 percentage points, ±70 ms, 357 beats and 154 downbeats).
  This measures agreement with PyTorch final0, not human annotations.

## M3 phase 2 · 2026-12-13 · Codex

- Run local harmony and section analysis on request against the current
  manual or detected grid. Opening a legacy project alone must not dirty it.
  Use tuned constant-Q magnitudes from both channels of the original mix.
  Estimate one global key, leaving it unset without harmonic evidence.
- Store one chord per beat plus any lead-in, using source pitch and half-open
  frame intervals. Reanalysis overlays edited chords and keys at their exact
  frames. Renamed sections follow the nearest usable downbeats. Reject a
  stale grid or conflicting edits as a unit to keep the previous chart intact.
- Compute Foote novelty directly from weighted chroma differences to avoid
  storing a song-sized similarity matrix. Near a broad peak, allow one bar
  of adjustment when the next phrase repeats an earlier section.

## M3 phase 3 · 2026-12-13 · Codex

- Share a read-only projection of the live grid and source-frame edits across
  screen, print and exports. Cut at beat, section and chord boundaries so a
  moved grid cannot erase a partial-beat edit. Use 960 divisions per quarter
  and derive partial pickup and tail durations from the nearest pulse.
- Keep bar dragging in a dedicated ruler to preserve waveform loop and scrub
  gestures. Pin its viewport during the drag and commit one lock on release.
  Freeze the Concert input shift when editing begins because a MIDI pedal
  can change pitch during text entry.
- PDF follows the displayed notation. MusicXML and MIDI use transposed
  Concert pitch at source timing for interchange. MIDI uses a single track
  with chord voicings, meter, tempo changes and section markers. Use a new
  destination for each export to protect existing recordings and projects.

## M4 · 2026-12-14 · Codex

- Use a separate input engine and a sink with no monitor path. This releases
  the input independently of playback and supports different sample rates.
  Request access only on explicit activation. Require voice processing off.
  No mic samples, levels or restart events go to disk or diagnostics.
- Rebuild 50 Hz stereo RMS curves in memory when staging immutable stems.
  This avoids stale disk masks and keeps alignment, mute and mix changes
  independent of the envelope. Start at −40 dBFS, raise the threshold to
  twice the lower decile for leakage, cap at a quarter of peak for dense
  or quiet parts and keep a −80 dBFS minimum.
- Default to the only muted part, otherwise the whole loop. Save the target
  by mixer slot so importing a replacement preserves the player's choice.
  Editing practice settings pins that choice. Missing stems fall back to
  whole-loop detection. Keep automatic and manual count-ins independent.
- Use a −42 dBFS silence threshold and two attacks at least 100 ms apart.
  Ignore smooth linear or exponential releases through the silent tail.
  The renderer owns arming, fade and count-in so display polling cannot
  delay a restart. A dropout never earns a trainer speed increase.
  These heuristics still need musician tuning after M5.

## M5 · 2026-12-14

- Tanner set macOS 26 and Xcode 26 as the floor. The target and CI changes
  belong to `fix/ci`. This branch adds the microphone usage description.
- Codex chose the [Spotify 0.4.0 wheel](https://pypi.org/project/basic-pitch/0.4.0/#files)
  as the immutable upstream archive. The official Core ML package is inside
  it. The existing download manager checks the full byte count and SHA-256
  before extracting three fixed members. No Python installation, conversion,
  remote inference or bundled model is needed.
- Codex kept the tuned 88-key CQT independent of Basic Pitch. Compute it
  on demand for the original or offset-corrected stem. Share Metal drawing
  and the pinned page with the waveform. Keep generated data in memory so
  opening the roll makes no project edits. A changed source, alignment or
  active range invalidates note display and export.
- Codex used source pitch and a selection-relative time origin for note
  MIDI. Raw timing uses a fixed 120 BPM clock. Quantized timing follows
  grid pulses and clips at selection ends. Coalesce repeated same-key
  attacks that snap together and retain final rests. Display contour bends
  in the roll only to avoid bending simultaneous notes on a shared channel.
- Tanner requires only the official embedded YouTube player. Codex used a
  nonpersistent WKWebView with the app ID as the base URL per
  [YouTube’s embed requirements](https://developers.google.com/youtube/terms/required-minimum-functionality).
  YouTube stays separate from local documents, audio processing, exports
  and diagnostics. Poll transport state, use only hardware mic channel
  levels, and clear the detector outside A–B. This path has no stem mask
  and does not implement M4 local-file restart.
- Codex chose separate app and image notarization for authorized releases
  so the app carries its own stapled ticket after copying. Assess the app
  as executable and the DMG as a signed container. Local builds use ad-hoc
  signing. See [M5 verification](m5-verification.md) for remaining gates.

## M4 and M5 integration · 2026-12-14 · Claude

- One feature holds the microphone at a time. Enabling local or YouTube mic
  restart stops the other, and opening the YouTube window stops the local mic.
- Closing the practice window pauses playback and releases the session, since
  the YouTube window can keep the app running.
- Open: the two modes still use separate silence detectors, and YouTube mode
  has no Bluetooth mono warning.

## Timeline and piano roll · 2026-12-14 · Codex

- Tanner requested a shared time window, readable notes and advance preparation.
  Codex chose source frames for navigation and full-source detection. Changing
  A–B clips the MIDI export without restarting transcription. The optional
  spectrum starts hidden. The original and each aligned stem have separate
  in-memory results. One note worker and one spectrum worker bound concurrent
  work independently of the foreground job. Only an explicit download action
  can open the model license sheet.
- Codex chose a seven-hop minimum and mean activation of 0.42 to reject short
  or weak detections. On bass, keep B0–G4 and suppress a weaker upper octave
  when at least three quarters of it overlaps the lower note. These are
  heuristics, tested with synthetic detections.
- Plain ruler drags navigate. Shift-drag retains barline locking. Command-Plus
  and Command-Minus leave the speed keys free. The overview, ruler, waveform
  and roll share time coordinates. Static Metal geometry stays resident while
  playback moves the cursor.

## Opening screen and song library · 2026-12-14

- Tanner approved the opening screen from a sketch: a link field that starts a
  YouTube download on paste, Choose file, drop anywhere, and recent songs with
  waveform, loop, key, tempo, length and where you left off. Every song opened
  is remembered, saved or not; an unsaved recording no longer asks to save on
  close. Tests and development builds never use the installed app's library.
- Claude chose the layout. Each recording's state is a package of the project
  format at `Library/Songs/<sha256>.shed` (peaks and stems in its cache), and
  each row a small JSON summary in `Library/Entries`. A recording is matched by
  its SHA-256 wherever it now lives. Saved projects keep their state in the
  project and only get a summary. Saving a recording as a project moves its row
  to the project and drops the library's copy.
- Claude chose to finish the import when a remembered recording never got its
  chart (the import was cut short). Beats are detected again only while the
  timing is the default or equals the deterministic tempo estimate; otherwise the
  timing counts as set by hand and is kept (a hand-set 120 BPM with bar one at
  the start is indistinguishable from the default). Recovery copies are kept for
  projects, and for a recording only while a library write is failing.
- After review: closing, quitting or switching songs first writes the song to
  the library and waits, so a reopen never reads older state and a failed final
  write turns into the usual save prompt. Unreadable stored state is moved to
  `Library/Set aside` instead of deleted.
- After re-review: opening, closing, quitting and launch recovery run as one
  queue of song changes (`SongChanges`), each starting only when the one before
  has finished, so a quit behind a close or switch never asks about a song
  already left or still being stopped. Switching writes the old song again after
  stopping it, and if that write fails it asks to save before leaving. The library has no size limit; stems make each analyzed song a few
  hundred megabytes until its row is removed.

## Tester feedback: steady beats and practice sessions · 2026-12-23

- The tester asked for three things: a metronome that infers weak beats and
  stays quiet where there is no steady tempo, a measure of how much of a
  practice session is spent playing, and an alert after a long pause. Tanner
  approved all three. Claude chose everything below.
- Beats come from the best steady path through the Beat This! activations
  instead of every separate peak. Each change of tempo costs 30 times its log
  ratio, and one song stays within one octave of tempo, so the pulse can’t flip
  between half and double time. This replaces upstream’s peak picking. A wrong
  choice of pulse now lasts for the song, where before it could come and go.
- A beat is unsteady when the mean activation over nine beats is under 0.5, in
  a run of at least eight. On annotated songs only about 14% of the 152 beats
  under 0.5 were near a real beat, against 68–80% from 0.5 to 0.8. The tester’s
  30% would have left most of those wrong beats clicking. Unsteady beats stay in
  the grid so bars, chords and sections still count. Locking a bar marks its
  beats steady. See [M3 verification](m3-verification.md).
- Playing is judged from the mic level alone, 50 times a second: above
  −42 dBFS and at least twice the quietest level of the last minute, which
  leaves out a fan or hum. Rests under three seconds count as playing.
- Tanner put echo cancellation in scope on 2026-12-23, which the spec had left
  out of v1. The timer now takes the song out of what the mic hears. Apple’s
  voice processing stays off, because it is made for speech and would damage
  instrument sound. `SpeakerEcho` is an adaptive filter that learns the path
  from both output channels to the mic, over 0.4 seconds. Playing has to be
  louder than a quarter of the song’s level at the mic. About 5 seconds of both
  sounds can wait in memory, and nothing is saved or sent.
- Simulated on 40-second excerpts of real songs, with one separated part as the
  player. Settings were chosen on four songs and parts and checked on six more.
  All ten: with nobody playing, 3.1 ± 1.8 s were counted, against 38.1 ± 4.7 s
  before, and 3.6 ± 2.7 s in a room with a 0.5 s echo. Playing was found
  99.2 ± 2.1% of the time (n=8, two parts play under 20 s there), and 87 ± 16%
  at 30% of that level. Turning the volume up midway counted 7.3 ± 4.7 s.
  Speakers driven into distortion remain the weak case, with 13.8 ± 16.3 s. A first version that compared averaged spectra failed
  in the echoing room (32 s). No real room has been measured yet.
- The session is kept in memory only. No level or audio is written to disk or
  sent. Auto-Restart and the session share one microphone, and either can run
  alone. The idle alert is off by default and sounds once per pause.
- Local builds are signed with the Developer ID when the Mac has one (Tanner,
  2026-12-23: no new microphone prompt for every build). macOS ties the
  permission to the signature, and an ad-hoc signature changes with each build.

## 2026-12-23: Auto-Restart through speakers

- Tanner asked for Mic Auto-Restart to work through speakers. Claude chose the
  rule. Not being able to tell never counts as having stopped, because a missed
  stop costs less than a restart in the middle of a phrase.
- The levels now go through `SpeakerEcho` before the restart rule sees them, on
  a 20 ms timer away from the main thread. The rule itself stays in C++ on the
  audio thread. The numbers are in [the spec](SPEC.md), section 3.4.
- On headphones the rule must not change, but the filter needs about 6 seconds
  before it knows whether the song is in the mic. An input that falls silent
  while the song is loud settles it at once, so headphones never wait.
- Simulated with separated parts of real songs as the player, who stops at one
  of four times or never. Settings were chosen on 30 sections of ten parts, then
  checked once on 22 others, each 32 seconds long. A stop counts as found within
  two seconds of when headphones would find it.

  | 22 unseen sections | Stops found | Sections with a false restart | Restarts with nobody playing |
  | --- | --- | --- | --- |
  | Headphones, before and after | 62 of 62 | 0 | 0 |
  | Speakers, before | 10 of 62 | 0 | 1 |
  | Speakers | 58 of 62 | 0 | 0 |
  | Speakers, 0.5 s echo | 57 of 62 | 0 | 0 |
  | Very quiet speakers | 49 of 62 | 0 | 0 |
  | Speakers driven into distortion | 28 of 59 | 1 | 2 |

  A player at 30% of the recorded level is found 20 times in 57 through speakers
  and 58 in 60 on headphones, with a false restart in one section through
  speakers. No real room has been measured yet.

## Other only when it holds something · 2026-12-23

- On a real song, Tanner found that Other was “basically all just reverb” and
  asked for it to be more than leftovers, or for the reverb to be pulled out
  more cleanly. Claude chose everything below.
- Auto now drops Other unless it holds an instrument that has no fader, and
  gives the leftovers back to the parts. The rule and measurements are in
  [Auto stem separation](auto-stems.md#other).
- The main objection is that a part can lose a little purity to sound that used
  to sit in Other. On unseen songs the parts scored slightly better on average.
  A quiet instrument that Auto missed is also spread over the parts now, so
  **Isolate Instrument** can split the recording again to look for it.
- Separate dry parts with a Room fader were considered and left out. The
  reverb mostly stays with each part already, so every part would need its own
  dereverberation, and Claude found no model for that with a usable license.
- Existing mixes keep their Other until **Separate Again**. If Other has edits,
  Shedcraft keeps the mix and says so.

## Format 4, and beats at double or half speed · 2026-12-23

- Tanner approved both after Claude found the first gap and suggested the
  second. Claude chose the details below.
- Since 0.1.1, an Auto mix can have no Other and a beat can be marked as not
  steady. 0.1.1 reads the first as damage, moves the song to `Set aside` and
  starts a new mix, and drops the second on save. Decision 13 rules that out,
  so the format is now 4. 0.1.1 leaves a format 4 song in place and asks for an
  update.
- **×2** and **÷2** correct a pulse detected at the wrong speed. The main
  objection is that a wrong pulse doesn't say where the new barlines go. A
  detected 2/4 becomes 4/4 with the same barlines. In any other meter each bar
  turns into two, or two bars into one. **÷2** starts a new pair of bars at each
  section and locked bar. A meter that the player chose stays, and so does a bar
  one that the player placed, even if a section shortly before it then no longer
  starts on a barline.
- Neither moves a section or a loop, not even one that is off the beat.
- **÷2** after **×2** gives the earlier beats and bars back exactly. Doubled
  barlines carry a mark for this, because one bar of an odd length would
  otherwise leave every later barline half a bar out.
- The grid stores how often the beats were halved, and the meter before each
  doubling. One net number was not enough: a 2/4 song came back as 4/4, and a
  manual 6/4 as 3/4. Setting the meter clears those earlier meters, and **÷2**
  then pairs bars as usual.
- A tempo that nobody has given a meter or locked bars has no stored grid. The
  buttons then change only the BPM, as typing it would, and bars count from bar
  one without starting again at a section.
- Detecting beats again keeps the choice, or keeps the old beats if a locked bar
  or the tempo range rules it out. A locked bar keeps its number. An earlier
  version picked the detected bar closest to it, which could make bar one bar
  two. A manual tempo doesn't pass the choice on,
  since it says nothing about what the model will find. If the meter was chosen
  after **÷2** in a song with bars of odd lengths, detecting again can place the
  beats after such a bar one beat later or earlier.
- Known limit: a section can start on a barline that only **×2** added. **÷2**
  removes that barline and leaves the section where it is. Detecting beats again
  moves it to the nearest barline, as it does for any section off the beat.
- While a new recording opens, the session records whether the player has set the
  tempo or bar one. The estimate fills in the rest, and beats are then not
  detected on their own. Comparing values could not tell: bar one can be marked
  at the start of the recording, where it was anyway. **×2** and **÷2** wait for
  the estimate, which takes 0.05 seconds for a song of four minutes and 0.12 for
  ten (median of 5, M4 Pro). Three reviews had found faults in combining them.
- Both refuse a result outside 20 to 400 BPM, the range of a manual tempo, except
  that **÷2** can always take back an earlier **×2**.
  Recents used to hide a song outside it, and now lists it without a tempo.
- Seven independent reviews (Codex, gpt-6.3-astra) found ten, twelve, ten, five,
  three, five and one defects, among them sections that moved, a locked bar that detecting again
  dropped or renumbered, and estimates that undo, the library or a saved file
  lost. Each one that was fixed has a test. Claude kept eight as they are. Two are
  by design: a manual tempo doesn't pass on its scaling, and one without a stored
  grid ignores sections. Six are rare. An estimate that a locked bar rules out is
  dropped without a message. Locking a barline that only **×2** added, right before
  a section, and then using **÷2** and detecting again moves that section to the
  lock. A song of almost ten hours can grow past the size limit when doubled, and
  then can’t be saved until that is undone. As in 0.1.1, a song keeps 120 BPM when
  it is closed during the estimate after bar one was set, or when a practice
  setting changes while a reopened import resumes, and Recents shows another tempo
  than the song when a locked bar stretches a manual one. One
  more test applies random edits to 2,000 songs and checks that nothing the
  player placed moves.

## Practice history · 2026-12-23

- Tanner asked for practice history in this release. Claude chose everything
  below.
- It is a record of someone’s habits, so it holds as little as possible: the
  seconds in sessions and the seconds playing for each local date. There are no
  songs, times of day or audio. It is one file, `Practice.json` in the library
  folder, not part of a project or of a feedback report. It is on without a
  setting because only starting a session adds to it, and it can be cleared.
- One ledger for the whole app counts each second toward the local date on which
  it passes, and saves about once a minute and when a session ends, a song
  changes or the app quits. A crash loses a minute at most, and a session past
  midnight counts for both days. Time that could not be saved stays in the ledger
  for the next save, also when that is another session or song, until the app
  has quit. **Clear…** drops it along with the file.
- The ledger counts in the timer’s own steps of 20 ms, not in seconds, so a short
  rest counts as playing on the day it happened, also when it runs past midnight.
  An update takes 0.004 ms (median of 590, M4 Pro).
- **Clear…** is off during a session. Sound passes through several buffers before
  it counts, so some from before **Clear…** counted after it. Emptying them one by
  one failed review twice, and made the timer skip sound.
- A session can be off by about 0.1 seconds at both ends, which is how long sound
  takes to reach the timer. As rests of up to three seconds count as playing, that
  can decide whether one such rest does. The timer had this limit before there was
  a history. The summary of a session drops its fraction of a second, which the
  day’s total keeps.
- Five independent reviews (Codex, gpt-6.3-astra) found five, seven, three, four
  and five defects in earlier versions. The first version kept unsaved time per
  song, the second counted whole seconds. Each that was fixed has a test. Claude
  kept five as they are: clearing while a second copy of the app runs leaves that
  copy’s last minute; sound that waited for a stalled app counts when it is read;
  a file edited by hand to hold the same date twice loses one of them; one with an
  impossible date, such as 2026-02-30, is not treated as damaged; and with no
  session running, a failed save is tried again only when the song closes, the
  next session saves or the app quits.
- A file that is damaged or from a newer version is left as it is until the
  player clears it.
- The file is read and written on the main thread. With ten years of daily
  practice that takes 11 ms (median of 20, slowest 21 ms, M4 Pro), one missed
  frame a minute at 120 Hz. A year is a tenth of that.

## Release 0.2.0 · 2026-12-23

- Tanner asked for the release. Claude chose the number: it adds features, and
  0.1.1 can’t open the projects it saves.
- The package script now also takes the compiled Mega model from a released app.
  The converted package was no longer on either Mac, and making it again means
  downloading the source model. All five files must match the ones in the
  notarized 0.1.1 image by size and SHA-256, so the app ships the same model as
  before. A new or changed model still has to go through the conversion.
- Open when it was released: nobody had measured Auto-Restart or the practice
  timer in a real room, and Auto without Other had been tried on one real song.
