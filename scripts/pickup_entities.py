#!/usr/bin/env python3
"""Build the offline entity corpus from annotated fixtures, without calling the parser."""
import argparse
import csv
import hashlib
import json
import re
import unicodedata
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DATA = ROOT / "docs/recognition/1.4.0"
SPLITS = ("train", "dev")
LABELS = set("""
CODE PLACE CARRIER SERVICE OLD OLD_PLACE PARTIAL TAIL PHONE WAYBILL
COMPARTMENT DATE TIME ADDRESS OTP OTHER_CODE COUNT
""".split())
HEADER = ["id", "channel", "state", "annotation"]
TAG = re.compile(r"\[([A-Z_]+)(?:@([1-9][0-9]*))?:([^\[\]]+)\]")
LEGACY = [
    "research/2026-10-15-pickup-parsing/samples.jsonl",
    "recognition/1.2.7/review-fixes/review-cases.jsonl",
    "recognition/1.2.8/cases.jsonl",
    "recognition/1.2.9/contracts.jsonl",
    "recognition/1.3.1/contracts.jsonl",
    "recognition/1.3.1/weekend-contracts.jsonl",
]


def canonical(text):
    return "".join(unicodedata.normalize("NFKC", text).casefold().split())


def parse(row, split):
    """Keep original scalar offsets and explicit group IDs, even for repeated values."""
    key, channel, state, annotation = row
    if not re.fullmatch(r"[a-z][a-z0-9-]*\.[0-9]+", key):
        raise ValueError("invalid ID")
    if channel not in {"sms", "paste", "ocr"} or state not in {"valid", "partial", "missing", "negative"}:
        raise ValueError("unknown channel or unresolved annotation")
    annotation = annotation.replace(r"\n", "\n")
    entities, labels = [], []
    text = ""
    cursor = 0
    for match in TAG.finditer(annotation):
        plain = annotation[cursor:match.start()]
        labels.extend(["O"] * len(plain))
        text += plain
        kind, group, value = match.groups()
        if kind not in LABELS or not value.strip() or value != value.strip():
            raise ValueError("unknown label or empty/space-padded entity")
        if kind in {"CODE", "OLD"} and not re.fullmatch(
                r"[A-Za-z0-9]+(?:-[A-Za-z0-9]+)*", unicodedata.normalize("NFKC", value)):
            raise ValueError("masked, split or invalid code")
        if kind == "PARTIAL" and not re.search(r"[*×…]", value):
            raise ValueError("partial code needs an explicit mask or truncation")
        if kind == "PHONE" and not re.fullmatch(r"(?:0+(?:-0+)*|1\*{8}[0-9]{2})", value):
            raise ValueError("use a dummy or masked phone number")
        start = len(text)
        text += value
        entities.append(dict(label=kind, group=int(group or 1), value=value, start=start, end=len(text),
                             utf16=[len(text[:start].encode("utf-16-le")) // 2,
                                    len(value.encode("utf-16-le")) // 2]))
        labels += [f"B-{kind}"] + [f"I-{kind}"] * (len(value) - 1)
        cursor = match.end()
    text += annotation[cursor:]
    labels.extend(["O"] * (len(text) - len(labels)))
    if not text.strip() or re.search(r"[\[\]\\]", text):
        raise ValueError("empty text, unparsed markup or invalid escape")
    if any(c.isdecimal() and y == "O" for c, y in zip(text, labels)):
        raise ValueError("unannotated digit")
    if re.search(r"1[3-9]\d{9}", canonical(text).replace("-", "")):
        raise ValueError("possible unmasked mobile number")
    kinds = {e["label"] for e in entities}
    if ("CODE" in kinds) != (state in {"valid", "partial"}):
        raise ValueError("state disagrees with valid code count")
    if "PARTIAL" in kinds and state not in {"partial", "missing"}:
        raise ValueError("masked code must preserve missing/partial state")
    groups = sorted({e["group"] for e in entities})
    if groups != list(range(1, len(groups) + 1)):
        raise ValueError("nonconsecutive groups")
    for group in groups:
        members = [e for e in entities if e["group"] == group]
        for single in ("PLACE", "CARRIER", "SERVICE"):
            if sum(e["label"] == single for e in members) > 1:
                raise ValueError("conflicting fields in one group")
        active = {canonical(e["value"]) for e in members if e["label"] == "CODE"}
        if any(e["label"] == "OLD" and canonical(e["value"]) in active for e in members):
            raise ValueError("superseded code marked active in same group")
    return dict(id=key, family=key.split(".")[0], split=split, channel=channel, state=state,
                representation="synthetic", text=text, entities=entities, tokens=list(text), labels=labels)


def check_partition(rows, legacy):
    seen, owners = {}, {}
    for r in rows:
        key = r["id"]
        text = canonical(r["text"])
        if text in legacy:
            raise ValueError(f"{key}: duplicates an existing regression input")
        for field, value in (("ID", key), ("text", text)):
            if (field, value) in seen:
                raise ValueError(f"{key}: duplicate {field} of {seen[field, value]}")
            seen[field, value] = key
        # Ignore the label itself: changing a tag cannot turn a template into new evidence.
        skeleton = "".join("#" if y.startswith("B-") else c if y == "O" else ""
                           for c, y in zip(r["tokens"], r["labels"]))
        shape = re.sub(r"[^\w#]", "", canonical(skeleton))
        for field, value in (("family", r["family"]), ("template", shape)):
            if owners.setdefault((field, value), r["split"]) != r["split"]:
                raise ValueError(f"{key}: {field} shared across partitions")


def add_round_flags(cli):
    choices = cli.add_mutually_exclusive_group()
    choices.add_argument("--round2", action="store_true", help="Include the second training batch and probe")
    choices.add_argument("--round3", action="store_true", help="Include both expansions, probe and challenge")
    choices.add_argument("--round4", action="store_true", help="Round 3 plus fixed-format evaluation only")
    choices.add_argument("--round5", action="store_true", help="Expand place and code status examples, add focus evaluation")
    choices.add_argument("--round6", action="store_true", help="Expand lists and valid reminders, add routine evaluation")


def load_samples(folder=DATA, *, round2=False, round3=False, round4=False, round5=False, round6=False):
    versions = [n for n, selected in enumerate((round2, round3, round4, round5, round6), 2) if selected]
    if len(versions) > 1:
        raise ValueError("choose one corpus version")
    version = versions[0] if versions else 1
    rows = []
    sources = [(split, folder / (split + ".tsv")) for split in SPLITS]
    if version >= 2:
        sources += [("train", folder / "round2/extra.tsv"), ("probe", folder / "round2/probe.tsv")]
    if version >= 3:
        sources += [("train", folder / "round3/extra.tsv"), ("challenge", folder / "round3/challenge.tsv")]
    if version >= 4:
        sources.append(("standard", folder / "round4/standard.tsv"))
    if version >= 5:
        sources += [("train", folder / "round5/extra.tsv"), ("focus", folder / "round5/focus.tsv")]
    if version >= 6:
        sources += [("train", folder / "round6/extra.tsv"), ("routine", folder / "round6/routine.tsv")]
    for split, path in sources:
        before = len(rows)
        with path.open(encoding="utf-8", newline="") as f:
            reader = csv.reader(f, delimiter="\t", quoting=csv.QUOTE_NONE)
            if next(reader, None) != HEADER:
                raise ValueError(f"{path.name}: invalid header")
            for row in reader:
                try:
                    rows.append(parse(row, split))
                except ValueError as exc:
                    raise ValueError(f"{path.name}:{reader.line_num}: {exc}") from exc
        if len(rows) == before:
            raise ValueError(f"empty source: {path.name}")
    legacy = set()
    for path in LEGACY:
        for line in (ROOT / "docs" / path).read_text(encoding="utf-8").splitlines():
            text = json.loads(line).get("text")
            if text:
                legacy.add(canonical(text))
    check_partition(rows, legacy)
    return rows


def build(rows):
    files, stats = {}, {}
    for split in dict.fromkeys(r["split"] for r in rows):
        records = [r for r in rows if r["split"] == split]
        payload = "".join(json.dumps(r, ensure_ascii=False, sort_keys=True) + "\n" for r in records)
        files[split + ".jsonl"] = payload.encode("utf-8")
        stats[split] = dict(samples=len(records), families=len({r["family"] for r in records}),
                            channels=Counter(r["channel"] for r in records),
                            states=Counter(r["state"] for r in records),
                            entities=Counter(e["label"] for r in records for e in r["entities"]),
                            sha256=hashlib.sha256(files[split + ".jsonl"]).hexdigest())
    files["manifest.json"] = (json.dumps(stats, sort_keys=True, indent=2) + "\n").encode()
    return files


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--output", type=Path, help="New directory for train/dev JSONL and manifest")
    add_round_flags(cli)
    args = cli.parse_args()
    files = build(load_samples(round2=args.round2, round3=args.round3, round4=args.round4,
                               round5=args.round5, round6=args.round6))
    if args.output:
        args.output.mkdir(exist_ok=False, parents=True)
        for name, payload in files.items():
            (args.output / name).write_bytes(payload)
    print(files["manifest.json"].decode(), end="")


if __name__ == "__main__":
    main()
