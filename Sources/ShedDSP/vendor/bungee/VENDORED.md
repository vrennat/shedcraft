# Bungee (vendored for the engine selector)

Fetched by the Conductor on 2026-12-13 outside the build sandbox. Sources only; no binaries.

| Component | Upstream | Commit | License |
|---|---|---|---|
| Bungee (`bungee/`, `src/`) | https://github.com/bungee-audio-stretch/bungee | f52feafedd8e7423982daba1a9a48f7ddfd76f85 | MPL-2.0 (`LICENSE`) |
| Eigen headers (`eigen/Eigen`) | https://github.com/eigenteam/eigen-git-mirror | c29c800126982c561e8d0b9255dc65474cd98de3 | MPL-2.0; build with `EIGEN_MPL2_ONLY` so no LGPL file can be included |
| PFFFT (`pffft/`) | https://github.com/bungee-audio-stretch/pffft | 02fe7715a5bf8bfd914681c53429600f94e0f536 | BSD-style (header of `pffft.c`); `fftpack.c` under its original FFTPACK terms (header) |

cxxopts (Bungee's command-line tool only) is not vendored.
