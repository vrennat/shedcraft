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

YouTube playback uses the [YouTube IFrame Player API](https://developers.google.com/youtube/iframe_api_reference)
through Apple's WebKit. The external yt-dlp project is linked for reference only.

## Optional model downloads

No model files are bundled. The following entries come from Models/registry.json.
