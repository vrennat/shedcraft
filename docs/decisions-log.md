# Practice player decisions

2026-12-13 · Tanner designated Signalsmith as the provisional M1 default pending
the blind listening test. Codex used one randomized duplicate per triplet until
the Bungee dependency checkout is available. See [measurement notes](bakeoff.md).

## M2 · 2026-12-13 · Tanner

- Ship Signalsmith (MIT) as the default, Bungee Basic (MPL-2.0 with
  EIGEN_MPL2_ONLY) and Apple's AUTimePitch. Keep the choice in Settings for
  new recordings and in project.json per song. Switch on the running loop
  with a short crossfade. Compare all three blind. Exclude GPL Rubber Band.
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
- Use Bungee's output resampling. Input resampling missed the half-speed
  minus-three-semitone check by 6.80 cents. Output resampling missed by
  0.005 cents on the same fixture.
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
