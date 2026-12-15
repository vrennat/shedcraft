# Blind stretch comparison

## Decision · 2026-12-15

Tanner chose Apple AUTimePitch as the only stretch and pitch processor to
remove two dependencies. One model listener rated 27 blind renders of three
12-second excerpts (drums, electric guitar and vocals) at 25%, 50% and 70%.
Apple won 5 of the 9 comparisons, Signalsmith 2 and Bungee Basic 2. Both
Bungee wins were on drums. The margin was small, the excerpts repeat and
the listener heard mono copies. A human listening test could change the
decision. See [the ratings and method](https://github.com/vrennat/shedcraft/pull/14)
and [amendment 11](DECISIONS.md).

## Historical protocol

The comparison tool and vendored processors were removed together. To repeat
the original protocol, use the tool at commit `86fba73` on a Mac with system
Audio Units. Supply three local excerpts outside Git and a new output directory.

```sh
swift run -c release Bakeoff /tmp/listen drums.wav guitar.aiff voice.m4a
```

Each clip number and speed (25, 50, 70 percent) gets randomized A/B/C WAVs.
One file comes from each of Signalsmith, Bungee Basic and Apple AUTimePitch.
Listen before opening reveal.txt. Rate attack, pitch, vocal clarity and
fatigue independently. Record a preference per speed, then compare the key.
Keep recordings and keys local.

When the system Audio Unit is unavailable, the normal command fails.
Use `--without-au` for a labeled two-engine diagnostic, or
`--signalsmith-only` for the original baseline.

## Blind model listening test · 2026-12-15

**This run gives limited support for Signalsmith as the default.** The model
preferred it for electric guitar at 50% and voice at 25% (2/9). Apple AUTimePitch
won 5/9, including voice at 50% and 70%. Bungee Basic won 2/9, both on drums.
One listener and three excerpts are too little evidence to recommend a switch.
Tanner's shipping default remains Signalsmith.

### Method

One audio-capable model listened to three 12-second excerpts and all 27
full-length renders (three speeds × three engines per clip). Clip 1 was a
drum groove, clip 2 was **electric guitar** and clip 3 was an exposed lead vocal with
backing harmonies. Tanner approved electric guitar in place of acoustic guitar.
The first two clips were separated stems, so some artifacts may come from
separation. Acoustic guitar remains untested.

The release Bakeoff tool at `86fba73` randomized A/B/C separately for each
clip and speed. Inputs were stereo at 44.1 kHz. The model heard 24 kHz mono
copies with RMS levels matched within each triplet. It heard clips in order
1–3, at 70%, 50% and 25% in turn, rotating which letter played first.
All 27 ratings and nine preferences were saved and checked for completeness
before opening the key. Only the preferred letters are decoded below.

### Ratings and preferences

Each A/B/C cell lists **attack / pitch stability / vocal clarity / fatigue**.
The first three scores range from 1 (poor) to 5 (excellent). For fatigue,
1 means little and 5 means severe. This is a short-term impression of how
distracting the artifacts sounded. A dash means no vocal to rate. Drum pitch
refers to the kick's tone. The model chose by ear without summing scores.

| Clip | Speed | A | B | C | Blind pick → engine | What the model heard |
|---|---:|---|---|---|---|---|
| 1 | 25% | 1/3/–/4 | 3/4/–/4 | 2/2/–/5 | B → AUTimePitch | B had a buzzy snare but the clearest pulse. A swelled into hits and C split them in two. |
| 1 | 50% | 4/4/–/2 | 3/3/–/3 | 2/4/–/3 | A → Bungee Basic | A kept an even kick with a sharp leading edge. B sounded like a double hit. |
| 1 | 70% | 3/4/–/2 | 5/4/–/1 | 3/4/–/2 | B → Bungee Basic | B had the tightest kick and crispest backbeat. C left a soft hiss around hits. |
| 2 | 25% | 3/4/–/2 | 2/3/–/3 | 2/2/–/4 | A → AUTimePitch | A swelled slightly before chords, then rang steadily. C stuttered on entry. |
| 2 | 50% | 4/3/–/3 | 4/4/–/2 | 3/5/–/2 | B → Signalsmith | B kept short strokes distinct and sustained notes even. C softened the pick attack. |
| 2 | 70% | 4/4/–/2 | 5/4/–/2 | 4/5/–/1 | C → AUTimePitch | Close call. C had steadier chord tails, B a sharper pick attack. |
| 3 | 25% | 3/4/4/3 | 3/4/4/4 | 2/3/3/4 | A → Signalsmith | A kept the lead connected despite some blur. B had a persistent metallic buzz. |
| 3 | 50% | 4/5/4/2 | 4/3/4/3 | 3/4/3/3 | A → AUTimePitch | A held vowels steady despite grainy sibilants. B fluttered and C blurred syllables. |
| 3 | 70% | 4/4/4/2 | 4/5/5/1 | 5/4/5/2 | B → AUTimePitch | Close call. B kept the lead clear through the harmonies. C had crisper consonants. |

There was one judgment per triplet and one excerpt per instrument or voice.
The nine picks reuse the same three sources, so they cannot establish a
reliable overall ranking or estimate listener agreement. Mono playback also
leaves stereo imaging unchecked. A single model listening to short clips
cannot replace a human ear or assess fatigue over a practice session.

## M2 synthetic diagnostic · 2026-12-13

Same input and CPU protocol as below, n=5 per engine per speed. Percent of
one core, mean ± sample SD. The sandbox permitted linking the SwiftPM release
executable but blocked dSYM generation. Ran the linked Bakeoff directly
with `--synthetic --without-au`. The full command reported AU missing.

| Speed | Signalsmith | Bungee |
|---|---|---|
|25%|0.913 ± 0.012%|0.535 ± 0.006%|
|50%|0.899 ± 0.008%|0.533 ± 0.004%|
|70%|0.964 ± 0.003%|0.541 ± 0.009%|

## Synthetic baseline, 2026-12-13

Apple Silicon arm64, macOS 27.2, Swift 6.4 release. Run
`swift run -c release Bakeoff /tmp/baseline --synthetic --signalsmith-only`.
Signalsmith window 160 ms, hop 20 ms. Three seconds of 440 Hz with decaying 90 Hz pulses, stereo 48 kHz.
Process clock over engine creation, preparation and render divided by rendered
seconds, excluding file I/O. Percent of one core, n=5 per speed, mean ± sample SD.

| Speed | Signalsmith | AUTimePitch |
|---|---|---|
|25%|0.917 ± 0.011%|pending|
|50%|0.893 ± 0.010%|pending|
|70%|0.960 ± 0.006%|pending|

The sandbox returned 0 for an all-types AudioComponentCount query and
AudioComponentFindNext failed for NewTimePitch. The default command fails
explicitly in that case. No real clips or Apple renders were evaluated.
