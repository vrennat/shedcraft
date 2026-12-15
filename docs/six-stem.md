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

## Detailed separation

If Piano is faint, choose **6 · Detailed** in **Mix** and click **Separate
Again…**. This runs [BS-RoFormer SW](https://github.com/jonkubis/BS-ROFO-SW-Fixed-CoreML/releases/tag/v0.1.0)
on all six parts. New imports still use HTDemucs. The first explicit split
downloads 327,642,134 bytes. The model stays on this Mac. Projects saved
with the new separator ID require a build that recognizes it. Keep a
separate copy before switching if you also use 0.1.0.

The app verifies the archive against the registry, extracts just the three
Core ML files and runs inference with CPU and GPU. The network predicts
bass, drums, other, vocals, guitar and piano in that order. Each 130,560-frame
stereo segment uses a centered 2,048-point Hann transform at 44.1 kHz with a
512-frame hop. Adjacent segments crossfade over half their length. The
[port's MIT license](https://github.com/jonkubis/BS-ROFO-SW-Fixed-CoreML#credits--licensing)
covers conversion and driver code. We have not verified a license for the
[underlying weights](https://huggingface.co/jarredou/BS-ROFO-SW-Fixed).
The app bundles neither weights nor the upstream driver.

### Piano check

A local development test used 12 sets of Apple Loops, six with acoustic
piano and six with electric piano. Each backing combined a guitar, bass,
beat and synth pad. The first three and piano were matched by stereo RMS,
with the pad at 60% of that level. We repeated each 130,560-frame excerpt
three times and scored the middle copy, then repeated the test with piano
at 40% level and with piano removed. The resulting 36 segments ran as a
single 319.74-second recording through each native separator.

| Piano condition | 6 stems | 6 · Detailed |
| --- | ---: | ---: |
| Matched level, higher is better | 4.42 ± 3.57 dB | 14.84 ± 4.32 dB |
| Quiet, higher is better | 1.85 ± 1.93 dB | 9.64 ± 4.53 dB |
| Absent, lower is better | −61.70 ± 3.87 dB | −87.28 ± 21.92 dB |

Values are means ± sample standard deviations across 12 clips per row.
The first two rows measure the ratio of reference piano energy to squared
error, without gain or timing correction. The last measures energy in the
Piano stem relative to the input. Detailed improved 11 of 12 clips in each
row. One synth pad leaked strongly into Piano (−18.14 dB relative to the
mix with piano absent). These constructed mixtures cannot establish
isolation quality on a particular commercial recording.

One optimized run per model took 32.2 s for HTDemucs and 68.6 s for
Detailed on that fixture, including model loading and stem creation.
Timing variance is unknown. To verify a fresh download and a short split
in temporary storage, run
`SHED_VERIFY_DETAILED_DOWNLOAD=1 swift test --filter publishedDetailedModel`.
For offline inference, set `SHED_ROFORMER_ARCHIVE` to the verified ZIP and
run `swift test --filter RoFormerTests`.

## HTDemucs artifact and provenance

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
