#!/bin/bash
# Check the actual arm64 Release bridge, including the Swift block thunk.
set -euo pipefail
cd "$(dirname "$0")/.."
build=${1:-.build/Xcode/Build/Intermediates.noindex/Shedcraft.build/Release}
player="$build/ShedAudio.build/Objects-normal/arm64/Player.o"
bridge="$build/ShedDSP.build/Objects-normal/arm64/Render.o"
python3 - "$player" "$bridge" <<'PY'
import re, subprocess, sys

def functions(path):
    code = subprocess.check_output(["xcrun", "llvm-objdump", "-dr", path], text=True)
    return re.findall(r"^\w+ <(.+?)>:\n(.*?)(?=^\w+ <|\Z)", code, re.M | re.S)

for name, body in functions(sys.argv[1]):
    if "AudioTimeStamp" in name and "BufferList" in name:
        raise SystemExit("Swift audio callback in Player.o: " + name + "\n" + body)
blocks = [body for name, body in functions(sys.argv[2]) if "block_invoke" in name]
if len(blocks) != 1:
    raise SystemExit("Expected exactly one source-node render block")
body = blocks[0]
print(body)
calls = re.findall(r"ARM64_RELOC_BRANCH26\s+(\S+)", body)
if calls != ["_shedRender"] or re.search(r"\b(?:blr|br|blraa|braa)\b", body):
    raise SystemExit("Unexpected render block calls")
PY
