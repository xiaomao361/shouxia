"""Export the selected round-six FP32 checkpoint. No training data or optimizer state is bundled."""
import hashlib
import json
import struct
import sys
from pathlib import Path

import torch
from pickup_model import LayoutRecurrent, TAGS

VERSION = "0.1.0"
CHECKPOINT = "35be7855ff00f95bb47bb95ed260e05434ac175c49a3e55105134f578bcfe61d"
TRAIN = "f0cfe0d0294376f4f7847d933e86047e4c0cbb79493b4b0cf51278823c8e53c7"


def export(path, output):
    if hashlib.sha256(path.read_bytes()).hexdigest() != CHECKPOINT:
        raise ValueError("0.1.0 is pinned to round 6, seed 43")
    state = torch.load(path, map_location="cpu", weights_only=True)
    if state["format"] != LayoutRecurrent.architecture or state["train_sha256"] != TRAIN or state["tags"] != TAGS:
        raise ValueError("incompatible training artifact")
    model = LayoutRecurrent(state["vocab"])
    model.load_state_dict(state["weights"])
    metadata = dict(version=VERSION, architecture=model.architecture, checkpoint=CHECKPOINT,
                    train=TRAIN, seed=43, vocab=model.vocab, tags=TAGS)
    header = json.dumps(metadata, ensure_ascii=False, sort_keys=True, separators=(',', ':')).encode()
    blob = bytearray(struct.pack('<4sI', b'SX01', len(header)) + header)
    names = ["embedding.weight", "shape.weight", "position.weight", "length.weight"]
    for suffix in ("", "_reverse"):
        names.extend("layer." + op + "_l0" + suffix for op in ("weight_ih", "weight_hh", "bias_ih", "bias_hh"))
    names.extend(["head.weight", "head.bias", "link.weight", "link.bias"])
    if set(names) != set(state["weights"]):
        raise ValueError("unexpected weights")
    for name in names:
        weight = state["weights"][name]
        if weight.dtype != torch.float32 or not torch.isfinite(weight).all():
            raise ValueError(name)
        blob.extend(weight.numpy().astype("<f4").tobytes())
    with output.open("xb") as f:
        f.write(blob)
    print(len(blob), hashlib.sha256(blob).hexdigest(), output)


if __name__ == '__main__':
    export(Path(sys.argv[1]), Path(sys.argv[2]))
