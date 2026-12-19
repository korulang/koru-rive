"""The layout draws nothing, so a matching image cannot prove the script ran."""
import unittest

from placement.check_data_global import PREFIX, probe


class DataGlobal(unittest.TestCase):
    def test_browser_and_native_callbacks(self):
        events = []
        for phase in ('first-update', 'first-advance'):
            events += [f'{PREFIX}v0.1.0 context={phase} Data=table ProbeChipVM=table new=function',
                       f'{PREFIX}v0.1.0 constructor context={phase} ok=true result=userdata']
        self.assertEqual(probe(['log: ' + line for line in events]), probe(events))
        for bad in ([], events[:2], events * 2, events[::-1],
                    [line.replace('ok=true', 'ok=false') for line in events],
                    [line.replace('result=userdata', 'result=table') for line in events]):
            with self.assertRaises(ValueError):
                probe(bad)
