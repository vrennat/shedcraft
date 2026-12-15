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
