# Auto separation preview

The preview builds a mixer from the recording. A musician can solo a detected part,
ask for a quieter instrument under **Mix → Isolate Instrument**, or choose a fixed
model. Older saved mixes retain their instruments and shortcuts. New projects can
have up to nine instrument faders plus Other. There is no genre classifier.

## How it works

The [MVSep Mega checkpoint](https://github.com/ZFTurbo/Music-Source-Separation-Training/releases/tag/v1.0.21)
has overlapping instrument families. The preview converts one shared encoder and
nine output masks. Horns uses the wind family, including woodwinds. Strings uses
bowed strings. Adding separate saxophone or trumpet estimates to the wind
estimate could double the same player.

The [author confirmed MIT for these weights](https://github.com/ZFTurbo/Music-Source-Separation-Training/issues/245#issuecomment-5834608838)
and noted that the training audio has separate rights holders. See
[ThirdPartyNotices.md](../ThirdPartyNotices.md) for the license and checkpoint hash.

- Mega runs locally in three-second stereo windows at 44.1 kHz, with 50% overlap.
  The app returns estimates to the recording's rate and frame count.
- When Detailed is already installed, Auto takes drums, bass and piano from it
  and uses Mega for the other instruments. This costs a second inference pass.
  Auto never downloads Detailed. A build without Mega uses installed Detailed
  or the standard HTDemucs model. Fixed choices still work.
- The selection heuristic measures half-second windows across the song.
  A sustained phrase or repeated accents can qualify. Strongly correlated
  estimates and parts already explained by louder estimates are suppressed.
  These thresholds are heuristics, not calibrated probabilities.
- Other is the sample-aligned remainder after subtracting the selected estimates.
  An explicit isolation can split that remainder again. It keeps unrelated
  audio files and settings and solos the new part. A user-supplied or shifted
  Other cannot be split in place. Removing the solo restores the full mix.
  Prior edits to Other still apply to the new remainder.
- A saved Auto layout records the exact parts and their providers. Opening it
  needs the cached WAV files, not a running model. Missing audio falls back to
  original playback. The preview uses its own library and recovery folder and
  opens existing projects as copies. A new saved project may be incompatible
  with Shedcraft 0.1.0.

## Local measurements

M4 Pro, 64 GB. Values after ± are sample standard deviations. All examples
were processed locally. No private recordings, loop audio or model binaries
are included in the repository.

The first set used 24 constructed mixes of 7.8 seconds each, with 108 known
instrument parts. The same performance sometimes appeared in different mixes.
Each reference was RMS-matched before mixing. Half the horn lines were then
attenuated to 25% amplitude. The table measures raw signal-to-error ratio in
dB against each reference before selection or residual correction. Higher is
better. A dash means the model lacks that output.

| Instrument | Parts | Standard | Detailed | Mega |
| --- | ---: | ---: | ---: | ---: |
| Drums | 24 | 8.85 ± 2.88 | 11.69 ± 1.92 | 8.46 ± 2.65 |
| Bass | 24 | 12.54 ± 4.70 | 14.32 ± 2.49 | 13.11 ± 2.75 |
| Guitar | 18 | 6.05 ± 3.15 | 9.35 ± 3.17 | 9.03 ± 2.08 |
| Piano | 12 | 5.94 ± 2.96 | 14.33 ± 2.60 | 12.63 ± 2.75 |
| Horns | 12 | — | — | 7.06 ± 4.72 |
| Strings | 6 | — | — | 11.78 ± 4.78 |
| Organ | 6 | — | — | 8.12 ± 1.06 |
| Synth | 6 | — | — | 6.73 ± 5.63 |

Across 78 shared targets the averages were 8.89 ± 4.46 dB for Standard,
12.36 ± 3.19 for Detailed, 10.66 ± 3.32 for Mega and 12.29 ± 3.07 for
the hybrid. The hybrid number selects the appropriate raw output for each
reference. Its advantage is instrument coverage. The small guitar difference
did not justify changing providers. These comparisons use the app's available
models and do not evaluate standalone one-instrument networks.

The first activity filter found 104 of 108 parts and added ten unwanted
faders. Repeated accents recovered two string parts. A stricter leakage
check and higher synth and organ thresholds reduced unwanted faders to
three, all in synth-led mixes. Two quiet horn lines remained undetected.
These 24 mixes were used for tuning.

A separate test used 12 more mixes with 44 new loop files and no further
tuning. Mega Auto found 40 parts and added four unwanted faders, three
Synth and one Horns. It missed two bass lines, a string part and a synth.
It detected all eight piano and three horn examples. Piano scored
14.13 ± 6.35 dB and horns 17.47 ± 5.21 dB. One detected piano scored only
1.24 dB. These fixtures contain no labeled vocals. Detection does not
guarantee a clean solo.

Three complete recordings, 105 to 279 seconds long, took 20.59, 30.46 and
54.71 seconds in the optimized build with Mega alone. Mean elapsed time was
19.79% ± 0.25 percentage points of recording length. All three saved and
reopened with the selected mix. Summed WAV error relative to the original
ranged from −127.4 to −111.3 dB. On one reference mix, comparing rendered
audio to original playback gave −124.0 dB for Standard Auto and −123.2 dB
for the hybrid. These are reconstruction checks, not listening scores.

The ten-channel real-time sanitizer test measured 3.63% ± 0.08 percentage
points of CPU over five runs. The release audio bridge and offline tests
passed. Minimum and wide window renders were inspected in both appearances.

## Reproducing the checks

Use the pinned Python package versions in `scripts/convert-mega.py` in an
isolated development environment. The script verifies upstream source and
checkpoint hashes. The resulting app uses Swift, Accelerate and Core ML.
It does not run Python or include the original checkpoint.

```sh
python3 -I scripts/convert-mega.py /absolute/path/to/empty-directory
scripts/preview-auto.sh /absolute/path/to/empty-directory/Mega.mlpackage
export SHED_MEGA_MODEL="$PWD/.build/review/Shedcraft Auto.app/Contents/Resources/Mega.mlmodelc"
swift test -c release --filter MegaTests
SHED_AUTO_SONGS=/path/to/local/recordings swift test -c release --filter autoSongs
SHED_AUTO_BENCH=/path/to/fixtures swift test -c release --no-parallel --filter 'instrumentBench|instrumentPresence|instrumentRouting'
SHED_UI_RENDERS="$PWD/.build/review/ui" swift test --filter instrumentRender
swift test -Xswiftc -DSHED_PREVIEW --filter previewPreservesOriginalProject
```

The reference tests accept numbered folders with mix.wav and same-length
files named for each present instrument, such as piano.wav or horns.wav.
The comparison needs the installed Standard model and a verified Detailed
archive at the fixture root named detail.zip. The routing check expects
folder 01 to contain piano and horns. No recording names are logged.
