"""Run in the isolated conversion directory described in docs/six-stem.md."""
import hashlib
import pathlib

import coremltools as ct
import demucs.hdemucs as hd
import demucs.htdemucs as ht
from demucs.states import load_model
import torch

from convert_core import HTDemucsCore
import stemcommon as sc


class ShedCore(HTDemucsCore):
    def forward(self, audio_waveform, spectral_magnitude):
        freq, time = super().forward(audio_waveform, spectral_magnitude)
        return time.flatten(1, 2), freq.flatten(1, 2)


def assemble(time, freq):
    spectra = sc.mask_cac(freq.reshape(1, 6, 4, 2048, 336))
    return sc.ispec(spectra, 343980) + time.reshape(1, 6, 2, 343980)


@torch.no_grad()
def convert():
    checkpoint = pathlib.Path("5c90dfd2-34c22ccb.th")
    digest = hashlib.sha256(checkpoint.read_bytes()).hexdigest()
    if digest != "34c22ccb381c6f9fdbf324f04e1e2fe21aaaf293f5ded163a162697ff9a02ddd":
        raise ValueError("Wrong Demucs checkpoint")
    model = load_model(torch.load(checkpoint, map_location="cpu", weights_only=False)).eval()
    assert model.sources == ["drums", "bass", "other", "vocals", "guitar", "piano"]
    assert model.samplerate == 44100 and model.segment * 44100 == 343980 and model.cac
    torch.manual_seed(7)
    wave = torch.randn(1, 2, 343980) * 0.1
    spec = model._magnitude(model._spec(wave))
    reference = model(wave)
    hd.pad1d = ht.pad1d = sc.pad1d_safe
    core = ShedCore(model).eval()
    torch.testing.assert_close(assemble(*core(wave, spec)), reference, atol=1e-4, rtol=1e-4)
    graph = torch.export.export(core, (wave, spec), strict=False).run_decompositions({})
    cpu = ct.ComputeUnit.CPU_ONLY
    converted = ct.convert(graph, convert_to="mlprogram", minimum_deployment_target=ct.target.macOS15,
                           compute_precision=ct.precision.FLOAT32, compute_units=cpu)
    schema = converted.get_spec()
    names = {(1, 2, 343980): "audio_waveform", (1, 4, 2048, 336): "spectral_magnitude",
             (1, 12, 343980): "time_output", (1, 24, 2048, 336): "freq_output"}
    for feature in list(schema.description.input) + list(schema.description.output):
        name = names.pop(tuple(feature.type.multiArrayType.shape))
        if feature.name != name:
            ct.models.utils.rename_feature(schema, feature.name, name)
    assert not names
    package = "HTDemucs6.mlpackage"
    ct.models.MLModel(schema, weights_dir=converted.weights_dir, compute_units=cpu).save(package)
    network = ct.models.MLModel(package, compute_units=cpu)
    result = network.predict({"audio_waveform": wave.numpy(), "spectral_magnitude": spec.numpy()})
    actual = assemble(*(torch.from_numpy(result[key].copy()).float()
                        for key in ("time_output", "freq_output")))
    for index, name in enumerate(model.sources):
        a, b = [tensor[0, index].flatten().double() for tensor in (actual, reference)]
        corr = torch.corrcoef(torch.stack((a, b)))[0, 1].item()
        relative = ((a - b).norm() / b.norm()).item()
        print(name, "correlation", corr, "relative RMS", relative)
        assert corr > 0.999 and relative < 0.03


if __name__ == "__main__":
    convert()
