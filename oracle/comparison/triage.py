"""Build a review copy from the saved gallery and optional newer capture sets."""
import argparse
import base64
from collections import Counter
from datetime import datetime
import hashlib
import json
from pathlib import Path

from comparison.build import HERE, difference, png
from comparison.timing import load

# Visual observations on the December review set. Never feed these into scoring.
GROUPS = [
    ('Playback', [
        ('quantize_test', 'Rive holds each pose for six ticks. Koru moves every tick. Compare ticks 1, 5 and 7.'),
        ('oneshotblend', 'Watch the arrow. Rive turns while Koru holds the opening pose.'),
        ('data_bound_keyframe_test', 'The square moves in Koru while Rive holds. Check the bound value.'),
        ('watermark_playback_test', 'The marks start together and separate. Check vertical motion across ticks.'),
        ('artboard_opacity_and_transform_test', 'Rive changes while Koru holds. Check opacity capture as well as motion.'),
        ('collapsing_elements', 'The strip already differs at the start. Only Rive changes later. Check layout and state.'),
    ]),
    ('State and inputs', [
        ('transition_artboard_condition_test', 'The red strip grows on one side. Compare the transition from tick 1.'),
        ('transition_index_condition deterministic_mode virtualize_blendmode', 'Compare the active colors and selected state before inspecting paint.'),
        ('entry off_road_car', 'Different poses persist across samples. Check the starting state and transforms.'),
        ('data_global_repro', 'The same blue circle stays in two different places. Check initial data and position.'),
    ]),
    ('Text and layout', [
        ('clfp_item clfp_hover kn_sm_input kn_clfp_item cl1_main kn_cl1 knm_cl1 cl1_item', 'Compare label alignment and button corners.'),
        ('cl2_item cl2 cl2_t10 kn_cl2 kn_cl2_t10 knm_cl2 hw kn_hw knm_hw', 'Inspect the lettering in Difference view.'),
        ('text_effect_opacity_buckets', 'Compare opacity across the two lines of text.'),
        ('dsm dsm_row layout_order_pointer_test artboard_list_map_rules layout_animation_transition_test', 'Check element widths and row boundaries.'),
    ]),
    ('Layers and effects', [
        ('draw_rule_cycle draw_target_missing_drawable', 'Compare which shape is on top where the shapes overlap.'),
        ('path_effect_with_feathers group_effect reuse_path_in_effect trim_path_linear trim_path stacked_path_effects', 'Inspect the path silhouette, repeated strokes and cut ends.'),
        ('clip_anim_nodes clip_circle image_listener_targets', 'Check coverage at the clip boundary.'),
        ('coin cdo tape death_knight ai_assitant', 'Check shading and transparency. Older Koru captures can lose alpha.'),
    ]),
    ('Mixed differences', [
        ('echo_show_demo bankcard car_widgets_v01 juice', 'Several details differ. Check missing content and text separately from color.'),
        ('quiet_interpolator_rows quiet_hosting_rows', 'Compare the number and position of the small marks.'),
    ]),
]

ROOT = HERE.parent


def read_gallery(path):
    text = path.read_text()
    return json.JSONDecoder().raw_decode(text, text.index('{"rows":'))[0]


def add_series(data, folder, row):
    tag = row['gate']
    ours, refs, _ = load(folder, tag)
    def add(im):
        raw = png(im)
        key = hashlib.sha256(raw).hexdigest()[:20]
        data['assets'][key] = base64.b64encode(raw).decode()
        return key
    frames = []
    for i, right in enumerate(ours):
        left = refs[i+1]
        mask, count = difference(left, right)
        paths = [folder / f'{tag}_t{i+1}.png', folder / f'{tag}_f{i}.png']
        dates = [datetime.fromtimestamp(p.stat().st_mtime).strftime('%Y-%m-%d %H:%M') for p in paths]
        frames.append(dict(t=i+1, count=count, dates=dates, mask=add(mask),
                           images=[add(left), add(right)],
                           flat=any(all(a == b for a,b in im.getextrema()) for im in (left,right))))
    frames.sort(key=lambda f:f['t'] != row['tick'])
    def changed(side):
        keys = [f['images'][side] for f in sorted(frames, key=lambda f:f['t'])]
        return [i for i,(a,b) in enumerate(zip(keys, keys[1:]),2) if a != b]
    if tag == 'quantize_test' and changed(0) == changed(1) == [7]:
        row['finding'] = ('Small residuals','Both players hold through tick 6 and move on tick 7. Compare the top left corner.')
    if tag == 'watermark_playback_test' and changed(0) == changed(1) == [2,4,6,8,10]:
        offsets = {(a.getbbox()[0]-b.getbbox()[0], a.getbbox()[1]-b.getbbox()[1])
                   for i,b in enumerate(ours,1) if (a := refs[i]).getbbox() and b.getbbox()}
        if offsets == {(560,200)}:
            row['finding'] = ('Text and layout','Same change ticks. Koru places the mark 560 px left and 200 px higher.')
    if tag == 'artboard_opacity_and_transform_test' and not changed(1) and changed(0):
        row['finding'] = ('Playback','Rive changes while Koru holds, even with opacity preserved.')
    row.update(frames=frames, issues=[], source='Timing run · 10 ticks',
               originalThumbs=frames[0]['images'], worstThumbs=max(frames,key=lambda f:f['count'])['images'])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--series', type=Path)
    parser.add_argument('--selection', type=Path)
    args = parser.parse_args()
    data = read_gallery(ROOT/'comparison.html')
    newer = {}
    if args.selection:
        selected = read_gallery(args.selection)
        data['assets'].update(selected['assets'])
        newer = {r['gate']:r for r in selected['rows'] if r['frames']}
    labels = {tag:(group,note) for group,items in GROUPS for names,note in items for tag in names.split()}
    order = [g for g,_ in GROUPS]+['Small residuals','Within tolerance','Flat samples','Missing']
    for row in data['rows']:
        tag = row['gate']
        row['source'] = 'Archive'
        if args.series and (args.series/f'{tag}.trace').exists():
            add_series(data,args.series,row)
        elif tag in newer:
            ambiguous = row['ambiguous']
            row.update(newer[tag], source='Newer single tick', ambiguous=ambiguous)
        frames = row['frames']
        if not frames:
            group,note = 'Missing','No usable pair. Check capture before judging the player.'
        elif not any(f['count'] for f in frames):
            if all(f['flat'] for f in frames):
                group,note = 'Flat samples','Solid samples give little evidence about playback.'
            else:
                group,note = 'Within tolerance','No sampled pixel exceeds the threshold.'
                if tag=='reverse_state_freeze' and row['source'].startswith('Timing'):
                    note = 'The fade matches with alpha preserved. The old capture lost opacity.'
        elif 'finding' in row:
            group,note = row['finding']
        elif tag in labels:
            group,note = labels[tag]
        elif max(f['count'] for f in frames)/(row['w']*row['h']) < .005:
            group,note = 'Small residuals','Under 0.5% of the frame. Inspect the mask for small missing details.'
        else:
            group,note = 'Mixed differences','Check the difference mask before assigning a cause.'
        row.update(group=group,note=note,priority=order.index(group),
                   sequence=list(labels).index(tag) if tag in labels else len(labels))
    print(Counter(r['group'] for r in data['rows']),Counter(r['source'] for r in data['rows']))
    out = ROOT/'live'/'review.html'
    out.parent.mkdir(exist_ok=True)
    encoded = json.dumps(data,separators=(',',':')).replace('<',r'\u003c')
    out.write_text((HERE/'index.html').read_text().replace('/*DATA*/',encoded))


if __name__ == '__main__':
    main()
