#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Only known artwork, fonts and compiled asset catalogs may be large binary resources.
python3 -I - "$@" <<'PY'
import pathlib, sys
def unexpected(path, data):
    if path.suffix.lower() in {".mlmodel", ".mlpackage", ".mlmodelc", ".onnx", ".whl",
                               ".pth", ".pt", ".safetensors", ".bin", ".tflite", ".npz", ".zip"}:
        return True
    if len(data) <= 100000:
        return False
    if b'\0' not in data:
        try:
            data.decode('utf-8')
            return False
        except UnicodeDecodeError:
            pass
    signatures = {".png": b"\x89PNG", ".icns": b"icns", ".webp": b"RIFF",
                  ".woff2": b"wOF2", ".car": b"BOMStore"}
    return path.suffix not in signatures or not data.startswith(signatures[path.suffix])
assert unexpected(pathlib.Path("mock.data"), bytes(100001))
assert unexpected(pathlib.Path("mock.mlmodel"), b"x")
for root in sys.argv[1:] or ["Models","Resources","Sources"]:
    folder = pathlib.Path(root)
    if folder.is_symlink() or not folder.is_dir():
        sys.exit(f"Missing {root}")
    for entry in folder.rglob("*"):
        if entry.is_symlink() or entry.suffix.lower() in {".mlpackage", ".mlmodelc"}:
            sys.exit(f"Unexpected resource {entry}")
        if entry.is_file() and unexpected(entry, entry.read_bytes()):
            sys.exit(f"Unexpected binary resource {entry}")
print("Model exclusion controls and resource scan passed")
PY
