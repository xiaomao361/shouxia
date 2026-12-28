#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
out="$1"
mkdir "$out"
out="$(cd "$out" && pwd)"
python3 - "$out" <<'PY'
import sys
from pathlib import Path
src=Path('Shouxia/Services/ImagePickupRecognizer.swift').read_text()
(Path(sys.argv[1])/'ImagePure.swift').write_text('import Foundation\n'+src[src.index('struct RecognizedTextLine'):src.index('struct ImageTextRecognizer')]+src[src.index('struct ImagePickupExtractor'):src.index('private extension CGImagePropertyOrientation')])
PY
xcrun swiftc -swift-version 6 -O Shouxia/Services/{EmbeddedPickupModel,HybridPickupRecognizer,PickupParser}.swift \
  scripts/pickup_bench/PickupComparison.swift \
  Shouxia/Models/PickupRecord.swift Shared/{PickupRecognitionCore,PickupSharedTextParser,PickupImageShareQueue}.swift \
  "$out/ImagePure.swift" scripts/pickup_bench/main.swift -o "$out/bench"
python3 scripts/benchmark_pickup.py "$out" "${2:-Shouxia/Resources/Pickup-0.1.0.sxmodel}"
