"""Offline experiment. Character tagger and a learned link from each code to each field."""
import math
import re
import unicodedata
from pathlib import Path

import torch
from torch import nn
from torch.nn import functional as F

from pickup_entities import LABELS

FORMAT = 'pickup-cnn-v1'
TAGS = ['O'] + [prefix + kind for kind in sorted(LABELS) for prefix in ('B-', 'I-')]
FIELDS = ('PLACE', 'CARRIER', 'SERVICE')


def symbol(c):
    # One input per original code point. Do not collapse a whole notification with NFKC.
    c = unicodedata.normalize('NFKC', c)
    if c.isdecimal():
        return '<digit>'
    if c.isascii() and c.isalpha():
        return '<latin>'
    return c


def inputs(texts, vocab):
    if not texts or any(not text.strip() for text in texts):
        raise ValueError('empty notification')
    return nn.utils.rnn.pad_sequence(
        [torch.tensor([vocab.get(symbol(c), 1) for c in text]) for text in texts],
        batch_first=True)


def features(text, code, field, entities):
    left, right = sorted((code, field), key=lambda e: e['start'])
    gap = text[left['end']:right['start']]
    middle = [e['label'] for e in entities if left['end'] <= e['start'] < right['start']]
    return [float(code is left), math.log1p(len(gap)), gap.count('\n'),
            float(bool(re.search(r'[。！？；!?;]', gap))), float('【' in gap or '】' in gap),
            float('另' in gap), float('CODE' in middle), float(field['label'] in middle),
            float('CARRIER' in middle or 'SERVICE' in middle), float('PARTIAL' in middle)]


class PickupModel(nn.Module):
    architecture = FORMAT
    link_features = staticmethod(features)

    def __init__(self, vocab):
        super().__init__()
        self.vocab = vocab
        self.embedding = nn.Embedding(len(vocab) + 2, 48, padding_idx=0)
        self.layers = nn.ModuleList(nn.Sequential(
            nn.Conv1d(48, 48, 5, padding=d*2, dilation=d), nn.GELU(), nn.Dropout(0.15))
            for d in (1, 2, 4, 1))
        self.head = nn.Linear(48, len(TAGS))
        self.link = nn.Linear(10, 1)

    def encode(self, texts):
        return inputs(texts, self.vocab)

    def forward(self, ids):
        mask = (ids != 0).unsqueeze(1)
        if self.training:
            # Expose the unknown embedding even though all training characters are in vocab.
            ids = ids.masked_fill((torch.rand(ids.shape) < 0.12) & (ids != 0), 1)
        x = self.embedding(ids).transpose(1, 2)
        for layer in self.layers:
            x = (x + layer(x)) * mask
        return self.head(x.transpose(1, 2))

    @torch.inference_mode()
    def predict(self, text):
        if self.training:
            raise ValueError('call eval before prediction')
        logits = self(self.encode([text]))[0]
        entities = decode(text, logits)
        return {'entities': entities, 'parcels': self.pair(text, entities)}

    def pair(self, text, entities):
        parcels = []
        for c in entities:
            if c['label'] != 'CODE':
                continue
            parcel = {'CODE': c}
            for kind in FIELDS:
                candidates = [e for e in entities if e['label'] == kind]
                if not candidates:
                    continue
                scores = self.link(torch.tensor([self.link_features(text, c, f, entities)
                                                 for f in candidates])).flatten()
                if not torch.isfinite(scores).all():
                    raise ValueError('invalid link scores')
                # Zero is the null candidate. Ties with it leave the field blank.
                best = int(scores.argmax())
                if scores[best] > 0:
                    parcel[kind] = candidates[best]
            parcels.append(parcel)
        return parcels


RUN = re.compile(r'[a-zA-Z0-9*×]+(?:-[a-zA-Z0-9*×]+)*')


def shapes(text):
    # Original offsets must survive width folding, including mixed full-width codes.
    normalized = ''.join(chr(ord(c)-65248) if '！' <= c <= '～' else c for c in text)
    out = [[1 if c.isalpha() else 2 if c.isspace() else 3, 0, 0] for c in normalized]
    for m in RUN.finditer(normalized):
        run = m.group()
        kind = 4 if run.isdigit() else 5 if run.isalpha() else 6 if '*' in run or '×' in run else 7
        for i in range(m.start(), m.end()):
            pos = 1 + int(i == m.start()) + 2 * int(i == m.end()-1)
            out[i] = [kind, pos, min(len(run), 10)]
    return torch.tensor(out)


class Recurrent(PickupModel):
    """A second encoder using character shapes and left/right context."""
    architecture = 'pickup-gru-v1'

    def __init__(self, vocab):
        nn.Module.__init__(self)
        self.vocab = vocab
        self.embedding = nn.Embedding(len(vocab)+2, 32, padding_idx=0)
        self.shape = nn.Embedding(8, 8, padding_idx=0)
        self.position = nn.Embedding(5, 8, padding_idx=0)
        self.length = nn.Embedding(11, 8, padding_idx=0)
        self.layer = nn.GRU(56, 48, bidirectional=True, batch_first=True)
        self.head = nn.Linear(96, len(TAGS))
        self.link = nn.Linear(10, 1)

    def encode(self, texts):
        ids = inputs(texts, self.vocab)
        shape = nn.utils.rnn.pad_sequence([shapes(t) for t in texts], batch_first=True)
        return torch.cat([ids.unsqueeze(-1), shape], dim=-1)

    def forward(self, batch):
        ids, kind, pos, length = batch.unbind(-1)
        sizes = (ids != 0).sum(1)
        if self.training:
            ids = ids.masked_fill((torch.rand(ids.shape) < 0.18) & (ids != 0), 1)
        x = torch.cat([self.embedding(ids), self.shape(kind), self.position(pos), self.length(length)], -1)
        x = F.dropout(x, 0.22, self.training)
        packed = nn.utils.rnn.pack_padded_sequence(x, sizes, batch_first=True, enforce_sorted=False)
        hidden, _ = self.layer(packed)
        y, _ = nn.utils.rnn.pad_packed_sequence(hidden, batch_first=True, total_length=ids.size(1))
        return self.head(F.dropout(y, 0.2, self.training))


class LayoutRecurrent(Recurrent):
    """Rank each field's mentions and a blank jointly, once per code occurrence."""
    architecture = 'pickup-gru-v2'

    def __init__(self, vocab):
        super().__init__(vocab)
        # Keep tagger initialization, shuffled batches and dropout identical to v1.
        with torch.random.fork_rng(devices=[]):
            self.link = nn.Linear(20, 1)

    @staticmethod
    def link_features(text, code, field, entities):
        codes = [e for e in entities if e['label'] == 'CODE']
        fields = [e for e in entities if e['label'] == field['label']]
        def line(e):
            return text.count('\n', 0, e['start'])
        def rank(e, mentions):
            return sum(m['start'] < e['start'] for m in mentions)
        # Ordinal alignment is evidence only when the counts agree. Lists of
        # several codes can share a single field, including across line breaks.
        aligned = len(codes) == len(fields) > 1
        same_index = rank(code, codes) == rank(field, fields)
        left, right = sorted((code, field), key=lambda e: e['start'])
        gap = text[left['end']:right['start']]
        different_line = line(code) != line(field)
        return features(text, code, field, entities) + [
            float(aligned and same_index), float(aligned and not same_index),
            float(len(fields) == 1), float(len(codes) > 1),
            float(not different_line),
            float(different_line and any(line(c) == line(field) for c in codes)),
            float(different_line and any(line(f) == line(code) for f in fields)),
            float('【' in gap), float(len(fields) > 1 and '\n' in gap),
            float(len(codes) > 1 and bool(re.search(r'[。！？；!?;]', gap))),
        ]


MODELS = {c.architecture: c for c in (PickupModel, Recurrent, LayoutRecurrent)}


def decode(text, logits):
    """Best legal BIO path. I-X may follow B-X or I-X only."""
    if len(text) != len(logits) or not torch.isfinite(logits).all():
        raise ValueError('invalid emissions')
    scores = logits[0].clone()
    scores[2::2] = -torch.inf
    history = []
    for emission in logits[1:]:
        parents = scores.argmax().repeat(len(TAGS))
        parents[2::2] = torch.arange(1, len(TAGS), 2) + (scores[2::2] > scores[1::2]).long()
        scores = scores[parents] + emission
        history.append(parents)
    path = [int(scores.argmax())]
    for parents in reversed(history):
        path.append(int(parents[path[-1]]))
    spans = []
    for i, tag in enumerate(reversed(path)):
        if tag and tag % 2:
            spans.append(dict(label=TAGS[tag][2:], start=i, end=i+1))
        elif tag:
            spans[-1]['end'] = i+1
    for e in spans:
        e['value'] = text[e['start']:e['end']]
    return spans


def link_objective(model, rows):
    """Groups supervise choices, never enter the feature vectors."""
    ranked = isinstance(model, LayoutRecurrent)
    pairs, truth, sizes, targets, weights = [], [], [], [], []
    for r in rows:
        entities = r['entities']
        for code in (e for e in entities if e['label'] == 'CODE'):
            for labels in ([(k,) for k in FIELDS] if ranked else [FIELDS]):
                options = [e for e in entities if e['label'] in labels]
                if not options:
                    continue
                matches = [code['group'] == e['group'] for e in options]
                pairs.extend(model.link_features(r['text'], code, f, entities) for f in options)
                truth.extend(matches)
                if ranked:
                    if sum(matches) > 1:
                        raise ValueError('ambiguous field within a group')
                    sizes.append(len(options))
                    targets.append(1 + matches.index(True) if any(matches) else 0)
                    weights.append(0.25 if r['channel'] == 'paste' else 1.)
    if len(set(truth)) < 2:
        raise ValueError('link training needs positive and negative pairs')
    x = torch.tensor(pairs)
    stats = dict(positives=sum(truth), negatives=len(truth)-sum(truth))
    if not ranked:
        y = torch.tensor(truth, dtype=torch.float32)
        return lambda: F.binary_cross_entropy_with_logits(model.link(x).flatten(), y), stats

    # A valid blank (index 0) always has logit zero. Padding cannot win.
    mask = torch.arange(max(sizes))[None, :] < torch.tensor(sizes)[:, None]
    y, w = torch.tensor(targets), torch.tensor(weights)
    def loss():
        logits = x.new_full(mask.shape, -torch.inf).masked_scatter(mask, model.link(x).flatten())
        per_choice = F.cross_entropy(F.pad(logits, (1, 0)), y, reduction='none')
        return (w * per_choice).sum() / w.sum()
    stats.update(choices=len(sizes), blanks=targets.count(0), paste_weight=0.25)
    return loss, stats


def fit(rows, seed=42, epochs=60, architecture=FORMAT):
    if not rows or any(r['split'] != 'train' or r['representation'] != 'synthetic' for r in rows):
        raise ValueError('only synthetic training rows allowed')
    if epochs < 1:
        raise ValueError('invalid epoch count')
    torch.manual_seed(seed)
    texts = [r['text'] for r in rows]
    vocab = {s: i+2 for i, s in enumerate(sorted({symbol(c) for t in texts for c in t}))}
    model = MODELS[architecture](vocab)
    ids = model.encode(texts)
    targets = nn.utils.rnn.pad_sequence(
        [torch.tensor([TAGS.index(v) for v in r['labels']]) for r in rows],
        batch_first=True, padding_value=-100)
    weights = torch.bincount(targets[targets >= 0], minlength=len(TAGS)).float().clamp(min=1).pow(-0.35)
    relation_loss, link_stats = link_objective(model, rows)
    opt = torch.optim.AdamW(model.parameters(), lr=0.003)
    trace = []
    for epoch in range(epochs):
        total = 0.
        for idx in torch.randperm(len(rows)).split(16):
            scores = model(ids[idx])
            loss = F.cross_entropy(scores.transpose(1, 2), targets[idx], weight=weights)
            if not torch.isfinite(loss):
                raise ValueError('nonfinite loss')
            opt.zero_grad()
            loss.backward()
            torch.nn.utils.clip_grad_norm_(model.parameters(), 2., error_if_nonfinite=True)
            opt.step()
            total += float(loss.detach()) * len(idx)
        trace.append(total / len(rows))
    opt = torch.optim.AdamW(model.link.parameters(), lr=0.05)
    for _ in range(300):
        loss = relation_loss()
        if not torch.isfinite(loss):
            raise ValueError('nonfinite link loss')
        opt.zero_grad()
        loss.backward()
        opt.step()
    if not all(torch.isfinite(p).all() for p in model.parameters()):
        raise ValueError('nonfinite weights')
    return model.eval(), dict(seed=seed, epochs=epochs, tag_loss=trace, link_loss=loss.item(),
                              **link_stats)


def save(model, path, train_sha256):
    with Path(path).open('xb') as f:
        torch.save(dict(format=model.architecture, vocab=model.vocab, tags=TAGS, weights=model.state_dict(),
                        train_sha256=train_sha256), f)


def load(path):
    data = torch.load(path, map_location='cpu', weights_only=True)
    if data['format'] not in MODELS or data['tags'] != TAGS:
        raise ValueError('incompatible checkpoint')
    model = MODELS[data['format']](data['vocab'])
    model.load_state_dict(data['weights'])
    return model.eval()
