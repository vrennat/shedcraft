# Auto stem separation

Starting with 0.1.1, Auto builds a mixer for each recording. Click **S** to
solo a detected part or choose **Mix → Isolate Instrument** to look for a
quieter one. Existing projects keep their saved layouts and shortcuts.
New projects can have up to nine instrument faders, plus Other when there
is something for it to hold.

## How it works

The [MVSep Mega checkpoint](https://github.com/ZFTurbo/Music-Source-Separation-Training/releases/tag/v1.0.21)
has overlapping instrument families. Shedcraft converts one shared encoder and
eleven output masks for nine faders. Two estimates, double bass and
woodwinds, help distinguish instruments that overlap. They share the
same inference pass.

The [author confirmed MIT for these weights](https://github.com/ZFTurbo/Music-Source-Separation-Training/issues/245#issuecomment-5834608838)
and noted that the training audio has separate rights holders. See
[ThirdPartyNotices.md](../ThirdPartyNotices.md) for the license and checkpoint hash.

- Mega runs locally in three-second stereo windows at 44.1 kHz, with 50% overlap.
  The app returns estimates to the recording's rate and frame count.
- Before crossfading windows, Auto checks whether the double-bass estimate
  also appears in bowed strings. Where they overlap, it subtracts double
  bass from Strings and can use the stronger bass estimate. If the two
  estimates nearly coincide, a check in 50 ms slices distinguishes a
  quieter player from bass leakage. This is a heuristic. Quiet, doubled
  or tightly synchronized parts can still be missed.
- Horns includes both brass and woodwinds. Auto compares the broad wind
  estimate with the woodwinds after crossfading. If their difference
  matches a bowed line in short intervals and has little energy at
  1–2 kHz, it can move to Strings. When both wind estimates follow the
  same louder strings, Auto can restore the missing part to Strings and
  drop the extra fader. Dark brass and doubled parts remain ambiguous.
- A low acoustic guitar resonance can appear on Bass. Auto checks for
  shared attacks, different decays and a short resonance around 100 Hz
  before returning it to Guitar. An independent bass phrase or a
  conflicting companion estimate can veto the change. Detailed keeps
  its own guitar and bass. Explicit Bass and Horns requests bypass the
  respective corrections.
- Auto uses at most one additional local model. With Detailed it normally
  keeps the five named estimates and adds extra families from Mega. Otherwise it
  uses Basic if available, then Standard. Basic was faster in the local
  comparisons and had slightly stronger drums. This second pass takes time.
  Basic, Standard and Detailed are names used in the measurements below.
  They refer to HTDemucs four, HTDemucs six and BS RoFormer SW respectively.
- If no companion is installed, a full split requests the same 66 MB Standard
  archive as 0.1.0. If the download fails, the packaged app runs Mega alone.
  Cancel stops the job. Single-instrument isolation in the packaged app
  uses local models only. Basic and Detailed are never fetched by Auto.
  Source builds without Mega can still use Detailed or Standard.
- With either HTDemucs model, Auto uses Mega for vocals, guitar, piano and
  the extra instruments. For bass it mixes 40% HTDemucs and 60% Mega.
  For drums the weights are 70% and 30%. The estimates share a sample clock.
  If Mega has less than half the power of HTDemucs, or the two waveforms
  disagree, Auto uses HTDemucs alone for that part. The minimum normalized
  dot product is 0 for bass and 0.9 for drums. For any companion, Auto
  keeps Mega's bass if the companion would put a substantial share of
  the resolved strings back into Bass. This choice applies to the recording.
- The selection heuristic measures half-second windows across the song.
  A sustained phrase or repeated accents can qualify. Strongly correlated
  estimates compete for one fader. Drums and bass receive 6 dB of priority
  in that comparison so a synth playing the bass line is less likely to
  displace it. A far quieter copy still loses to the louder instrument.
  These thresholds are heuristics.
- What remains after subtracting the selected estimates is sample-aligned.
  Auto keeps it as Other if it holds an instrument. Otherwise it is room
  sound, leakage and the model's own error, and goes back to the parts.
  See [Other](#other) for the rule. A recording with a single part keeps Other.
- An explicit isolation can split Other again. It keeps unrelated
  audio files and settings and solos the new part. For Strings, Auto
  listens to the original recording for bass context. It checks how much
  of that estimate is still in Other and limits the amount it removes
  in each quarter-second interval. If the evidence is too weak, it leaves
  the existing mix alone. Without Other, Auto splits the whole recording
  again and adds the requested part if most of it isn't in another fader
  already. This takes as long as a full split and needs a mix without
  imported parts. A user-supplied or shifted
  Other cannot be split in place. Removing the solo restores the full mix.
  Prior edits to Other still apply to the new remainder. A full split stops
  if it would discard an edited part or the current practice target.
- A saved Auto layout records the exact parts and their providers. Opening it
  needs the cached WAV files, not a running model. Missing audio falls back to
  original playback. 0.1.1 can't read an Auto mix without Other, so such
  projects are saved in format 4, which makes it ask for an update. The release
  uses the regular library and recovery folder. Keep a separate copy if a
  project needs to open in an older version. The developer preview script still
  isolates its library and opens projects as copies.

### Other

Through 0.1.1, Other was always there and held whatever the parts left behind.
When Auto had a fader for every instrument, that was mostly room sound and
error, roughly 12 to 25 dB below the mix. It sounded like reverb.

`Leftovers` compares the remainder with the parts in 93 ms windows. A part
explains sound at its own frequencies, and for half a second after it stops,
because a room keeps sounding. Auto subtracts that much power from the
remainder and measures the loudest four seconds of what is left, between
200 Hz and 16 kHz. Above −19 dB relative to the mix, Other stays as it is.
Below 200 Hz, a gap is nearly always a missed bass note or a drum still
ringing, so it doesn't count as an instrument.

If Other goes, each part takes a share of every frequency in every window, in
proportion to the fourth root of its power there. The shares add up to one,
and the parts add up to the recording as before (−142 dB error or lower).

The rule was set on 32 made-up songs of 24 seconds and then run once on 32
others. They were mixed from instrument loops in recorded rooms, with other
loops and rooms in the second set. Half the songs had an instrument without
a fader, such as harmonica, harp, sitar or congas. All used Mega with Basic.

| 32 unseen songs | Other kept | Other returned |
| --- | ---: | ---: |
| With an instrument that has no fader | 10 | 6 |
| Without one | 2 | 14 |

In the six songs with an extra instrument that lost Other, most of that
instrument had gone to another fader. Its squared correlation with Other was
0.15 or less.

On the 20 songs that lost Other, the parts scored 0.12 ± 0.68 dB better than
before against each part with its room sound (n = 76). The worst lost 2.36 dB
and the best gained 2.14 dB. In the 12 songs that kept Other, returning it
would have cost the parts 1.92 ± 2.66 dB (n = 47).

The 200 Hz limit came later. On one real four-minute song, a few missed low
notes had kept an Other that was otherwise reverb. Adding the limit removed it
and changed none of the 64 decisions. That is the only real song tested so far.

On the tuning songs we also tried cleaning an Other that stays, by returning
only what the parts explain. It changed Other by 0.10 ± 0.50 dB (n = 13) and the
parts by 0.00 ± 0.23 dB (n = 51), so Auto leaves it alone.

## Local measurements

M4 Pro, 64 GB. Values after ± are sample standard deviations. All examples
were processed locally. No private recordings, loop audio or model binaries
are included in the repository.

### Quality against the fixed models

The target was to match or exceed Basic and Standard on the mean score of
each shared instrument and on the combined remainder. Scores are dB of
reference energy divided by squared error. No time, gain or polarity
adjustment was applied. A missing fader scores 0 dB. To compare Other,
combine all outputs outside the fixed model's named parts, including the
residual. This measures the same musical content across layouts. Muting
a part subtracts its estimate from the recording, so it has the same
absolute error and the same **change** in dB between models as soloing it.

The following development results predate the double-bass adjustment.
Development used 64 excerpts of 7.8 seconds each. Of these, 36 were mixes
of instrument loops, 10 included vocal performances and 18 were mono
rendered arrangements from tinyAAM with aligned parts. Some loops recur.
The first Auto version missed much of the kit on those mono arrangements.
Always blending the drum estimates scored 9.44 dB against Basic's 11.36 dB
there. The agreement check lets Auto fall back to the full kit.

| Development reference | n | Basic | Standard | Auto with Basic | Auto with Standard |
| --- | ---: | ---: | ---: | ---: | ---: |
| Drums | 64 | 10.37 ± 3.91 | 10.04 ± 3.93 | 10.60 ± 3.97 | 10.34 ± 3.94 |
| Bass | 64 | 10.65 ± 6.55 | 10.68 ± 6.48 | 12.15 ± 5.98 | 12.28 ± 5.99 |
| Vocals | 10 | 6.00 ± 4.60 | 6.27 ± 4.38 | 8.24 ± 4.85 | 8.24 ± 4.85 |
| Guitar | 44 | — | 4.95 ± 3.65 | 9.01 ± 3.59 | 9.01 ± 3.59 |
| Piano | 37 | — | 3.66 ± 4.39 | 11.38 ± 4.74 | 11.38 ± 4.74 |
| Other grouped for Basic | 64 | 11.21 ± 4.05 | — | 12.20 ± 4.07 | 12.01 ± 4.10 |
| Other grouped for Standard | 50 | — | 5.08 ± 5.57 | 8.36 ± 4.78 | 8.35 ± 4.74 |

Auto with Basic detected 216 of 219 shared parts and added three
unwanted faders in those families. With the target muted, the backing
scored 17.03 ± 5.65 dB against Basic's 16.07 ± 6.00 across 138 parts,
and 16.64 ± 5.22 against Standard's 13.83 ± 5.95 across 219 parts.
Some solos still favored the fixed model. The largest drop against
Standard was 7.05 dB. With Detailed, both fixed and Auto scored
11.66 ± 5.27 across the same 219 parts. The activity filter can hide
very quiet parts even with identical raw estimates.

For the extra instruments, Auto with Basic scored 8.81 ± 6.57 dB for
horns (15), 8.49 ± 6.00 for strings (9), 8.92 ± 3.17 for organ (6) and
5.52 ± 5.00 for synth (9). Six of these 39 references were missed.
Unlabeled instruments in Other cannot support a false-positive count.

### Separate evaluation

Eleven new excerpts used three supplied multitrack sessions (two with
vocals), two further generated arrangements and six constructed vocal
mixes. The first two sessions lack a verified recording history. The
excerpts used different source files from the development set. Overlap with
the networks' training data is unknown. Both HTDemucs archives were
installed on the test Mac, so Auto chose Basic alongside Mega.

| Reference | n | Basic | Standard | Auto with Basic |
| --- | ---: | ---: | ---: | ---: |
| Drums | 9 | 9.99 ± 4.27 | 9.45 ± 4.06 | 10.45 ± 4.59 |
| Bass | 11 | 8.07 ± 5.19 | 7.46 ± 6.38 | 10.36 ± 7.03 |
| Vocals | 8 | 3.90 ± 2.81 | 4.79 ± 3.07 | 5.87 ± 3.36 |
| Guitar | 5 | — | 5.32 ± 5.42 | 7.79 ± 7.83 |
| Piano | 6 | — | 2.72 ± 3.24 | 7.18 ± 5.25 |
| Other grouped for Basic | 11 | 6.32 ± 4.07 | — | 7.82 ± 5.31 |
| Other grouped for Standard | 5 | — | 6.16 ± 9.47 | 7.20 ± 8.42 |

The paired improvement was 1.61 ± 1.78 dB on the 28 parts shared with
Basic and 2.27 ± 2.85 on the 39 shared with Standard. Against Standard,
31 improved, seven lost ground and one tied within 0.01 dB. Auto kept
37 of 39 named parts. It missed bass and piano on the same constructed
mix and offered Synth. Four faders had no matching label, including
one guitar on a session with an unclassified remainder.

With only Standard as a companion, Auto gained 2.08 ± 2.57 dB over
Standard on those 39 parts. Grouped Other scored 6.80 ± 9.95 dB
across just five examples. Auto with Basic scored 8.64 ± 5.77 dB on
the 39 named parts. An earlier run with Detailed averaged 9.49 ± 7.40 dB
for both Auto and Detailed. That archive was unavailable for this rerun. The no-companion path remains weaker on drums.
The small sample and wide variation limit conclusions about particular
songs. These scores measure waveform accuracy. Listening quality can vary.

### Bowed bass and strings

On one 7.8-second tinyAAM excerpt, the previous candidate hid Bass with
Mega alone and hid Strings with Standard installed. The revised split
showed both faders in both configurations. Bass scored 5.42 dB and
Strings scored 5.52 dB against the individual tracks. On a second excerpt
of the same arrangement with the cello silent, the old manual isolation
created a Strings fader. The new one returned no clear part. These two
checks also passed with Basic, with a lower bass score of 3.83 dB on
the duet. Each configuration was measured once per excerpt.

For regression testing we used another 12 excerpts of 7.8 seconds from
11 tinyAAM arrangements. Four had both bass and strings, four only bass,
two only strings and two neither. We omitted a labeled instrument on six
excerpts to test its absence. These examples guided tuning. Scores include
0 dB for missing parts, with no alignment or gain compensation.

| Reference | n | Previous candidate | Revised candidate |
| --- | ---: | ---: | ---: |
| Bass, Mega alone | 8 | 6.01 ± 6.19 | 10.11 ± 4.09 |
| Strings, Mega alone | 6 | 5.21 ± 10.89 | 6.78 ± 9.78 |
| Bass, Auto with Standard | 8 | 7.11 ± 5.79 | 9.12 ± 4.48 |
| Strings, Auto with Standard | 6 | 5.83 ± 10.38 | 6.78 ± 9.78 |

This first revision went from 10 of 14 target faders to 13 of 14
and reduced unwanted Bass or Strings faders from two to one.

### Cello, sax and acoustic guitar

We revisited two errors on that same set. Each excerpt is 7.8 seconds
long and was measured once per configuration. Mega alone, Auto
with Basic and Auto with Standard gave the same scores to two decimals
for the parts shown. Missing faders score 0 dB.

| Excerpt | Part | Before (dB) | After (dB) |
| --- | --- | ---: | ---: |
| Cello and tenor sax | Strings | Missing | 5.27 |
| Cello and tenor sax | Horns | 2.63 | 10.63 |
| Acoustic guitar and cello, bass muted | Guitar | 2.40 | 6.27 |
| Acoustic guitar and cello, bass muted | Strings | 7.31 | 11.82 |

The second mix lost both spurious faders, Bass and Horns. On the 12
development excerpts, Mega alone and Auto with Standard now found all
14 labeled Bass and Strings parts without extra faders in those two
families. Mean Strings score rose to 8.75 ± 9.23 dB (n = 6). The eight
bass scores stayed the same. These clips guided the changes.

We replayed the selection rules against cached model estimates for
another 12 tinyAAM arrangements. With Standard, Strings detection rose
from three to four of seven. Three were still missed and two unwanted
Horns faders remained. Bass stayed at eight of nine with no extra Bass
faders. In 12 variations of the two original mixes, changing levels,
panning or which parts played, Standard still produced two unwanted
Bass faders and missed one string part. These are related examples.
Results depend on the arrangement.

On 75 earlier comparison excerpts and 12 brass and woodwind controls,
the new rules left all standalone Mega estimates and fader choices
unchanged. This comparison used the same eleven-mask inference on both
sides to isolate the effect of the assignment rules.

We also fed the guitar check 196 synthesized bass and guitar doubles
at 44.1 kHz. Seven pitches from 82 to 117 Hz, seven decays from 40 to
350 ms and four onset offsets produced 196 variations of the same
rhythm. All retained Bass. As a positive control, the check still
recovered the guitar body from the original example with estimates
resampled to 8, 44.1, 48 and 96 kHz. This tests the rule in isolation.

### Playback

On one fixture the four tested layouts rendered within −123 dB of
original playback. All 46 solo and mute renders matched their isolated
or backing references within −121 dB. This checks routing separately
from the musical accuracy of the estimates.

On the local 0.1.1 disk image, Mega with Basic took 30.63, 39.57
and 70.57 seconds to separate three songs lasting 105, 152 and
279 seconds. The mean was 26.88% ± 2.06 percentage points of song
duration, one run per song. The earlier ten-mask run averaged 32.80%
± 5.42 points under heavier concurrent load. These timings do not
isolate the cost of the extra mask. All three projects saved and
reopened with matching state and assets. Reconstruction error ranged
from −126.7 to −111.3 dB relative to the mix.

The ten-channel real-time sanitizer test measured 3.47% ± 0.02 percentage
points of CPU over five runs. The release audio bridge and offline tests
passed. Minimum and wide window renders were inspected in both appearances
before the model change.

## Reproducing the checks

Use the pinned Python package versions in `scripts/convert-mega.py` in an
isolated development environment. The script verifies upstream source and
checkpoint hashes. The resulting app uses Swift, Accelerate and Core ML.
It does not run Python or include the original checkpoint.

```sh
python3 -I scripts/convert-mega.py /absolute/path/to/empty-directory
scripts/preview-auto.sh /absolute/path/to/empty-directory/Mega.mlpackage
export SHED_MEGA_MODEL="$PWD/.build/review/Shedcraft Auto.app/Contents/Resources/Mega.mlmodelc"
SHED_MEGA_REFERENCE=/absolute/path/to/empty-directory swift test -c release --filter MegaTests
SHED_AUTO_SONGS=/path/to/local/recordings swift test -c release --filter autoSongs
SHED_AUTO_BENCH=/path/to/fixtures swift test -c release --no-parallel --filter 'instrumentBench|instrumentPresence|instrumentRouting'
SHED_UI_RENDERS="$PWD/.build/review/ui" swift test --filter instrumentRender
swift test -Xswiftc -DSHED_PREVIEW --filter previewPreservesOriginalProject
```

The reference tests accept numbered folders with mix.wav and same-length
files named for each present instrument, such as piano.wav or horns.wav.
Use stereo 44.1 kHz WAVs whose parts sum to the mix. The benchmark joins
the clips with 1.95 seconds of silence on each side for inference and runs
selection separately on each excerpt. It needs installed Basic and Standard
models and a verified Detailed archive at the fixture root named detail.zip.
Each PARITY row gives the clip number, model, instrument, reference presence,
selection, score and level relative to the mix. The routing check expects
folder 01 to contain bass, piano and horns. It renders every solo and mute.
The separate instrumentPresence test exercises Mega alone using fully
labeled fixtures. No recording names are logged.
