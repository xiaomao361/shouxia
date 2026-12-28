#!/usr/bin/env python3
"""Measure code coverage on annotated text. Never write rule output back as truth."""
import json
import subprocess
import tempfile
from collections import Counter
from pathlib import Path

from pickup_entities import ROOT, SPLITS, build, canonical, load_samples


def compare(records, results):
    if len(results) != len(records):
        raise ValueError("incomplete Swift replay")
    report = {}
    for split in SPLITS:
        totals = Counter()
        differences = {}
        for row, result in zip(records, results):
            if result["id"] != row["id"]:
                raise ValueError("misaligned Swift replay")
            if row["split"] != split:
                continue
            entry = {"sms": "automatic", "paste": "manual", "ocr": "image_lines"}[row["channel"]]
            response = result[entry]
            items = response["items"]
            totals["rows"] += 1
            if response["outcome"] == "error":
                if items or response["error"] not in {"missingCode", "noPickupCode", "ambiguousCode"}:
                    raise ValueError(f"{row['id']}: unexpected parser error")
                totals[response["error"]] += 1
            elif response["outcome"] != "returned" or not items:
                raise ValueError(f"{row['id']}: invalid parser response")
            places = {e["group"]: canonical(e["value"]) for e in row["entities"] if e["label"] == "PLACE"}
            pairs = [(canonical(e["value"]), places.get(e["group"])) for e in row["entities"]
                     if e["label"] == "CODE"]
            expected = Counter(code for code, _ in pairs)
            observed = Counter(canonical(o["code"]) for block in result["analysis_manual"]
                               for o in block["observations"])
            returned = Counter(canonical(x["code"]) for x in items)
            actual = Counter((canonical(x["code"]), canonical(x["location"]) if x["location"] else None)
                             for x in items)
            totals["expected_codes"] += len(pairs)
            totals["expected_with_place"] += sum(place is not None for _, place in pairs)
            totals["matching_pairs_with_place"] += sum(count for (_, place), count in
                                                     (Counter(pairs) & actual).items() if place is not None)
            totals["observed_codes"] += sum((expected & observed).values())
            totals["returned_matching_codes"] += sum((expected & returned).values())
            totals["extra_codes"] += sum((returned - expected).values())
            flags = {"not_observed": expected - observed, "not_returned": expected - returned,
                     "extra": returned - expected, "pair_mismatch": Counter(pairs) != actual}
            if any(flags.values()):
                differences[row["id"]] = [name for name, present in flags.items() if present]
        report[split] = {"counts": dict(totals), "differences": differences}
    return report


def main():
    rows = load_samples()
    # Only the synthetic, unlabelled input is passed to the existing Swift diagnostics.
    with tempfile.TemporaryDirectory() as tmp:
        source = Path(tmp) / "input.jsonl"
        source.write_text("".join(json.dumps({k: r[k] for k in ("id", "text", "representation")},
                                             ensure_ascii=False) + "\n" for r in rows), encoding="utf-8")
        output = subprocess.check_output(["bash", str(ROOT / "scripts/replay_pickup_samples.sh"), str(source)],
                                         encoding="utf-8")
    results = [json.loads(line) for line in output.splitlines()]
    print(json.dumps({"corpus": json.loads(build(rows)["manifest.json"]), "rules": compare(rows, results)},
                     ensure_ascii=False, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
