"""Offline report tests. Set POSE_EVIDENCE for the reviewed local captures."""
import json
import os
from pathlib import Path
import unittest
from unittest.mock import patch

import challenge_gpu as ch


def render(row, root=None, replace=None):
    read = Path.read_bytes

    def substitute(path):
        if replace and path == replace[0]:
            if replace[1] is None:
                raise FileNotFoundError
            return replace[1]
        return read(path)

    with patch.object(Path, 'read_bytes', substitute), patch.object(Path, 'write_text') as write:
        ch.report([row], root)
        return write.call_args.args[0]


class ReportTest(unittest.TestCase):
    def test_summary_alone_cannot_authorize_claims(self):
        row = dict(slug=ch.CASES[-1][1], changed=0, title='Texture', failure='', details='',
                   timing={'2': [0.4, 0.2, 0.1]}, capture={'wins': 24})
        html = render(row, replace=(ch.OUT / 'texture-trace/series.json', None))
        self.assertIn('Timing conclusions withheld', html)
        self.assertNotIn('24 of 24', html)
        self.assertNotIn('At tick 1 the browser', html)


@unittest.skipUnless(os.getenv('POSE_EVIDENCE'), 'requires private offline traces')
class ReviewedCaptures(unittest.TestCase):
    def setUp(self):
        self.root = Path(os.environ['POSE_EVIDENCE'])
        rows = json.loads((ch.OUT / 'results.json').read_text())
        self.row = next(r for r in rows if r['slug'] == ch.CASES[-1][1])

    def test_observations(self):
        html = render(self.row, self.root)
        for text in ('24 of 24', '0.4126', '0.1483', '0.1032', '0.4197',
                     'Equal steps alone cannot establish a frame delay',
                     '<td>4</td><td>1</td><td>5</td>', '<td>1</td><td>4</td><td>5</td>',
                     '1,805 sampled pixels', '15,924', 'internal cause remains unknown'):
            self.assertIn(text, html)
        self.assertNotIn(str(self.root.resolve()), html)
        self.assertNotIn(str(ch.OUT), html)

    def test_missing_bundle(self):
        html = render(self.row)
        self.assertIn('24 of 24', html)
        self.assertIn('No pose inference', html)
        self.assertNotIn('Every observed pose', html)

    def test_missing_or_changed_private_data(self):
        for name in ('provenance/evidence.json', 'samples/jump/trace.json',
                     'samples/longfirst/output.png.json', 'samples/reset/output.png.json',
                     'samples/reset/tick-4.png'):
            path = self.root / name
            raw = path.read_bytes()
            if name.endswith('.json'):
                data = json.loads(raw)
                if name.startswith('provenance'):
                    data['jump'][2]['pose'] = 1
                elif name.endswith('/trace.json'):
                    data['clock'][2]['dt'] = 1/30
                else:
                    event = next(e for e in data if e['tick'] == 4 and e['op'] == 'pose')
                    event['submitted'] = event['matrix'] if 'reset' in name else [0]*6
                changed = json.dumps(data).encode()
            else:
                changed = raw[:-1]
            for replacement in (None, changed):
                with self.subTest(name=name, missing=replacement is None):
                    html = render(self.row, self.root, (path, replacement))
                    self.assertIn('24 of 24', html)
                    self.assertIn('No pose inference', html)
                    self.assertNotIn('Both predictions', html)
                    self.assertNotIn('consumed the reset', html)

    def test_equal_step_mismatch(self):
        path = ch.OUT / 'texture-trace/series.json'
        series = json.loads(path.read_bytes())
        series['trace'][0]['sourceEmpty'] = False
        html = render(self.row, self.root, (path, json.dumps(series).encode()))
        self.assertIn('Timing conclusions withheld', html)
        self.assertNotIn('24 of 24', html)
        self.assertNotIn('Both predictions', html)
        self.row['capture']['wins'] = 23
        self.assertIn('Timing conclusions withheld', render(self.row, self.root))


if __name__ == '__main__':
    unittest.main()
