Signalsmith headers in Sources/ShedDSP/vendor use the MIT license. The original notices accompany the headers.

* [Signalsmith Stretch](https://github.com/Signalsmith-Audio/signalsmith-stretch/tree/88061fd4eda56a2353c5d65c74aa3f4ccf76f9da) — 88061fd4eda56a2353c5d65c74aa3f4ccf76f9da (stretch/LICENSE.txt)
* [Signalsmith Linear](https://github.com/Signalsmith-Audio/linear/tree/7bb1c8f36794d6980080ce817c91f8da8fe56a66) — 7bb1c8f36794d6980080ce817c91f8da8fe56a66 (signalsmith-linear/LICENSE.txt)

## Time stretching

The unmodified MPL-2.0 sources are available in this repository under
Sources/ShedDSP/vendor/bungee and from the revisions linked below. The
MPL-2.0 text accompanies the binary as Bungee-LICENSE.txt.

* [Bungee Basic](https://github.com/bungee-audio-stretch/bungee/tree/f52feafedd8e7423982daba1a9a48f7ddfd76f85) by Parabola Research Limited, MPL-2.0.
* [Eigen](https://github.com/eigenteam/eigen-git-mirror/tree/c29c800126982c561e8d0b9255dc65474cd98de3) headers, MPL-2.0 with EIGEN_MPL2_ONLY.
* [PFFFT](https://github.com/bungee-audio-stretch/pffft/tree/02fe7715a5bf8bfd914681c53429600f94e0f536) by Julien Pommier, FFTPACK terms reproduced in PFFFT-LICENSE.txt. The separate FFTPACK reference implementation is unused.
* AUTimePitch is part of macOS.

## Identity

Tape deck artwork is Apache-2.0. Inter and IBM Plex Mono web fonts retain
their SIL Open Font License 1.1 notices in Resources/Brand/web/fonts.
The app uses system text and includes only the icon from the artwork pack.

## Key detection

The weights that score each of the 24 keys (Sources/ShedAnalysis/Harmony.swift) are
numbers fitted on annotated recordings. The training songs are not included.

* [GiantSteps Key Dataset](https://zenodo.org/records/4153506), key annotations for electronic dance music previews, CC BY-SA 4.0. Credit to its authors as listed on the record.
* [Schubert Winterreise Dataset](https://zenodo.org/records/10839767), chord and key annotations, CC BY 3.0 on the record. Credit to its authors as listed there.
* [AAM: Artificial Audio Multitracks Dataset](https://zenodo.org/records/5794629), rendered band mixes, CC BY 4.0. Credit to its authors as listed on the record.

Songs from the RWC Music Database are used only to measure accuracy, never to fit anything.

## Beat tracking

The log-mel, chunking and minimal postprocessing routines adapt
[Beat This!](https://github.com/CPJKU/beat_this) by CPJKU. Model weights
are an optional download.

MIT License

Copyright (c) 2024 Institute of Computational Perception, JKU Linz, Austria

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

## MusicXML 4.0 validation schemas (tests only)

[W3C MusicXML v4.0](https://github.com/w3c/musicxml/tree/v4.0/schema)
supplies musicxml.xsd, xlink.xsd and the W3C XML namespace schema xml.xsd.
Copyright © 2004–2021 the Contributors to the MusicXML Specification,
published by the W3C Music Notation Community Group under the
[W3C Community Final Specification Agreement](https://www.w3.org/community/about/agreements/final/).
Original notices remain in the schemas. Shedcraft uses relative imports for
offline validation and normalizes line endings and trailing whitespace.

## Note transcription and online playback

Shedcraft uses the window and output conventions of Spotify’s
[Basic Pitch 0.4.0](https://pypi.org/project/basic-pitch/0.4.0/), Apache-2.0.
The Apache license accompanies the app in LICENSE. Shedcraft implements
its own Swift note decoder. The optional download supplies the ICASSP 2022
Core ML package. No Python runtime or Python package is installed.

YouTube import runs a user-installed [yt-dlp](https://github.com/yt-dlp/yt-dlp).
Neither yt-dlp nor its runtime is distributed with Shedcraft.

## Optional model downloads

No model files are bundled. The following entries come from Models/registry.json.

### [HTDemucs v4 · 4 stems](https://github.com/adefossez/demucs)

Code license MIT. The conversion is labeled MIT. Upstream weight rights are unclear. Training includes MUSDB18-HQ with research and noncommercial restrictions. Download only for personal research if permitted. No audio is uploaded.

[Archive](https://huggingface.co/mlboydaisuke/coreml-zoo/resolve/0ec3e8810048ca0c5f86ef598942634306a9e2f3/demucs/HTDemucs_SourceSeparation_F32.mlpackage.zip) · SHA-256 `0fbb941e15a5b2fa425d14fe630ed4c14b6dee72780c1f5b2b05f58803bce5f7`

### [HTDemucs v4 · 6 stems](https://dl.fbaipublicfiles.com/demucs/hybrid_transformer/5c90dfd2-34c22ccb.th)

Code license MIT. The Demucs maintainer says the htdemucs_6s weight license is unclear. The code license covers the code only.

[Archive](https://github.com/vrennat/shedcraft/releases/download/models-htdemucs-6s-v1/HTDemucs6.mlpackage.zip) · SHA-256 `81f74eda978a5f586a81c5945b4b5b7bee96496df8b4f0c071a704f1ebe65b05`

### [Beat This! · beats and downbeats](https://github.com/CPJKU/beat_this)

Code license MIT. Beat This! final0 weights and the third-party Core ML conversion by jessengatai are MIT licensed. Some training recordings are copyrighted or have limited Creative Commons licenses. Assess whether this affects your use. No audio is uploaded.

[Archive](https://huggingface.co/jessengatai/supracut-beat-this/resolve/33fe1a5a3edb44f6063d71e549d8ea774a41eaa1/BeatThis.mlmodelc.zip) · SHA-256 `0464b7497165e82cf68e94bfd3aecf989cb88be3c6ba0ca4ae3f3657cafcd4b5`

### [Basic Pitch · note contours](https://github.com/spotify/basic-pitch)

Code license Apache-2.0. Spotify Basic Pitch weights are Apache-2.0. Training includes datasets with noncommercial terms. Only the Core ML package is unpacked. No Python code runs and no audio is uploaded.

[Archive](https://files.pythonhosted.org/packages/99/0e/3a36d22562daeb0ae3c78ac78da3f8dba96543c5576ed57d4acb8ddbab5b/basic_pitch-0.4.0-py2.py3-none-any.whl) · SHA-256 `738adb503aae7fdfc7d1e1511aa0ce35052315f260a19531ef4c356708425db0`
