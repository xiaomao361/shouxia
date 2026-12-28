#!/usr/bin/env python3
"""Fit an offline pickup tagger on the fixed synthetic train split, then score a reloaded model."""
import argparse
import hashlib
import json
import platform
import sys
from collections import Counter
from pathlib import Path

import torch

from pickup_entities import LABELS, add_round_flags, build, canonical, load_samples
from pickup_model import FIELDS, MODELS, Recurrent, fit, load, save


def gold(entities):
    result = []
    for c in entities:
        if c['label'] == 'CODE':
            result.append({'CODE': c, **{e['label']: e for e in entities
                                        if e['group'] == c['group'] and e['label'] in FIELDS}})
    return result


def values(parcels):
    return [{k: e['value'] for k, e in p.items()} for p in parcels]


def counts(expected, predicted):
    a, b = Counter(expected), Counter(predicted)
    return Counter(expected=sum(a.values()), predicted=sum(b.values()), matched=sum((a & b).values()))


def metrics(totals):
    expected, predicted, matched = (totals[k] for k in ('expected', 'predicted', 'matched'))
    return dict(totals, missed=expected-matched, extra=predicted-matched,
                precision=matched/predicted if predicted else None,
                recall=matched/expected if expected else None,
                f1=2*matched/(expected+predicted) if expected+predicted else None)


def score(rows, predictions):
    if not rows or len(rows) != len(predictions):
        raise ValueError('missing evaluation rows')
    spans = {label: Counter() for label in LABELS}
    links = {field: Counter() for field in FIELDS}
    code_values = Counter()
    correct = Counter(code_lists=0, code_place_lists=0, all_four=0, negative_rows=0, negative_false_positives=0)
    details = []
    for r, pred in zip(rows, predictions):
        if r['id'] != pred['id']:
            raise ValueError('prediction order mismatch')
        truth, actual = gold(r['entities']), pred['parcels']
        for label, total in spans.items():
            total.update(counts(*[[(e['start'], e['end']) for e in seq if e['label']==label]
                                  for seq in (r['entities'], pred['entities'])]))
        # Same normalized multisets as the Swift baseline. Never pool codes across messages.
        codes = [Counter(canonical(p['CODE']['value']) for p in seq) for seq in (truth, actual)]
        code_values.update(counts(*[c.elements() for c in codes]))
        correct['code_lists'] += codes[0] == codes[1]
        for field in FIELDS:
            links[field].update(counts(*[[(canonical(p['CODE']['value']), canonical(p[field]['value']))
                                          for p in seq if field in p] for seq in (truth, actual)]))
        for key, fields in [('code_place_lists', ('CODE', 'PLACE')), ('all_four', ('CODE', *FIELDS))]:
            left, right = [Counter(tuple(canonical(p[k]['value']) if k in p else None for k in fields)
                                   for p in seq) for seq in (truth, actual)]
            correct[key] += left == right
        if r['state'] == 'negative':
            correct['negative_rows'] += 1
            correct['negative_false_positives'] += bool(actual)
        details.append(dict(id=r['id'], text=r['text'], expected=values(truth), predicted=values(actual),
                            missed=list((codes[0]-codes[1]).elements()), extra=list((codes[1]-codes[0]).elements()),
                            entities=pred['entities']))
    return dict(rows=len(rows), exact_rows=dict(correct), codes=metrics(code_values),
                pairs={k: metrics(v) for k,v in links.items()},
                spans={k: metrics(v) for k,v in spans.items()}), details


def train(output, architecture, seed, epochs, *, round2=False, round3=False, round4=False, round5=False, round6=False):
    rows = load_samples(round2=round2, round3=round3, round4=round4, round5=round5, round6=round6)
    manifest = json.loads(build(rows)['manifest.json'])
    training = [r for r in rows if r['split']=='train']
    output.mkdir(parents=True, exist_ok=False)
    model, trace = fit(training, seed=seed, epochs=epochs, architecture=architecture)
    path = output/'model.pt'
    save(model, path, manifest['train']['sha256'])
    restored = load(path)
    if model.vocab != restored.vocab or any(not torch.equal(w, restored.state_dict()[k])
                                          for k, w in model.state_dict().items()):
        raise ValueError('checkpoint round trip failed')
    report = dict(manifest=manifest, architecture=architecture, trace=trace,
                  weights_sha256=hashlib.sha256(path.read_bytes()).hexdigest(), bytes=path.stat().st_size,
                  parameters=sum(p.numel() for p in model.parameters()), python=platform.python_version(),
                  torch=str(torch.__version__), device='cpu')
    for split in manifest:
        sample = [r for r in rows if r['split']==split]
        preds = [dict(id=r['id'], **restored.predict(r['text'])) for r in sample]
        report[split], cases = score(sample, preds)
        with (output/f'{split}.jsonl').open('x', encoding='utf-8') as f:
            for case in cases:
                f.write(json.dumps(case, ensure_ascii=False, sort_keys=True)+'\n')
    (output/'report.json').write_text(json.dumps(report, indent=2, sort_keys=True)+'\n', encoding='utf-8')
    print(architecture, seed, 'dev', report['dev']['codes'], 'PLACE', report['dev']['pairs']['PLACE'])


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    sub = cli.add_subparsers(dest='action', required=True)
    t = sub.add_parser('train')
    add_round_flags(t)
    t.add_argument('--output', type=Path, required=True)
    t.add_argument('--architecture', choices=sorted(MODELS), default=Recurrent.architecture)
    t.add_argument('--seed', type=int, default=42)
    t.add_argument('--epochs', type=int, default=60)
    sub.add_parser('predict', help='Read one multiline message on stdin').add_argument('model', type=Path)
    args = cli.parse_args()
    torch.set_num_threads(1)
    torch.use_deterministic_algorithms(True)
    if args.action == 'train':
        train(args.output, args.architecture, args.seed, args.epochs,
              round2=args.round2, round3=args.round3, round4=args.round4, round5=args.round5, round6=args.round6)
    else:
        result = load(args.model).predict(sys.stdin.read())
        print(json.dumps(dict(parcels=values(result['parcels']), entities=result['entities']), ensure_ascii=False))


if __name__ == '__main__':
    main()
