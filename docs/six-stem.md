# Six-stem separation

New songs use **6 stems** by default in Shedcraft 0.1.0. The first import
downloads the 66 MB HTDemucs model and separates Drums, Bass, Vocals, Other,
Guitar and Piano on your Mac. Other instruments can bleed into Piano, and
you may hear [artifacts](https://github.com/adefossez/demucs/blob/829d21890023800713e5dd231c67e43ecc06069b/README.md#L39-L40)
when you solo it.

To keep guitar and piano together in Other, open **Mix** (or **Original**),
choose **4 stems** and click **Separate Again…**. The four-stem model is a
separate 79 MB download on first use. To switch back, choose **6 stems** and
repeat. **Analyze → Separate Stems** reruns the song’s current model.

A successful split replaces all parts, including imported files, in one undo
step. Level, mute, solo, pitch and EQ settings carry over for instruments in
both mixes. If separation fails, the previous mix stays in place. **Replace
a stem with a file** changes only the chosen part. A generated four-stem mix
offers four replacement slots because Other already includes guitar and piano.

## Artifact and provenance

The project stores the successful separator ID in `separationModel` (schema 2).
Demucs code is MIT licensed. Its
[maintainer says the weight license is unclear](https://github.com/adefossez/demucs/blob/829d21890023800713e5dd231c67e43ecc06069b/README.md#L319-L326),
including for `htdemucs_6s`, trained on Meta’s internal data.

The [original checkpoint](https://dl.fbaipublicfiles.com/demucs/hybrid_transformer/5c90dfd2-34c22ccb.th)
is 54,996,327 bytes. Its SHA-256 is
`34c22ccb381c6f9fdbf324f04e1e2fe21aaaf293f5ded163a162697ff9a02ddd`.
The converter verifies the full hash before deserializing. It uses the
[MIT two-branch converter](https://github.com/tsyrenov1987/demucs-coreml-ios/tree/8bc00d620eada4c75dc668c37704feb675be2f59/convert)
as a build tool. The app uses its existing Accelerate transforms and CPU-only Core ML path.

A custom-trained replacement can use the same contract. Supply stereo audio at
44,100 Hz in 343,980-frame windows and the real/imaginary channels of its complex spectrum.
Use Float32 inputs `audio_waveform` [1, 2, 343980] and `spectral_magnitude` [1, 4, 2048, 336].
Return `time_output` [1, 12, 343980] and `freq_output` [1, 24, 2048, 336] in checkpoint order
(drums, bass, other, vocals, guitar, piano). Update the registry pin and attribution,
then repeat parity and listening checks.

### Published archive

[HTDemucs6.mlpackage.zip](https://github.com/vrennat/shedcraft/releases/download/models-htdemucs-6s-v1/HTDemucs6.mlpackage.zip)
is **66,097,287 bytes**, SHA-256
`81f74eda978a5f586a81c5945b4b5b7bee96496df8b4f0c071a704f1ebe65b05`.
Rebuilding can change archive bytes. For a replacement, update the registry URL and
both pins, then run `scripts/generate-notices.sh > ThirdPartyNotices.md`.
Run `SHED_VERIFY_SIX_DOWNLOAD=1 swift test --filter publishedSixStemModel`
to verify a fresh download and Core ML prediction in a temporary directory.

### Rebuilding outside the repository

From the checkout, use an empty scratch directory and Python 3.13. Only the conversion
environment needs Python packages. Coremltools 9 warns that Torch 2.11 is outside
its tested range. Keep the numerical check enabled.

```sh
set -eu
repo=$PWD
mkdir -p "$HOME/Developer/_notes/scratch/six-stem-model"
cd "$HOME/Developer/_notes/scratch/six-stem-model"
export TMPDIR="$PWD" TORCH_HOME="$PWD/torch" PIP_NO_CACHE_DIR=1
python3.13 -m venv .venv
.venv/bin/python -m pip install torch==2.11.0 torchaudio==2.11.0 coremltools==9.0 \
  numpy==2.4.6 einops==0.8.2 demucs==4.0.1
ref=8bc00d620eada4c75dc668c37704feb675be2f59
for f in convert_core.py stemcommon.py; do
  curl -fsSLO "https://raw.githubusercontent.com/tsyrenov1987/demucs-coreml-ios/$ref/convert/$f"
done
curl -fsSLO https://dl.fbaipublicfiles.com/demucs/hybrid_transformer/5c90dfd2-34c22ccb.th
cp "$repo/scripts/convert-demucs.py" .
.venv/bin/python convert-demucs.py
zip -X -9 HTDemucs6.mlpackage.zip HTDemucs6.mlpackage/Manifest.json \
  HTDemucs6.mlpackage/Data/com.apple.CoreML/model.mlmodel \
  HTDemucs6.mlpackage/Data/com.apple.CoreML/weights/weight.bin
unzip -t HTDemucs6.mlpackage.zip
stat -f '%z' HTDemucs6.mlpackage.zip
shasum -a 256 HTDemucs6.mlpackage.zip
```

## Verification on 2026-12-15

These historical checks cover the model conversion and raw separation on one
recording. They exclude the rest of the app’s import process.

On one 7.8-second seeded stereo noise input, the converter compared the stock
PyTorch forward pass with each reconstructed Core ML output **before** balancing.
Every correlation exceeded 0.99999999. The table gives RMS error divided by
the corresponding reference RMS. Repeating conversion reproduced the same values.

The other three columns measure the **raw** outputs for song A, a different test.
They show the percent of each stem's stereo spectral power in nonoverlapping bands
(2,048-point Hann windows, 50% overlap, excluding DC and Nyquist).

| Output | Relative RMS error | Below 250 Hz | 250–4,000 Hz | Above 4,000 Hz |
| --- | ---: | ---: | ---: | ---: |
| Drums | 7.49e-6 | 0.22% | 1.28% | 98.49% |
| Bass | 5.78e-5 | 79.86% | 12.10% | 8.04% |
| Other | 7.20e-5 | 0.003% | 99.48% | 0.52% |
| Vocals | 7.73e-5 | 2.03% | 91.19% | 6.78% |
| Guitar | 1.02e-4 | 0.003% | 99.97% | 0.024% |
| Piano | 2.31e-5 | 1.72% | 15.87% | 82.41% |

Guitar is midrange-dominant, consistent with guitar but also with other instruments.
Piano is unusually bright, with 74.38% of its energy in the stereo difference.
These measurements cannot identify the instruments or establish useful isolation.
Source labels come from the checkpoint and the per-output comparison.

Song A was 190.264 seconds at 44.1 kHz. Five fresh Release test processes on an
M4 Pro with 64 GB each ran 33 windows. Mean ± sample SD was **19.891 ± 0.555 s**
from archive read through raw source-rate output, including model compilation.
Prediction alone took **15.107 ± 0.928 s**. Process peak RSS through that stage
was **1,343.7 ± 5.8 MiB**, maximum **1,353.9 MiB**. The source was decoded before
timing. No song audio was written. WAV staging and playback are outside this timing.

After assigning the residual to Other, summing the six Float32 stems in mixer
order at unity gave relative RMS error **6.2074e-8 left, 6.1998e-8 right** and
peak absolute error **5.9605e-8** on both channels. This measures reconstruction
before 24-bit quantization. A separate synthetic test covers WAV staging.

To repeat, set `SHED_STEM_PROJECT` to a local library package and
`SHED_SIX_ARCHIVE` to the absolute ZIP path. Run
`swift test -c release --filter measureRawStems`. The probe reads the source
bookmark and verifies the recording hash without opening or saving the project.
