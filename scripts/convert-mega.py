"""Convert MVSep Mega BS-RoFormer v1 to a fixed three-second mask predictor.

Run python -I scripts/convert-mega.py <empty-build-directory> on macOS 15+.
Tested with Python 3.13.18, torch 2.11.0, coremltools 9.0, numpy 2.4.6,
PyYAML 6.0.5, einops 0.8.2, rotary-embedding-torch 0.3.5, beartype 0.14.1.
Keep the build directory outside the checkout. Downloads are cached there.
"""
import hashlib
import subprocess
import sys
from pathlib import Path

import coremltools as ct
import numpy as np
import torch
import yaml

HEADS = "drums bass vocal guitar piano wind bowed_strings organ synth double_bass woodwind".split()
SHAPE = (1, 259, 4100)
REPO = "ZFTurbo/Music-Source-Separation-Training"
RAW = f"https://raw.githubusercontent.com/{REPO}/ea7eb9c20ea0e3f94368a30fc1654b51cdd55789"
RELEASE = f"https://github.com/{REPO}/releases/download/v1.0.21/mvsep_mega_model_bs_roformer_53_stems"


def fetch(path, url, digest):
    if not path.exists():
        path.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(["curl", "-fL", "--retry", "3", "-o", path, url], check=True)
    with path.open("rb") as stream:
        if hashlib.file_digest(stream, "sha256").hexdigest() != digest:
            raise ValueError(f"SHA-256 mismatch for {path}")
    return path


def load_net(root):
    for name, digest in [
        ("attend", "0459d799ade55541df2994b0becf7aec12214491360c5a06e346f6d615eaed15"),
        ("bs_roformer", "e6b3643ae040e63d77730313341109ca123c14f05f5a98b27a48e497b9ae3d70"),
    ]:
        source = f"models/bs_roformer/{name}.py"
        fetch(root / source, f"{RAW}/{source}", digest)
    config = fetch(root / "model.yaml", RELEASE + ".yaml",
                   "7e198062a251587088adb91215a4f44ab59e67bd62fcc805cf54d6e7dfc51103")
    weights = fetch(root / "model.ckpt", RELEASE + "_v1.ckpt",
                    "c62820893bbf86d4e734f966bd142d9157cfc8bb8e79e9d8f9ea553f3ff3519f")
    sys.path.insert(0, str(root))
    from models.bs_roformer.bs_roformer import BSRoformer

    cfg = yaml.safe_load(config.read_text().replace("!!python/tuple", ""))
    labels = cfg["training"]["instruments"]
    # Core ML feature names cannot contain the hyphen in the upstream label.
    labels[labels.index("double-bass")] = "double_bass"
    indices = {str(labels.index(name)): str(i) for i, name in enumerate(HEADS)}
    options = cfg["model"]
    for key in ("freqs_per_bands", "multi_stft_resolutions_window_sizes"):
        options[key] = tuple(options[key])
    options["num_stems"] = len(HEADS)
    net = BSRoformer(**options)
    selected = {}
    for key, value in torch.load(weights, map_location="cpu", weights_only=True, mmap=True).items():
        if key.startswith("mask_estimators."):
            prefix, index, tail = key.split(".", 2)
            if index not in indices:
                continue
            key = f"{prefix}.{indices[index]}.{tail}"
        selected[key] = value
    net.load_state_dict(selected, strict=True)
    return net.eval()


class Masks(torch.nn.Module):
    def __init__(self, net):
        super().__init__()
        self.net = net

    def forward(self, spec):
        x = self.net.band_split(spec)[0]
        for time, frequency in self.net.layers:
            x = frequency(time(x.transpose(0, 1)).transpose(0, 1))
        features = self.net.final_norm(x.unsqueeze(0))
        return tuple(head(features) for head in self.net.mask_estimators)


def convert(net, spec):
    # Populate fixed-size rotary caches before tracing to fold their einsums.
    Masks(net)(spec)
    graph = torch.jit.trace(Masks(net).eval(), spec, check_trace=False)
    # coremltools 9 casts one-element arrays directly, disallowed by NumPy 2.4.
    from coremltools.converters.mil.frontend.torch import ops
    original_cast = ops._cast

    def cast(context, node, dtype, name):
        class Scalar(dtype if dtype != bool else int):
            def __new__(cls, value):
                return dtype(np.asarray(value).item())
        return original_cast(context, node, Scalar, name)

    ops._cast = cast
    try:
        return ct.convert(
            graph,
            inputs=[ct.TensorType(name="spec", shape=SHAPE, dtype=np.float16)],
            outputs=[ct.TensorType(name=name, dtype=np.float16) for name in HEADS],
            minimum_deployment_target=ct.target.macOS15,
            compute_units=ct.ComputeUnit.CPU_AND_GPU,
        )
    finally:
        ops._cast = original_cast


@torch.no_grad()
def main(root):
    torch.set_num_threads(3)
    net = load_net(root)
    audio = torch.randn(2, 132300, generator=torch.Generator().manual_seed(73)) * 0.05
    window = net.stft_window_fn()
    z = torch.stft(audio, **net.stft_kwargs, window=window, return_complex=True)
    spec = torch.view_as_real(z).permute(2, 1, 0, 3).reshape(SHAPE).contiguous()
    model = convert(net, spec)
    # The Python prediction bridge widens half precision arrays to float32.
    # Check the ABI on the model itself, including the tuple-to-name mapping.
    schema = model.get_spec().description
    for features, names in [(schema.input, ["spec"]), (schema.output, HEADS)]:
        for feature, name in zip(features, names, strict=True):
            array = feature.type.multiArrayType
            if (feature.name != name or tuple(array.shape) != SHAPE
                    or array.dataType != ct.proto.FeatureTypes_pb2.ArrayFeatureType.FLOAT16):
                raise ValueError(f"Unexpected schema for {name}: {feature}")
    result = model.predict({"spec": spec.half().numpy()})
    reference = net(audio.unsqueeze(0))[0]
    # Reference waveforms for MegaTests.referenceWaveforms, outside the package.
    audio.numpy().tofile(root / "x.bin")
    for name, target in zip(HEADS, reference, strict=True):
        target.numpy().tofile(root / f"{name}.f32")
        out = result[name]
        if out.shape != SHAPE or not np.isfinite(out).all():
            raise ValueError(f"Invalid mask for {name}")
        mask = torch.view_as_complex(torch.from_numpy(out).float().reshape(259, 1025, 2, 2))
        estimated = z * mask.permute(2, 1, 0)
        estimated[:, 0] = 0
        waveform = torch.istft(estimated, **net.stft_kwargs, window=window, length=audio.size(-1))
        error = (waveform - target).norm() / target.norm()
        print(name, "relative waveform error", error.item())
        if not error < 0.05:
            raise ValueError(f"Core ML prediction differs for {name}")
    package = root / "Mega.mlpackage"
    model.save(str(package))
    # Stable protobuf map order allows release builds to verify the graph.
    graph = package / "Data/com.apple.CoreML/model.mlmodel"
    spec = ct.proto.Model_pb2.Model.FromString(graph.read_bytes())
    graph.write_bytes(spec.SerializeToString(deterministic=True))


if __name__ == "__main__":
    main(Path(sys.argv[1]).resolve())
