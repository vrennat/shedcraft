# M1 listening test

Run on a Mac with the system Audio Units available. Supply three local excerpts
(drum groove, acoustic guitar, exposed vocal) outside Git. Use a new output directory.

```sh
swift run -c release Bakeoff /tmp/listen drums.wav guitar.aiff voice.m4a
```

Each clip number and speed (25, 50, 70 percent) gets randomized A/B/C WAVs.
Two engines are available in the harness, so one is randomly repeated as a
consistency check. Listen without inspecting reveal.txt. Rate transients, pitch,
vocal clarity and fatigue independently, record a preference at each speed,
then compare the key. Keep audio and reveal files local. Record the owner and
tester decision in decisions-log.md. No listening decision has been made.

Bungee f52feafedd8e7423982daba1a9a48f7ddfd76f85 requires Eigen and PFFFT
submodules and cxxopts for its CLI. Recursive clone failed resolving github.com.
The file connector could retrieve CMakeLists.txt and .gitmodules but cannot
checkout recursive trees. No local Eigen/PFFFT installation was available.
Revisit on a network-enabled build host. This is an acquisition failure.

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
