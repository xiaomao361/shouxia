import json
import unittest

from pickup_entities import LABELS, SPLITS, build, canonical, check_partition, load_samples, parse
from replay_pickup_entities import compare


def annotated(text, key="sample.01", split="train", state="valid"):
    return parse([key, "sms", state, text], split)


class EntityCorpusTests(unittest.TestCase):
    def test_all_records_round_trip(self):
        rows = load_samples()
        first = build(rows)
        self.assertEqual(first, build(load_samples()))
        for split in SPLITS:
            data = [json.loads(line) for line in first[split + ".jsonl"].splitlines()]
            self.assertEqual(data, [r for r in rows if r["split"] == split])
            self.assertEqual({e["label"] for r in data for e in r["entities"]}, LABELS)
            for r in data:
                self.assertEqual("".join(r["tokens"]), r["text"])
                expected = ["O"] * len(r["tokens"])
                for e in r["entities"]:
                    a, b = e["start"], e["end"]
                    self.assertEqual(r["text"][a:b], e["value"])
                    x, length = e["utf16"]
                    raw = r["text"].encode("utf-16-le")
                    self.assertEqual(raw[x*2:(x+length)*2].decode("utf-16-le"), e["value"])
                    self.assertEqual(expected[a:b], ["O"] * (b-a))
                    expected[a:b] = ["B-" + e["label"]] + ["I-" + e["label"]] * (b-a-1)
                self.assertEqual(expected, r["labels"])

    def test_round2_preserves_first_round_and_probe(self):
        original = build(load_samples())
        rows = load_samples(round2=True)
        expanded = build(rows)
        manifest = json.loads(expanded["manifest.json"])
        self.assertEqual(expanded["dev.jsonl"], original["dev.jsonl"])
        self.assertTrue(expanded["train.jsonl"].startswith(original["train.jsonl"]))
        self.assertEqual(manifest["dev"]["sha256"], "2cf8c79861e4ed72b4118206ee4addfe592cc619ad51b010d7725305a490c58d")
        self.assertEqual(manifest["probe"]["sha256"], "1ae0165f367b9042bd6bbcef77b0f57a598dacc1d0a2eb3ee7a77ba0a8dce628")
        self.assertEqual([(manifest[s]["samples"], manifest[s]["families"]) for s in ("train", "dev", "probe")],
                         [(384, 77), (24, 8), (20, 10)])
        for row in rows:
            for e in row["entities"]:
                start, length = e["utf16"]
                self.assertEqual(row["text"].encode("utf-16-le")[start*2:(start+length)*2].decode("utf-16-le"),
                                 e["value"])

    def test_round2_group_relationships(self):
        rows = {r["id"]: r for r in load_samples(round2=True)}
        for key, expected in [("same-digits.01", [1, 2]), ("stack.04", [1, 1]), ("part-delivery.01", [1]),
                              ("twins.01", [1, 2]), ("bundle.02", [1, 1, 1]), ("orphan.02", [1])]:
            codes = [e for e in rows[key]["entities"] if e["label"]=="CODE"]
            self.assertEqual([e["group"] for e in codes], expected)
            if key in ("same-digits.01", "twins.01"):
                self.assertEqual(codes[0]["value"], codes[1]["value"])
                self.assertNotEqual(codes[0]["start"], codes[1]["start"])

    def test_round3_is_append_only(self):
        previous = build(load_samples(round2=True))
        rows = load_samples(round3=True)
        expanded = build(rows)
        manifest = json.loads(expanded["manifest.json"])
        for name in ("dev.jsonl", "probe.jsonl"):
            self.assertEqual(previous[name], expanded[name])
        self.assertTrue(expanded["train.jsonl"].startswith(previous["train.jsonl"]))
        self.assertEqual(manifest["challenge"]["sha256"],
                         "5921701109f41c0b76e88133d4a028a20a540e854301e366bbb217067b5f15e3")
        for split, size, families, multi in [("train", 824, 129, 205), ("challenge", 32, 16, 16)]:
            subset = [r for r in rows if r["split"] == split]
            self.assertEqual((len(subset), manifest[split]["families"]), (size, families))
            self.assertEqual(sum(sum(e["label"] == "CODE" for e in r["entities"]) >= 2 for r in subset), multi)
            for row in subset:
                for e in row["entities"]:
                    start, length = e["utf16"]
                    self.assertEqual(row["text"].encode("utf-16-le")[start*2:(start+length)*2].decode("utf-16-le"),
                                     e["value"])
        with self.assertRaises(ValueError):
            load_samples(round2=True, round3=True)

    def test_round3_roles_and_groups(self):
        index = {r["id"]: r for r in load_samples(round3=True)}
        def groups(key, kind):
            return [e["group"] for e in index[key]["entities"] if e["label"] == kind]
        self.assertEqual(groups("order-empty.01", "CODE"), [])
        self.assertEqual(groups("order-empty.01", "OTHER_CODE"), [1])
        self.assertEqual(groups("revision.01", "OLD"), [1])
        self.assertEqual(groups("revision.01", "CODE"), [1])
        self.assertEqual(groups("three-items.01", "CODE"), [1, 1, 2])
        self.assertEqual(groups("one-masked.01", "CODE"), [2])
        self.assertEqual(groups("one-masked.01", "PARTIAL"), [1])
        self.assertEqual(groups("unknown-stop.01", "PLACE"), [2])
        self.assertEqual(groups("mirrored.01", "CODE"), [1, 2])

    def test_fixed_format_is_evaluation_only(self):
        old = build(load_samples(round3=True))
        rows = load_samples(round4=True)
        new = build(rows)
        for key in ("train", "dev", "probe", "challenge"):
            self.assertEqual(old[key + ".jsonl"], new[key + ".jsonl"])
        fixed = [r for r in rows if r["split"] == "standard"]
        stats = json.loads(new["manifest.json"])["standard"]
        self.assertEqual(stats["sha256"], "208188041409162a9091713a0bd4ea0b06d6dfb107dc0db428f7068578dff63c")
        self.assertEqual((stats["samples"], stats["families"]), (48, 24))
        self.assertEqual(stats["channels"], {"sms": 29, "ocr": 19})
        self.assertEqual(sum(sum(e["label"] == "CODE" for e in r["entities"]) > 1 for r in fixed), 28)
        with self.assertRaises(ValueError):
            load_samples(round3=True, round4=True)

    def test_round5_preserves_prior_evaluation(self):
        before = build(load_samples(round4=True))
        rows = load_samples(round5=True)
        after = build(rows)
        for split in ("dev", "probe", "challenge", "standard"):
            self.assertEqual(before[split + ".jsonl"], after[split + ".jsonl"])
        self.assertTrue(after["train.jsonl"].startswith(before["train.jsonl"]))
        manifest = json.loads(after["manifest.json"])
        self.assertEqual(manifest["focus"]["sha256"],
                         "28976606bf6c92f431e04271d42e7026ea682ce86e763a5df7b394b3448f5944")
        self.assertEqual((manifest["train"]["samples"], manifest["train"]["families"]), (1220, 160))
        self.assertEqual((manifest["focus"]["samples"], manifest["focus"]["families"]), (40, 20))
        self.assertEqual(manifest["focus"]["entities"]["OLD"], 16)
        for row in rows:
            for e in row["entities"]:
                start, length = e["utf16"]
                raw = row["text"].encode("utf-16-le")
                self.assertEqual(raw[start*2:(start+length)*2].decode("utf-16-le"), e["value"])
        with self.assertRaises(ValueError):
            load_samples(round4=True, round5=True)

    def test_code_status_in_standard_notices(self):
        by_id = {r["id"]: r for r in load_samples(round5=True)}
        for key, kinds in [("pending-recode.01", ["OLD"]), ("locker-repeat.01", ["OLD", "CODE"]),
                           ("replace-last.02", ["CODE", "OLD"]), ("pin-renewed.01", ["CODE"]),
                           ("hold-current.01", ["CODE"]), ("ignore-only.01", ["OLD"])]:
            self.assertEqual([e["label"] for e in by_id[key]["entities"] if e["label"] in {"CODE", "OLD"}],
                             kinds, key)
        self.assertIn("向荣小区南门保安室", [e["value"] for e in by_id["depot-direct.02"]["entities"]
                                               if e["label"] == "PLACE"])

    def test_round6_preserves_prior_evaluation(self):
        before = build(load_samples(round5=True))
        rows = load_samples(round6=True)
        after = build(rows)
        for split in ("dev", "probe", "challenge", "standard", "focus"):
            self.assertEqual(before[split + ".jsonl"], after[split + ".jsonl"])
        self.assertTrue(after["train.jsonl"].startswith(before["train.jsonl"]))
        manifest = json.loads(after["manifest.json"])
        self.assertEqual(manifest["routine"]["sha256"],
                         "bc134793ad389a80b3f7f983b7a3fc91e3bd245c4f5f670605154517a44b98e3")
        self.assertEqual((manifest["train"]["samples"], manifest["train"]["families"]), (1562, 181))
        self.assertEqual(manifest["routine"]["channels"], {"ocr": 24, "sms": 16})
        with self.assertRaises(ValueError):
            load_samples(round5=True, round6=True)

    def test_list_fields_and_correction_order(self):
        by_id = {r["id"]: r for r in load_samples(round6=True)}
        for key, locations in [("board-no-place.01", [2]), ("board-no-place.07", [1]),
                               ("table-blanks.01", [1]), ("table-blanks.02", [2])]:
            entities = by_id[key]["entities"]
            self.assertEqual([e["group"] for e in entities if e["label"] == "CODE"], [1, 2])
            self.assertEqual([e["group"] for e in entities if e["label"] == "PLACE"], locations)
        for key, roles in [("refresh-sms.01", ["OLD", "CODE"]), ("refresh-sms.07", ["CODE", "OLD"]),
                           ("inbound-table.01", ["WAYBILL", "WAYBILL"]),
                           ("locker-slot.01", ["COMPARTMENT", "CODE"]), ("valid-window.01", ["CODE"])]:
            self.assertEqual([e["label"] for e in by_id[key]["entities"]
                              if e["label"] in {"CODE", "OLD", "COMPARTMENT", "WAYBILL"}], roles, key)

    def test_repeated_values_and_wrapping(self):
        r = annotated(r"📦尾号[TAIL:0031]到[PLACE:松林\n前台]取[CODE:0031]，[PLACE@2:北门]取[CODE@2:0031]")
        self.assertEqual(r["entities"][0]["utf16"], [4, 4])
        self.assertEqual(r["entities"][1]["value"], "松林\n前台")
        self.assertEqual([e["group"] for e in r["entities"] if e["label"] == "CODE"], [1, 2])

    def test_refuse_unresolved_or_mislabelled(self):
        for text, state in [
            ("[UNSURE:5171]", "missing"), ("[CODE:32**]", "valid"),
            ("[CODE:0781", "valid"), ("[TAIL:3388]", "valid"),
            ("[CODE:0841]", "negative"), ("取件码0133", "missing"),
            ("[PARTIAL:****][CODE:0312]", "valid"), ("[CODE:0341]", "unknown"),
            ("[OLD:００８２][CODE:0082]", "valid"), ("[PLACE:北][PLACE:南][CODE:7384]", "valid"),
            ("[CODE@2:0467]", "valid"), ("[CODE:0173][PHONE:13900000000]", "valid")
        ]:
            with self.subTest(text=text), self.assertRaises(ValueError):
                annotated(text, state=state)

    def test_block_leakage(self):
        r = annotated("领件[CODE:0123]")
        with self.assertRaisesRegex(ValueError, "regression"):
            check_partition([r], {canonical("领件 ０１２３")})
        for peer in [
            annotated("领件[CODE:0123]", "other.01"),
            annotated("领件码[CODE:6041]", "sample.02", "dev"),
            annotated("领件：[CODE:9810]", "other.01", "dev"),
            annotated("提取[CODE:4221]"),
        ]:
            with self.assertRaises(ValueError):
                check_partition([r, peer], set())

    def test_replay_failure_is_not_a_negative(self):
        sample = annotated("请等通知", state="missing")
        result = dict(id=sample["id"], analysis_manual=[], automatic=dict(outcome="error", error="IO", items=[]))
        for results in [[], [result], [dict(result, id="other.01")]]:
            with self.assertRaises(ValueError):
                compare([sample], results)

    def test_same_code_two_locations(self):
        r = annotated("[PLACE:甲]取[CODE:0011]，另去[PLACE@2:乙]取[CODE@2:0011]")
        result = dict(id=r["id"], analysis_manual=[dict(observations=[dict(code="0011")])],
                      automatic=dict(outcome="returned", items=[dict(code="0011", location="乙")]))
        counts = compare([r], [result])["train"]["counts"]
        self.assertEqual(counts["expected_codes"], 2)
        self.assertEqual(counts["observed_codes"], 1)
        self.assertEqual(counts["matching_pairs_with_place"], 1)


if __name__ == "__main__":
    unittest.main()
