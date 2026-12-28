"""Compare the app's on-demand Swift inference and the existing rule entry for the same text."""
import json
import math
import statistics
import subprocess
import sys
from collections import Counter
from pathlib import Path

from check_pickup_recognition import contracts
from pickup_entities import DATA, canonical, check_partition, load_samples, parse


def samples():
    rows = load_samples(round6=True)
    preview = [parse(line.split('\t'), 'preview') for line in
               (DATA/'embedded/preview.tsv').read_text().splitlines()[1:]]
    legacy = contracts()
    check_partition(rows+preview, {canonical(r['text']) for r in legacy if r.get('text')})
    tests = []
    for row in preview + rows:
        if row['split'] == 'train':
            continue
        places = {e['group']: e['value'] for e in row['entities'] if e['label']=='PLACE'}
        expected = [dict(code=e['value'], location=places.get(e['group']))
                    for e in row['entities'] if e['label']=='CODE']
        tests.append(dict(id=row['id'], text=row['text'], channel={'sms':'sms','ocr':'list','paste':'manual'}[row['channel']],
                          split=row['split'], expected=expected))
    # Separately test the existing explicit automatic code contracts. No private
    # cases, missing oracles, review-only answers or training data as ground truth.
    for row in legacy:
        expect = row['expect'].get('automatic', {})
        if not row['representation'].startswith('synthetic') or 'codes' not in expect or 'error' in expect:
            continue
        tests.append(dict(id=row['id'], text=row['text'], channel='sms', split='contract',
                          expected=[dict(code=c) for c in expect['codes']]))
    if len({r['id'] for r in tests}) != len(tests):
        raise ValueError('duplicate id')
    return tests


def metrics(rows, engine):
    counts = Counter(rows=0, code_exact=0, pair_exact=0, missed=0, extra=0, negative=0, false_rows=0, review=0)
    for r in rows:
        result = r[{'all':'rules', 'hybrid_all':'hybrid'}.get(engine,engine)]
        got = [x for x in result['items'] if engine not in ('rules','hybrid') or not x['review']]
        expected = r['expected']
        def tally(items, fields):
            return Counter(tuple(canonical(x.get(k) or '') for k in fields) for x in items)
        a,b = [tally(x, ['code']) for x in (expected, got)]
        counts.update(rows=1, code_exact=int(a==b), missed=sum((a-b).values()), extra=sum((b-a).values()),
                      negative=int(not a), false_rows=int(not a and bool(b)),
                      review=sum(x['review'] for x in result['items']),
                      review_rows=int(result.get('needsReview',False) or any(x['review'] for x in result['items'])
                                      or '核对' in (result.get('status') or '')),
                      fallbacks=int(result.get('fallback',False)))
        if r['split']!='contract' and 'pair_exact' in counts:
            counts['pair_exact'] += tally(expected,['code','location'])==tally(got,['code','location'])
        else:
            counts.pop('pair_exact',None)
    return dict(counts)


def latency(values):
    values = sorted(values)
    if not values or not all(math.isfinite(t) and t>0 for t in values):
        raise ValueError('invalid timing')
    return dict(n=len(values),p50=statistics.median(values), p95=values[math.ceil(.95*len(values))-1])


def bench(folder, asset):
    tests = samples()
    source = folder/'inputs.jsonl'
    source.write_text(''.join(json.dumps({k:r[k] for k in ['id','text','channel']}, ensure_ascii=False)+'\n'
                              for r in tests))
    def execute(repeats):
        output = subprocess.check_output([folder/'bench',asset,str(repeats),source], text=True)
        return [json.loads(line) for line in output.splitlines()]
    cold = [execute(0)[0] for _ in range(9)]
    for x in cold:
        x['totalMS']=x['loadMS']+x['predictMS']
    report = dict(first={k:latency([x[k] for x in cold]) for k in cold[0]})
    runs = execute(9)[1:]
    if [r['id'] for r in runs] != [r['id'] for r in tests]:
        raise ValueError('missing or misaligned measurements')
    for r,result in zip(tests,runs):
        r.update(result)
        if any(len(r[k])!=9 for k in ['hybridMS','rulesMS','warmMS','loadMS','totalMS']):
            raise ValueError('incomplete run')
    groups = {k:[r for r in tests if r['split']==k] for k in ['preview','standard','routine','focus','contract']}
    groups['fixed'] = groups['standard'] + groups['routine']
    groups['hard'] = [r for r in tests if r['split'] in ['dev','probe','challenge']]
    groups['all_inputs'] = tests
    for k in ('preview','fixed'):
        for ch in ['list','sms']:
            groups[k+'-'+ch]=[r for r in groups[k] if r['channel']==ch]
    for name,rows in groups.items():
        results = {e:metrics(rows,e) for e in ['rules','all','model','hybrid','hybrid_all']}
        results['ms'] = {k:latency([v for r in rows for v in r[k]]) for k in ['hybridMS','rulesMS','loadMS','totalMS','warmMS']}
        report[name]=results
    (folder/'report.json').write_text(json.dumps(report,ensure_ascii=False,indent=2))
    (folder/'results.json').write_text(json.dumps(tests,ensure_ascii=False,indent=2))
    print('First call',report['first'])
    for name in groups:
        print(name, [(k,v['rows'],v['code_exact'],v.get('pair_exact'),v['missed'],v['extra'])
                     for k,v in report[name].items() if k!='ms'],
              {k:round(t['p50'],4) for k,t in report[name]['ms'].items()})


if __name__ == '__main__':
    bench(Path(sys.argv[1]), Path(sys.argv[2]))
