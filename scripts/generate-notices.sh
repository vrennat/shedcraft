#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
cat scripts/notices-base.md
python3 - <<'PY'
import json
with open("Models/registry.json") as registry:
    for model in json.load(registry)["models"]:
        print(f'\n### [{model["displayName"]}]({model["upstreamURL"]})\n')
        print(f'Code license {model["codeLicense"]}. {model["weightsLicenseSummary"]}\n')
        print(f'[Archive]({model["url"]}) · SHA-256 `{model["sha256"]}`')
PY
