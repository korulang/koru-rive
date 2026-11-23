# wt-vmeval session state (VM/SM-EVAL subsystem, hc:t3n commission)

Worktree: /Users/larsde/src/koru-rive/.claude/worktrees/wt-vmeval, detached HEAD b9bc816.
Renderer: rive/index.kz (~10.4k lines, single file). Build: `KORU_BACKEND_LIBPATH=~/src/oshun/canvas/koruos-darwin ~/src/koru/zig-out/bin/koruc build corpusdump.k -o /tmp/corpusdump_vmeval`.
Private dump dir: /tmp/corpus_ops_vmeval/ (sibling t5q uses /tmp/corpusdump + /tmp/corpus_ops — DO NOT collide).
Oracle goldens: oracle/goldens/corpus/<fixture>.txt. Comparator: oracle/tier1_compare.py (hardcodes /tmp/corpus_ops — for own dumps use inline python or copy files in).

## Findings so far

- ORACLE TRUTH (oracle/dump.cpp): golden only runs `sm->advanceAndApply(dt)` + `inst->advance(dt)` per SM. Standalone LinearAnimations NEVER play. `Artboard::advanceInternal` iterates m_advancingComponents only — LinearAnimation is not one.
- appendLinearAutoPlay (index.kz ~3026) adds unreferenced type-31 anims to g_smAnimList — likely WRONG vs ref, but landed for car_widgets (comment: 379 prop37 color tracks). Gated both call sites behind RIVE_NO_AUTOPLAY env (default still autoplays = zero behavior change). NEEDS car_widgets regression check with env=1.
- COIN falsification: golden coin is FULLY STATIC all 30 frames (static==fr0==fr15 all draws). Ours diverges on tk6=CubicDetachedVertex verts, y off by ~+0.72 (e.g. 0.2836 vs -0.4363). Coin = SKINNED mesh: Shapes 28/43/60 with Skin(43)/Tendon(44), RootBone(24,27)+TranslationConstraint(25)+ScaleConstraint(26), CubicDetachedVertex slots 19-25,34-40,51-61. SM obj101: NO transitions, NO AnimationStates — only EntryState/AnyState/ExitState + 3 StateMachineNumber inputs (joystick). Anim 93 'Vertical' keyframes slot16(RootBone obj27) props 17+91.
- RIVE_NO_AUTOPLAY=1 coin dump BYTE-IDENTICAL to autoplay dump → autoplay does NOT cause coin verts. Divergence is in skinning/bone/constraint eval, NOT animation selection. "coin tk6 verts → active-animation scoping" hypothesis FALSIFIED as stated (or the kf path is ignoreOwner/unfiltered).
- Multi-layer: code at ~2937-3004 already resolves EVERY layer's winner into g_smAnimList → syncActiveAnims → g_activeAnims; kfOwnerOk accepts any owner in list; keyframedValueT picks topmost (last) layer for shared (slot,key). Per-layer timebases via g_activeAnimTicks on kind-95 path. HANDOFF residual may be stale OR gaps remain in transition `from`-state tracking (steady-state heuristic: first passing transition wins, t.from only checked for EntryState).

## Running
- /tmp/corpus_ops_vmeval/: coin.txt ball_test.txt done; data_viz_demo.txt huge (56MB+, was still writing); db_health_tracker.txt, car_widgets_v01.txt were mid-dump.
- /tmp/cw_noap.txt: car_widgets dump with RIVE_NO_AUTOPLAY=1 was running (background shell e7a9f5).

## Next
1. Finish car_widgets no-autoplay check → decide if autoplay removal is safe/correct.
2. Coin: trace vertPosA/skin path for the 0.72 offset (bones? constraints? unfiltered kf?).
3. vm-condition-eval non-numeric comparators (color 483/string 486/enum 485/bool 481/artboard 630/497) — cluster scan at ~2883 handles only 482+473/472+447+484+481.
4. Re-dump failing cluster, tier1_compare, PARITY.md ledger, commit on detached HEAD.

## UPDATE (coin resolved out-of-scope)
- Golden coin frames are ALSO fully static (static==all frames; earlier "diff" was just the --- sm0 --- marker). BOTH sides static, different pose → coin tk6 verts = STATIC-Pose skeleton/constraint eval gap, NOT SM/anim scoping. Autoplay on/off byte-identical confirms. Consistent with commission's bone13 carve-out: bone-transform arc owns it. SM-EVAL residual for coin: NONE.
- appendLinearAutoPlay still gated behind RIVE_NO_AUTOPLAY (default ON). car_widgets noap dump was running — check /tmp/cw_noap.txt vs golden to decide whether autoplay should be removed entirely (ref never autoplays; but it was added for car_widgets prop37 tracks — if car_widgets regresses without it, the real fix is SM-resolution, not autoplay).

## UPDATE 2 (comparator census + first oracle hits)
- /tmp/cond_census.txt DONE: corpus-wide SM-condition type census. Non-numeric comparator carriers: component_based_conditions (483 color+484+485 enum+486 string), viewmodel_based_condition (483+486+602 asset), custom_property_enum (485), bidirectional_binding_source (485+593+505), transition_self_comparator_test (593), artboard_width_test/transition_artboard_condition_test/watermark_playback_test (496+497), scripted_data_converter_bound_input (486), spotify_kids_demo (486), rewards_demo/superbowl/text_style_global_list_item (485), component_trigger_condition/custom_property_trigger/nested_trigger_relay/etc (505 trigger).
- TIER1 on 4 oracle fixtures (dumps in /tmp/corpus_ops_vmeval + copied to /tmp/corpus_ops): component_based_conditions Artboard 0/30 FAIL + Artboard2 30/30 PASS; viewmodel_based_condition 0/30 FAIL; custom_property_enum 30/30 PASS; transition_self_comparator_test ALL PASS (4 abs).
- component_based_conditions 'Artboard' golden emits ZERO events all 30 frames (fully gated/dark); OURS emits full draw stream (500x500 bg + content). Divergence = we render an artboard ref doesn't — mount/visibility/SM-state gate, NOT obviously comparator math. viewmodel_based_condition golden HAS all 30 nonempty frames → real content divergence there.
- Next: identify why ref draws nothing on cbc Artboard (check its SM/mount structure — likely a NestedArtboard or SM-gated visibility our eval misses); then viewmodel_based_condition first-diff.
