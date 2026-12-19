"""Run with uv run --with numpy --with pillow oracle/test_feature_audit.py."""
from copy import deepcopy
import json
from pathlib import Path
from unittest.mock import patch
import struct
import tempfile
import unittest

import numpy as np

import challenge_gpu as challenge
import feature_audit as audit
from comparison import gpu, script_children, script_paths


class FeatureTests(unittest.TestCase):
    def test_child_evidence_requires_both_placements_and_current_gallery(self):
        with tempfile.TemporaryDirectory() as directory:
            live = Path(directory)
            gallery = live / 'script-children.html'
            gallery.write_text('checked')
            rows, results = [], {}
            identity = dict(assets={})
            for tag, spec in script_children.CASES.items():
                if tag in script_children.POSITIONS:
                    identity['assets'][tag] = 'changed'
                    if tag == script_children.FRESH:
                        rows.append(dict(path='rive-cpp/tests/unit_tests/assets/' + spec['riv'], sha256='changed',
                                         boards=[dict(name='Main')],
                                         scripts=[dict(board=0, key=603, emission='Emitted Zig', draw_calls='draw',
                                                       inputs=[dict(key=621), dict(key=631)])]))
                    results[tag] = dict(positions=script_children.POSITIONS[tag], recording=script_children.RECORDINGS[tag],
                                        recorded=7, peak=dict(canvas_webgl=0, canvas_metal=0, webgl_metal=0, consensus=0),
                                        binary_sha256='compiled', source_sha256='generated')
                    continue
                if tag in script_children.SELECTION:
                    identity['assets'][tag] = 'same file'
                    if tag == script_children.UNBOUND:
                        rows.append(dict(path='rive-cpp/tests/unit_tests/assets/' + spec['riv'], sha256='same file',
                                         boards=[{}, dict(name='Main')],
                                         scripts=[dict(board=1, key=603, emission='Emitted Zig', draw_calls='draw',
                                                       inputs=[dict(key=621)])]))
                    results[tag] = dict(ids=script_children.SELECTION[tag],
                                        recorded=len(script_children.RECORDINGS[tag]),
                                        peak=dict(canvas_webgl=0, canvas_metal=0, webgl_metal=0, consensus=0),
                                        binary_sha256='compiled', source_sha256='generated')
                    continue
                identity['assets'][tag] = tag
                rings = script_children.RINGS[tag]
                rows.append(dict(path='rive-cpp/tests/unit_tests/assets/' + spec['riv'], sha256=tag,
                                 boards=[{}, dict(name='Artboard')],
                                 scripts=[dict(board=1, key=603, emission='Emitted Zig', draw_calls='draw',
                                               inputs=[dict(key=621)]) for _ in rings]))
                results[tag] = dict(instances=[r[1] for r in rings], peak=dict(script_children.LIMITS, webgl_metal=0),
                                    recorded=4 * sum(r[1] for r in rings),
                                    binary_sha256='compiled', source_sha256='generated')
            receipt = gallery.with_suffix('.features.json')
            receipt.write_text(json.dumps(dict(inputs=identity, gallery=script_paths.sha(gallery),
                                                results=results, ticks=script_children.TICKS)))
            with patch.object(script_children, 'inputs', return_value=identity):
                checked = deepcopy(rows)
                self.assertEqual(audit.child_evidence(checked, live), 'current')
                self.assertEqual([s['child_evidence']['count'] for s in checked[1]['scripts']], [10, 20])
                self.assertIn('unbound', checked[2]['scripts'][0]['child_evidence'])
                incomplete = deepcopy(rows)
                incomplete[1]['scripts'].pop()
                self.assertNotEqual(audit.child_evidence(incomplete, live), 'current')
                self.assertNotIn('child_evidence', incomplete[0]['scripts'][0])
                saved = receipt.read_text()
                wrong = json.loads(saved)
                wrong['results'][script_children.FRESH]['recording'] = 'R1111111'
                receipt.write_text(json.dumps(wrong))
                self.assertEqual(audit.child_evidence(rows, live), 'inconsistent invalidation')
                self.assertNotIn('child_evidence', rows[3]['scripts'][0])
                partial = json.loads(saved)
                partial['results'][script_children.FADE]['recorded'] //= 2
                receipt.write_text(json.dumps(partial))
                self.assertEqual(audit.child_evidence(rows, live), 'incomplete')
                wrong = json.loads(saved)
                wrong['results'][script_children.BOUND]['ids'][2] = 1
                receipt.write_text(json.dumps(wrong))
                self.assertEqual(audit.child_evidence(rows, live), 'inconsistent board selection')
                self.assertNotIn('child_evidence', rows[2]['scripts'][0])
                receipt.write_text(saved)
                gallery.write_text('changed')
                self.assertEqual(audit.child_evidence(rows, live), 'stale')

    def test_child_trace_requires_local_clock_even_with_correct_placement(self):
        trace = ('frame 0 states=[]\nfeature scriptChildren slot=0 instances=0\n'
                 'frame 1 states=[]\nfeature child slot=0 x=0 y=0 ticks=0 alpha=1\n'
                 'feature scriptChildren slot=0 instances=1\n'
                 'frame 2 states=[]\nfeature child slot=0 x=0 y=0 ticks=1 alpha=1\n'
                 'feature scriptChildren slot=0 instances=1\n')
        with (patch.object(script_children, 'TICKS', 3),
              patch.dict(script_children.RINGS, {script_children.ORIGIN: [(0, 1, 0, 1)]})):
            script_children.check_trace(script_children.ORIGIN, trace)
            with self.assertRaisesRegex(ValueError, 'tick 3'):
                script_children.check_trace(script_children.ORIGIN, trace.replace('ticks=1', 'ticks=0'))

    def test_first_board_only_and_no_credit_from_case(self):
        drawable = dict(key=603, name='ScriptedDrawable', count=3)
        row = dict(path='x', boards=[dict(object=None, types=[])] + [
            dict(name='same', object=i, types=[drawable]) for i in (2, 6)])
        features, missing = audit.summarize([row], {'x': [
            dict(gate='hit', ab='same'), dict(gate='miss', ab='absent')]})
        self.assertEqual(features[0]['status'], 'path')
        self.assertEqual(features[0]['files'], ['x'])
        self.assertEqual(features[0]['gates'], ['hit'])
        self.assertEqual(row['boards'][1]['gates'], ['hit'])
        self.assertEqual(missing[0]['gate'], 'miss')

    def test_native_guard_rejects_payload_and_source_compilation(self):
        source = 'const __Script0=struct { fn create() void {} fn draw() void {} };'
        binary = b'MTLB newLibraryWithData:error:'
        payload = b'\x00\x07\x03' + bytes(range(100))
        gpu.check_native(source, binary, payload)
        with self.assertRaisesRegex(ValueError, 'payload'):
            gpu.check_native(source, binary + payload, payload)
        v6 = b'\x00\x06\x03' + payload[3:]
        with self.assertRaisesRegex(ValueError, 'payload'):
            gpu.check_native(source, binary + v6, v6)
        with self.assertRaisesRegex(ValueError, 'precompiled'):
            gpu.check_native(source, binary + b'newLibraryWithSource:', payload)
        with self.assertRaisesRegex(ValueError, 'callbacks'):
            gpu.check_native('', binary, payload)

    def test_route_mapping_rejects_a_swap_with_all_verb_names_present(self):
        routes = script_paths.ROUTES
        source = 'pub const render_event = struct { s.scriptDraw_event.handler(); }\n'
        source += 'pub const scriptOps_event = struct { comptime __H: type\n'
        source += ''.join(f'const {effect} = __H.{effect};\n' for effect in routes)
        source += '}\npub const scriptDraw_event = struct { s.scriptOps_event.handler();\n'
        source += ''.join(f'fn {effect}() void {{ s.{verb}_event.handler(); }}\n'
                          for effect, verb in routes.items()) + '}'
        script_paths.check_routes(source)
        swapped = source.replace('path_move', 'temp').replace('path_line', 'path_move').replace('temp', 'path_line')
        for bad in (swapped, source.replace('comptime ', ''), source.replace('scriptDraw_event.handler', 'direct'),
                    source.replace('s.scriptOps', '__koru_cap_s.scriptOps')):
            with self.assertRaises(ValueError):
                script_paths.check_routes(bad)

    def test_path_evidence_is_bound_to_inputs_and_a_single_placement(self):
        with tempfile.TemporaryDirectory() as tmp:
            live = Path(tmp)
            gallery = live / 'script-paths.html'
            gallery.write_text('verified')
            rows, results, assets = [], {}, {}
            for tag, case in script_paths.CASES.items():
                assets[tag] = tag
                script = dict(key=603, board=1, object=6, emission='Emitted Zig', draw_calls='drawPath')
                rows.append(dict(path='rive-cpp/tests/unit_tests/assets/' + case['riv'], sha256=tag,
                                 boards=[{}, dict(name=case['ab'])], scripts=[script, dict(script, board=0)]))
                observed = list(script_paths.ROUTES)
                if tag == script_paths.SPEC['gate']:
                    observed.remove('feather')
                    observed.remove('gradientStroke')
                results[tag] = dict(routes=script_paths.ROUTES, observed=observed, stream=script_paths.OPERATIONS[tag],
                                    binary_sha256='a'*64, source_sha256='b'*64,
                                    peak=dict(canvas_metal=1, canvas_webgl=1, webgl_metal=1, consensus=1, canvas_hard=1))
            receipt = gallery.with_suffix('.features.json')
            identity = dict(assets=assets, renderer='current')
            data = dict(inputs=identity, ticks=20, results=results, gallery=script_paths.sha(gallery))
            receipt.write_text(json.dumps(data))
            with patch.object(script_paths, 'inputs', return_value=identity):
                sample = deepcopy(rows)
                self.assertEqual(audit.script_evidence(sample, live), 'current')
                self.assertIn('path_evidence', sample[0]['scripts'][0])
                self.assertNotIn('path_evidence', sample[0]['scripts'][1])
                duplicate = deepcopy(rows)
                duplicate[1]['scripts'][1]['board'] = 1
                self.assertNotEqual(audit.script_evidence(duplicate, live), 'current')
                self.assertNotIn('path_evidence', duplicate[0]['scripts'][0])
                gallery.write_text('changed')
                self.assertEqual(audit.script_evidence(rows, live), 'stale')
                gallery.write_text('verified')
                results[tag]['observed'].remove('feather')
                receipt.write_text(json.dumps(data))
                self.assertNotEqual(audit.script_evidence(rows, live), 'current')
            with patch.object(script_paths, 'inputs', return_value=dict(identity, renderer='changed')):
                self.assertEqual(audit.script_evidence(rows, live), 'stale')

    def test_bad_lengths(self):
        data = struct.pack('<4sHBBBII', b'BTSR', 4, 1, 0, 2, 0, 12)
        with self.assertRaises(ValueError):
            audit.shader_table(data)
        with self.assertRaises(ValueError):
            audit.script_strings(b'\x07\x03\x01\x09short')
        with self.assertRaises(ValueError):
            audit.shader_source(b'\x00\x02\x00\x00\x00x')

    def test_split_rejects_frozen_tint_or_displaced_scene(self):
        ref = np.full((256, 256, 4), 255, np.uint8)
        ref[:, :, 0] = np.arange(256)
        frame = np.full((500, 500, 4), 40, np.uint8)
        frame[70:327, 64:321] = 255
        frame[71:326, 65:320] = ref[1:, :255]
        frame[70, 64, :3] = frame[326, 64, :3] = [26, 116, 116]
        frame[70, 320, :3] = 148
        frame[326, 320, :3] = 147
        tint = np.array([1, .5, 1, 1])
        gpu.check_split_frame(1, frame, ref, ref, tint)
        attenuated = frame.copy()
        attenuated[70, 64, :3] = [33, 79, 79]
        with self.assertRaisesRegex(ValueError, 'corner coverage'):
            gpu.check_split_frame(1, attenuated, ref, ref, tint)
        with self.assertRaisesRegex(ValueError, 'uniform'):
            gpu.check_split_frame(13, frame, ref, ref, tint)
        with self.assertRaisesRegex(ValueError, 'placement'):
            gpu.check_split_frame(1, np.roll(frame, 1, axis=1), ref, ref, tint)
        with self.assertRaisesRegex(ValueError, 'pass mismatch'):
            gpu.check_split_frame(1, frame, ref[:, ::-1], ref, tint)

    def test_previous_pose_is_distinct_from_a_delayed_shader_or_renderer(self):
        ref = np.zeros((10, 10, 4), dtype=np.int16)
        current, previous, pose = (ref.copy() for _ in range(3))
        current[0] = 4
        previous[1] = 2
        pose[2] = 1
        scores = challenge.texture_errors(ref, current, previous, pose)
        self.assertEqual(scores, [0.4, 0.2, 0.1])
        self.assertTrue(challenge.timing_matches(scores))
        for wrong in ((current, previous, previous), (pose, previous, pose),
                      (current * 5, previous, pose)):
            self.assertFalse(challenge.timing_matches(challenge.texture_errors(ref, *wrong)))

    def test_blank_or_misplaced_effect_fails(self):
        blank = np.zeros((120, 160, 4), dtype=np.uint8)
        ref = blank.copy()
        ref[:, :80] = 200
        self.assertEqual(gpu.compare_pass('burst', ref, ref)['peak'], 0)
        for a, b in [(blank, blank), (blank, ref), (ref[:, ::-1], ref)]:
            with self.assertRaises(ValueError):
                gpu.compare_pass('burst', a, b)

    def test_burst_requires_hit_and_authored_delay(self):
        frame = ('frame 0 states=[]\nfeature gpu aura 480x270 vertices=3 count=1 opacity=1\n'
                 'feature scriptDraw slot=1 strokes=22\nfeature outerFeather\nfeature outerFeather\n'
                 'feature gpu particles 1600x900 vertices=6 count=20 opacity=1\n')
        active = frame.replace('feature scriptDraw', 'feature gpu burst 1600x900 vertices=6 count=22 opacity=1\nfeature scriptDraw')
        def series(delay):
            return frame*delay + active*(gpu.N-delay)
        gpu.check_trace(series(8), True)
        gpu.check_trace(series(gpu.N), False)
        for trace, hit in [(series(8), False), (series(7), True), (series(gpu.N), True)]:
            with self.assertRaises(ValueError):
                gpu.check_trace(trace, hit)

    def test_control_and_missing_draw(self):
        normal = 'frame 0 states=[]\nfeature scriptDraw slot=0 strokes=22\nfeature outerFeather\n'
        hard = normal.replace('feature outerFeather\n', '')
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'receipt'
            for default, control in [(normal, normal), (hard, hard),
                                     (normal.replace('strokes=22', 'strokes=0'), hard)]:
                with self.assertRaises(ValueError):
                    audit.feather.record_features(dict(ball_agent=default*10,
                                                       ball_agent_hard=control*10), path, 'rev')
            self.assertFalse(path.exists())


if __name__ == '__main__':
    unittest.main()
