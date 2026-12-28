"""Local checks for the optional PyTorch experiment. Does not require Xcode."""
import tempfile
import unittest
from pathlib import Path

import torch

from pickup_entities import load_samples
from pickup_model import MODELS, TAGS, LayoutRecurrent, Recurrent, decode, fit, load, save
from train_pickup import gold, score


class ModelChecks(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        torch.set_num_threads(1)
        cls.rows = load_samples()
        cls.training = [r for r in cls.rows if r['split']=='train']
        cls.by_id = {r['id']: r for r in cls.rows}

    def test_split(self):
        for r in load_samples(round6=True):
            if r['split'] != 'train':
                with self.assertRaises(ValueError):
                    fit(self.training + [r], epochs=1)
        for bad in [self.rows, [dict(self.training[0], representation='unknown')], []]:
            with self.assertRaises(ValueError):
                fit(bad, epochs=1)

    def test_round_trip(self):
        for architecture in MODELS:
            with self.subTest(architecture=architecture), tempfile.TemporaryDirectory() as folder:
                model, trace = fit(self.training, architecture=architecture, epochs=1)
                self.assertEqual((trace['positives'], trace['negatives']), (91, 19))
                self.assertNotIn('麓', model.vocab)
                path = Path(folder)/'copy.pt'
                save(model, path, 'test')
                recovered = load(path)
                text = '📦 取件码００１２\n西门'
                self.assertEqual(model.predict(text), recovered.predict(text))
                with self.assertRaises(ValueError):
                    recovered.predict('  ')
                with self.assertRaises(FileExistsError):
                    save(model, path, 'test')

    def test_ranker_preserves_tagger(self):
        before, after = [fit(self.training, architecture=cls.architecture, epochs=1)[0]
                         for cls in (Recurrent, LayoutRecurrent)]
        for name, weight in before.state_dict().items():
            if not name.startswith('link.'):
                self.assertTrue(torch.equal(weight, after.state_dict()[name]), name)

    def test_layout_pairs_without_group_labels(self):
        model, trace = fit(self.training, architecture=LayoutRecurrent.architecture, epochs=1)
        self.assertEqual(trace['choices'], trace['positives'] + trace['blanks'])
        for key in ('cards.01', 'list.01', 'joined.02'):
            r = self.by_id[key]
            raw = [{k: e[k] for k in ('start','end','label','value')} for e in r['entities']]
            def positions(parcels):
                return [p.get('PLACE', {}).get('start') for p in parcels]
            self.assertEqual(positions(model.pair(r['text'], raw)), positions(gold(r['entities'])), key)

    def test_invalid_score_and_null_option(self):
        model = LayoutRecurrent({}).eval()
        r = self.by_id['cards.01']
        with torch.no_grad():
            model.link.weight.zero_()
            model.link.bias.zero_()
            self.assertTrue(all(set(p) == {'CODE'} for p in model.pair(r['text'], r['entities'])))
            model.link.bias.fill_(float('nan'))
            with self.assertRaisesRegex(ValueError, 'invalid link scores'):
                model.pair(r['text'], r['entities'])

    def test_bio(self):
        scores = torch.zeros((4, len(TAGS)))
        scores[0, TAGS.index('I-CODE')] = 100
        scores[0, 0] = 8
        scores[1, TAGS.index('B-CODE')] = 9
        scores[2:, TAGS.index('I-CODE')] = 10
        self.assertEqual(decode('📦００1',scores),
                         [dict(label='CODE',start=1,end=4,value='００1')])
        with self.assertRaises(ValueError):
            decode('bad',scores)

    def test_same_code_two_places(self):
        r = self.by_id['cards.01']
        both = gold(r['entities'])
        self.assertEqual(len(both),2)
        self.assertNotEqual(both[0]['PLACE'],both[1]['PLACE'])
        metrics, _ = score([r],[dict(id=r['id'],entities=[],parcels=[both[0], both[0]])])
        self.assertEqual(metrics['codes']['matched'],2)
        self.assertEqual(metrics['pairs']['PLACE']['matched'],1)
        self.assertEqual(metrics['exact_rows']['all_four'],0)

    def test_missing_location(self):
        r = self.by_id['joined.02']
        pairs = gold(r['entities'])
        self.assertNotIn('PLACE', pairs[1])
        pairs[1]['PLACE'] = pairs[0]['PLACE']
        metrics, _ = score([r],[dict(id=r['id'],entities=r['entities'],parcels=pairs)])
        self.assertEqual(metrics['pairs']['PLACE']['extra'],1)
        self.assertEqual(metrics['exact_rows']['code_place_lists'],0)

    def test_empty_and_misaligned(self):
        r = self.by_id['auth.01']
        with self.assertRaises(ValueError):
            score([r],[])
        with self.assertRaises(ValueError):
            score([r],[dict(id='wrong')])
        result, _ = score([r],[dict(id=r['id'],entities=[],parcels=[])])
        self.assertIsNone(result['codes']['precision'])
        self.assertIsNone(result['codes']['recall'])


if __name__ == '__main__':
    unittest.main()
