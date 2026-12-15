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

## Bundled instrument model

Shedcraft uses a converted subset of Roman Solovyev’s
[MVSep Mega 53](https://github.com/ZFTurbo/Music-Source-Separation-Training/releases/tag/v1.0.21)
checkpoint, [published under MIT by the author](https://github.com/ZFTurbo/Music-Source-Separation-Training/issues/245#issuecomment-5834608838).
The [original checkpoint](https://github.com/ZFTurbo/Music-Source-Separation-Training/releases/download/v1.0.21/mvsep_mega_model_bs_roformer_53_stems_v1.ckpt)
has SHA-256 `c62820893bbf86d4e734f966bd142d9157cfc8bb8e79e9d8f9ea553f3ff3519f`.

MIT License

Copyright (c) 2024 Roman Solovyev (ZFTurbo)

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

## Separate model downloads

The first import can download Beat This!, Basic Pitch and HTDemucs v4 (6 stems).
Auto also recognizes previously installed HTDemucs v4 (4 stems) and
BS RoFormer SW Fixed models. Their original sources are listed below.

### [HTDemucs v4 · 4 stems](https://github.com/adefossez/demucs)

Code license MIT. The conversion is labeled MIT. Upstream weight rights are unclear. Training includes MUSDB18-HQ with research and noncommercial restrictions. Download only for personal research if permitted. No audio is uploaded.

[Archive](https://huggingface.co/mlboydaisuke/coreml-zoo/resolve/0ec3e8810048ca0c5f86ef598942634306a9e2f3/demucs/HTDemucs_SourceSeparation_F32.mlpackage.zip) · SHA-256 `0fbb941e15a5b2fa425d14fe630ed4c14b6dee72780c1f5b2b05f58803bce5f7`

### [HTDemucs v4 · 6 stems](https://dl.fbaipublicfiles.com/demucs/hybrid_transformer/5c90dfd2-34c22ccb.th)

Code license MIT. The Demucs maintainer says the htdemucs_6s weight license is unclear. The code license covers the code only.

[Archive](https://github.com/vrennat/shedcraft/releases/download/models-htdemucs-6s-v1/HTDemucs6.mlpackage.zip) · SHA-256 `81f74eda978a5f586a81c5945b4b5b7bee96496df8b4f0c071a704f1ebe65b05`

### [BS RoFormer SW Fixed · 6 stems](https://huggingface.co/jarredou/BS-ROFO-SW-Fixed)

Code license MIT (Jon Kubis’s conversion and driver code only). No license has been verified for jarredou’s model weights. Download only if permitted. Shedcraft extracts only the Core ML package and runs no code from the archive.

[Archive](https://github.com/jonkubis/BS-ROFO-SW-Fixed-CoreML/releases/download/v0.1.0/BS-ROFO-SW-Fixed-CoreML-v0.1.0.zip) · SHA-256 `eb420c4fc20175fbfe9a7f32b8fef3ab1dd3a814915ae5db4b4ca29238519794`

### [Beat This! · beats and downbeats](https://github.com/CPJKU/beat_this)

Code license MIT. Beat This! final0 weights and the third-party Core ML conversion by jessengatai are MIT licensed. Some training recordings are copyrighted or have limited Creative Commons licenses. Assess whether this affects your use. No audio is uploaded.

[Archive](https://huggingface.co/jessengatai/supracut-beat-this/resolve/33fe1a5a3edb44f6063d71e549d8ea774a41eaa1/BeatThis.mlmodelc.zip) · SHA-256 `0464b7497165e82cf68e94bfd3aecf989cb88be3c6ba0ca4ae3f3657cafcd4b5`

### [Basic Pitch · note contours](https://github.com/spotify/basic-pitch)

Code license Apache-2.0. Spotify Basic Pitch weights are Apache-2.0. Training includes datasets with noncommercial terms. Only the Core ML package is unpacked. No Python code runs and no audio is uploaded.

[Archive](https://files.pythonhosted.org/packages/99/0e/3a36d22562daeb0ae3c78ac78da3f8dba96543c5576ed57d4acb8ddbab5b/basic_pitch-0.4.0-py2.py3-none-any.whl) · SHA-256 `738adb503aae7fdfc7d1e1511aa0ce35052315f260a19531ef4c356708425db0`
