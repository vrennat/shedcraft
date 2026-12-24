"""Stage the verified eleven-head Mega model for a local release build.

Takes the Mega.mlpackage from convert-mega.py and compiles it, or takes the
Mega.mlmodelc that shipped in Shedcraft 0.1.1 as it is.
"""
import hashlib
import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path

GRAPH = Path("Data/com.apple.CoreML/model.mlmodel")
WEIGHTS = Path("Data/com.apple.CoreML/weights/weight.bin")
WEIGHT_SHA = "ba37ef4fb115d475b6a394a25c5eeb679a0c04b2e6cd6e15c0e6afd09c49d492"
GRAPH_SHA = "784037b1360130f7b3aca846990f8dec5e1a9a9411ede9cc046df8a9f0136368"
WEIGHT_SIZE = 324979536
# The compiled model in the notarized Shedcraft 0.1.1. Another version of Core ML's
# compiler can write other bytes from the same package.
COMPILED = {
    "analytics/coremldata.bin":
        (243, "94bf75b6e4825f8a18bdd8ec7c241fa5625e118a6f676cb32913aa1b0f3e0633"),
    "coremldata.bin": (629, "00b72a6b807a2fea3f841fb185243e572e37eaaf640baa18cea66fff089658ca"),
    "metadata.json": (5195, "21321a48dfae5ff7b12f0e05b5435eabb4c9f89ff6945fabce91252aa39e7a22"),
    "model.mil": (2620041, "40740b982a135bd26cd26a8ed57e69509c512392748e9e55ba24b63d170674de"),
    "weights/weight.bin": (WEIGHT_SIZE, WEIGHT_SHA),
}


def verify(path, size, digest):
    if path.stat().st_size != size or hashlib.sha256(path.read_bytes()).hexdigest() != digest:
        sys.exit(f"Unexpected Mega artifact: {path.name}")


def manifest(path):
    # Core ML assigns random UUIDs to both entries. Only their roles are fixed.
    if path.stat().st_size > 4096:
        sys.exit("Oversized Mega manifest")
    data = json.loads(path.read_text(encoding="utf-8"))
    entries = data.get("itemInfoEntries", {})
    root = data.get("rootModelIdentifier")
    if len(entries) != 2 or root not in entries or not all(
        re.fullmatch(r"[A-Fa-f0-9]{8}(?:-[A-Fa-f0-9]{4}){3}-[A-Fa-f0-9]{12}", k) for k in entries
    ):
        sys.exit("Invalid Mega identifiers")
    other, = set(entries) - {root}

    def entry(name, description):
        return {"author": "com.apple.CoreML", "name": name, "description": description,
                "path": f"com.apple.CoreML/{name}"}

    expected = {"fileFormatVersion": "1.0.0", "rootModelIdentifier": root, "itemInfoEntries": {
        root: entry("model.mlmodel", "CoreML Model Specification"),
        other: entry("weights", "CoreML Model Weights"),
    }}
    if data != expected:
        sys.exit("Unexpected Mega manifest")
    return json.dumps(expected)


def compile_mega(source, stage):
    expected = {Path("Manifest.json"), GRAPH, WEIGHTS, GRAPH.parent, WEIGHTS.parent, Path("Data")}
    if source.is_symlink() or not source.is_dir():
        sys.exit("SHED_MEGA_PACKAGE must point to a local Mega.mlpackage")
    for item in source.rglob("*"):
        if item.is_symlink() or item.relative_to(source) not in expected:
            sys.exit(f"Unexpected Mega entry: {item.name}")
    # Compile only verified bytes, even if the original package changes during the build.
    with tempfile.TemporaryDirectory(dir=stage) as temp:
        package = Path(temp) / "Mega.mlpackage"
        (package / WEIGHTS.parent).mkdir(parents=True)
        (package / "Manifest.json").write_text(manifest(source / "Manifest.json"), encoding="utf-8")
        for path, size, digest in [(GRAPH, 2494823, GRAPH_SHA), (WEIGHTS, WEIGHT_SIZE, WEIGHT_SHA)]:
            item = source / path
            if not item.is_file() or item.stat().st_size != size:
                sys.exit(f"Missing or wrong-sized Mega artifact: {path.name}")
            (package / path).write_bytes(item.read_bytes())
            verify(package / path, size, digest)
        subprocess.run(["xcrun", "coremlcompiler", "compile", package, temp], check=True)
        compiled = Path(temp) / "Mega.mlmodelc"
        verify(compiled / "weights/weight.bin", WEIGHT_SIZE, WEIGHT_SHA)
        compiled.rename(stage / compiled.name)


def copy_compiled(source, stage):
    expected = {Path(p) for p in COMPILED} | {Path(p).parent for p in COMPILED}
    if source.is_symlink() or not source.is_dir():
        sys.exit("SHED_MEGA_PACKAGE must point to a local Mega.mlmodelc")
    for item in source.rglob("*"):
        if item.is_symlink() or item.relative_to(source) not in expected:
            sys.exit(f"Unexpected Mega entry: {item.name}")
    with tempfile.TemporaryDirectory(dir=stage) as temp:
        compiled = Path(temp) / "Mega.mlmodelc"
        for path, (size, digest) in COMPILED.items():
            item = source / path
            if not item.is_file() or item.stat().st_size != size:
                sys.exit(f"Missing or wrong-sized Mega artifact: {path}")
            (compiled / path).parent.mkdir(parents=True, exist_ok=True)
            (compiled / path).write_bytes(item.read_bytes())
            verify(compiled / path, size, digest)
        compiled.rename(stage / compiled.name)


if __name__ == "__main__":
    source, stage = Path(sys.argv[1]), Path(sys.argv[2])
    (copy_compiled if source.suffix == ".mlmodelc" else compile_mega)(source, stage)
