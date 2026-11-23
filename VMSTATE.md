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

## UPDATE 3 (cbc Artboard dark-gate mechanism — LEAD)
- cbc artboard0 (obj15): ONE Shape(16)>Rectangle(17) 500x500 + LayoutComponentStyle(20) + 2 Fills; SIX LinearAnimations (23,27,31,39,47,55) keyframing KeyFrameColor/KeyFrameDouble (fill color/opacity); SM obj56 'State Machine 1' layer57 with AnimationStates animId 1-4 and transitions gated by 482 VM conditions.
- CRITICAL: condition clusters use type **667 TransitionPropertyComponentComparator** (props 977 objectId=1, 978 propertyKey=15/16/17) + 479 TransitionPropertyViewModelComparator + 473/447 VM binds (pk636, path varints{1,0}) + 484 number comparator — NOT the 483/485/486 value comparators this fixture was census-tagged for. 667 is a COMPONENT-property comparator (compares a property OF a component/object in the artboard, e.g. objectId→drawable prop), absent from my earlier 47x-63x census grep (it's 66x).
- Dark-gate hypothesis: ref's entry transition (obj72, EntryState71→stateToId4) fires because its 482 condition evaluates TRUE (auto-bound VM instance prop636 vs component prop16); the resulting AnimationState's animation keyframes hide the rect (opacity/color→0) → golden empty. Ours fails closed on unhandled 667/479 comparator types → stays EntryState → static visible pose → 19 ops/frame. RIVE_NO_ANIM=1 and RIVE_NO_AUTOPLAY=1 both still emit 19 ops = consistent (no anim → static draw).
- NEXT: decode 667 semantics in rive-cpp (TransitionPropertyComponentComparator — what objectId/propertyKey address, how it compares), implement in the 482 cluster scan (left/right operand resolution), verify cbc Artboard goes dark + Artboard2 stays 30/30. Then 483/485/486 for viewmodel_based_condition.
- Seat ruling (hc t3n): proceed NEXT in order — cbc dark-gate first, then comparator eval, then multi-layer verification. RIVE_NO_AUTOPLAY default-on = ref semantics (standalone LinearAnimations don't advance); autoplay removal pending car_widgets noap regression (/tmp/cw_noap.txt was still dumping).

## UPDATE 4 (667 decode in progress — rive-cpp source)
- rive-cpp src/animation/transition_viewmodel_condition.cpp builds ConditionComparison objects: ConditionComparisonSelf (bindable changed-flag), ConditionComparisonNumber (left/right ConditionComparandNumber->value(sm)), Boolean, and presumably Color/String/Enum/Artboard variants further down file (~line 120+, not yet read).
- ConditionComparand* classes resolve operand values from the SM instance: property comparators (479 VM-property, 667 component-property) vs value comparators (484 number/485 enum/486 string/483 color/505 trigger/593 self/602 asset/630 artboard) vs bindable comparators (473 etc).
- STILL TO READ: rest of transition_viewmodel_condition.cpp (comparand classes + how 667 objectId/propertyKey resolve — likely artboard object property via DataBind or direct prop read), transition_property_viewmodel_comparator.cpp, transition_property_comparator.cpp, transition_comparator.cpp eval path.
- Our side: index.kz ~2883-2920 482-cluster scan handles 473/472+447 left via smCondVmValue, 484/481 right only; 479/667 left-property comparators and all non-numeric right comparators unhandled → fail closed.

## UPDATE 5 (667 semantics decoded)
- rive-cpp transition_viewmodel_condition.cpp: 667 TransitionPropertyComponentComparator = comparand reading a CORE property off an artboard object: `artboard->resolve(comp->objectId())` → Core* target; requires `CoreRegistry::objectSupportsProperty(target, propertyKey)`; value via `CoreRegistry::getDouble/getUint/getBool/getString/getColor(target, propertyKey)` (ConditionComparandComponentCore{Number,UintAsNumber,Boolean,String,Color} classes ~line 1253+). objectId resolves within the artboard (id space TBD — likely object index/id prop, NOT slot).
- 479 TransitionPropertyViewModelComparator = comparand reading a VM property (the left side in our current code path via smCondVmValue).
- Condition = left comparand vs right comparand + ConditionOperation (482's opValue=4/5 = comparison ops).
- cbc: objectId=1 propKey 15/16/17 — need artboard->resolve(1) target + prop meaning (15/16/17 on that object type).

## UPDATE 6 (667 resolve path)
- rive-cpp: `resolveComponentTarget` = `artboard->resolve(comp->objectId())` → Core*; gated by `CoreRegistry::objectSupportsProperty(target, propertyKey)`; `describeComponentSide` maps propertyKey→CoreRegistry field type (CoreDoubleType/Bool/String/Color/Enum/Trigger/Asset/Artboard/ViewModel ids) choosing comparand kind.
- OPEN: artboard->resolve(objectId) id-space (object id vs index vs slot); propKey 15/16/17 meaning for the resolved object; ConditionOperation enum for 482 opValue 4/5.

## UPDATE 7 (objectId space + cbc structure)
- artboard->resolve(objectId) runtime = m_Objects[objectId] — index into the ARTBOARD's own object list (m_Objects[0]=Artboard itself likely). cbc objectId=1 → 2nd artboard object (probably Shape obj16 or the Rectangle). propKey 15/16/17 = rotation/scaleX/scaleY per our transform-prop convention (index.kz ~1516).
- cbc condition clusters have NO 484/485/486 value comparator — pairs are VM-property (479→473/447→VM prop636 path{1,0}) vs component-property (667→obj1.prop15/16/17). 482 opValue=4/5 = ConditionOperation (enum TBD).
- Comparator objects carry props=0 mostly; pairing is positional/structural within the 482 cluster (condStart..condEnd scan).

## UPDATE 8 (comparand slot model)
- rive-cpp condition eval: each 482 has a ComparisonShape (Number/Boolean/String/Color/Enum/Trigger/Asset/Artboard/ViewModel) + typed comparand SLOTS (slot->number/boolean/string/...); children scanned and each comparator fills a slot by kind: 479→bindable VM comparand (via its bindableProperty), 484-486/505/etc→literal value comparand, 667→component/core property comparand, 473-family→bindable comparand.
- Pairing left/right TBD — read assembly ~line 380-500 + 1140-1260 next.

## UPDATE 9 (pairing rule + eval model — IMPLEMENTATION SPEC)
- rive-cpp: TransitionViewModelCondition.comparator(v) fills m_leftComparator FIRST then m_rightComparator — comparators pair LEFT/RIGHT in FILE ORDER within the 482 cluster (TransitionComparator-typed children only; 473/447 bindable chains are NOT comparators, they're the VM-resolution path the 479 references).
- Special cases: right=593 Self→ConditionComparisonSelf(left bindable); left=479-bindable-trigger + right=505→Self. Else: intersect comparator kinds→ComparisonShape→typed comparands→ConditionOperation(op).
- Comparand values: 479→VM property via bindable chain (= our smCondVmValue path); 667→artboard->resolve(objectId)=m_Objects[idx] core prop via CoreRegistry::get*(propertyKey) — LIVE evaluated value (animation-posed, not static); 484-486→literal prop values; 481→literal bool.
- cbc: per-condition left/right order VARIES (cond@60: 479 then 667; cond@73: 667 then 479) — must preserve file order.

## UPDATE 10 (op enum + compare semantics)
- TransitionConditionOp (uint8): enum TransitionConditionOp:uint8 = equal0 notEqual1 lessThanOrEqual2 greaterThanOrEqual3 lessThan4 greaterThan5 (transition_condition_op.hpp). cbc opValue 4=lessThan, 5=greaterThan. Compare typed: float/bool/string/int/uint32/color; enums as ints.
- Compare is typed: float/bool/string/int/uint32/color via ConditionOperation subclasses; enums compare as ints.

## UPDATE 11 (482 impl landed — build green, cbc still dark)
- IMPLEMENTED in index.kz (~1979-2098 helpers, ~3014-3038 482 block): SmCondVal typed union (num/boolean/str/color/enumv), isSmComparatorType {477,478,479,481,483,484,485,486,496,505,593,601,602,630,667}, isSmBindableType family, smCondComponentValue (667: artboardObjAt rank + live kf-aware prop read + transform defaults 13-15→0,16-18→1), smCondComparatorValue (479→smCondVmScalar via nearest preceding bindable+447; literals 481→647,483→651,484→652,485→653,486→654), smCondKindEq/Ord/Compare (kind-mismatch→false). smCondVmValue kept as f32 wrapper (fontSize caller @6358 unaffected). Stray-type list extended with comparator types.
- Build green. component_stateful_vm_instance_2 crash = PRE-EXISTING (verified: stashed HEAD binary crashes identically — textDrawPath free alignment, unrelated).
- TRACE cbc: all 4 conditions resolve BOTH operands (vmval→num 0, component→transform props) but ALL fail → all transitions ok=false → EntryState → static draw. Golden ab0 frames are literally EMPTY (parts[1] fr0 body len 0).
- OPEN: why ref draws NOTHING on cbc ab0 — hypotheses: (a) ref layer initial state ≠ EntryState (starts in an AnimationState whose anim hides content); (b) ref fires a transition our eval misses (VM value/instance wrong — ours resolved vmId=1 propId=0 inst=13=0); (c) static-pose invisibility (opacity/hidden) we don't honor.
- NEXT: check rive-cpp StateMachineLayerInstance initial state + whether ref's auto-bound VM value differs (findVmInstanceLocal picked inst13).

## UPDATE 12 (investigation state at context limit)
- StateMachineLayerInstance lives inside state_machine_instance.cpp (no separate file). Still need: layer initial-state semantics — does ref start layers in EntryState or first AnimationState? Check state_machine_instance.cpp for layer reset/entry logic.
- cbc ab0: ALL our conditions fail (VM=0 vs component transforms) → EntryState → static visible. Golden frames EMPTY → ref either fires a transition (different VM value/instance or component prop) or starts in a hiding AnimationState.
- Our VM resolution: vmId=1 propId=0 → inst=13 → 0. Verify against ref's auto-bind choice (bindViewModelInstances picks file's first instance — maybe NOT inst13; findVmInstanceLocal heuristic may pick wrong instance).
- Uncommitted work in index.kz: full 482 comparator-pairing rewrite (builds green, no regressions on 6 VM fixtures tested; cbc/csvmi2 unchanged-fail).
- Dumps: /tmp/corpus_ops_vmeval/ has fresh dumps; /tmp/corpus_ops/ has copies for tier1. Big-cluster dumps (db_health_tracker, data_viz_demo, car_widgets) may still be running/partial — check before corpus claims.

## UPDATE 13 (cbc FIXED; custom_property_enum regressed — enum condition semantics)
- COMMITTED d8513a2 (VMSTATE). UNCOMMITTED index.kz: 482 comparator-pairing rewrite + autoplay flip.
- BREAKTHROUGH: cbc 30/30 BOTH artboards after flipping autoplay default OFF (RIVE_AUTOPLAY env now ENABLES for probing; was RIVE_NO_AUTOPLAY disabling). Phantom winners [23,55] were standalone LinearAnimations autoplaying → tinted fill ffc100a8 vs golden ff747474. animId0(obj23) IS referenced by layer-2 state146 → smRefs missed it OR ref gates differently.
- REGRESSION: custom_property_enum 30/30→0/30. All 5 anims SM-referenced (autoplay no-op for it) → cause is my 482 rewrite making enum conditions PASS that ref fails. Old code: 485 unhandled→right=null→all fail→static=golden. New: VM enumv=0==485 literal 0→fires→anim plays→ffd20000 vs golden ff747474.
- Enum semantics (ref): ViewModelInstanceEnum.m_PropertyValue is **Id** type (default 0); ConditionComparandEnumBindable reads bindableInstance->propertyValue() (uint32) vs 485's value; obj9 instance UNSET (no prop560). DataEnumCustom 'enum-b' values red/green/blue/yellow (objs2-5, key strings).
- OPEN: why ref's ==0 enum condition fails — hypotheses: (a) bindablePropertyInstance null→but value()=0 still equals; (b) enum Id space ≠ index space (unset Id=0 vs literal index→DataEnumValue id); (c) from-state gating — transition not candidate in ref.
- Trace: cpe layer base=0 trans from=2→to=1 ok=true stAnim=true; base=4 from=5→to=2 ok=true stAnim=false + 3 fails. Winners=[41,37].

## UPDATE 14 — BREAKTHROUGH: all 8 target fixtures 30/30 (16/16 streams)
- custom_property_enum 30/30 (fail-closed unbound fixed regression), component_based_conditions 30/30 BOTH, **viewmodel_based_condition 30/30** (was 0/30 — 483/485/486+unbound-failclosed landed it), component_stateful_vm_instance 30/30, scripted_transition_condition 30/30, state_machine_triggers 30/30, data_bind_artboard_input 30/30×3, transition_self_comparator_test 30/30×5.
- TWO mechanisms landed together: (1) autoplay default OFF (RIVE_AUTOPLAY env enables) — phantom standalone-anim winners tinted cbc; (2) unbound VM conditions fail closed — removed findVmInstanceLocal file-ord0 fallback in smCondVmScalar instance resolution (ref bindablePropertyInstance=null unbound → kind-intersection empty → ConditionComparisonNone → false). custom_property_enum golden PROVEN unbound: /tmp/dump_unbound == golden byte-identical; /tmp/dump_vmbound gives ffd20000 (red) ≠ golden.
- dump_vmbound/dump_unbound built at /tmp (main checkout libs). Goldens = unbound oracle output.
- REGRESSION SWEEP PENDING: autoplay-off may break fixtures whose standalone anims ref DOES play (car_widgets comment claimed pink anims); fail-closed may break nested-VM fixtures relying on findVmInstanceLocal mount-scope (csvmi2, component_stateful_vm_instance_2). Need corpus-wide tier1 re-run vs 60-fixture pass list.
- UNCOMMITTED index.kz: 482 rewrite + autoplay flip + unbound fail-closed. Ready to commit after sweep.

## UPDATE 15 (regression sweep in progress)
- Spot checks PASS: collapsed_databinds_test 30/30×3, bindable_focus_tree_swap 30/30×3 (nested VM databinds + focus-tree survive fail-closed).
- 0/30 (baseline-failing, NOT confirmed regressions): component_list_2, component_list_virtualized, car_widgets_v01, component_stateful_vm_instance_2 — all were named failing/pre-existing-divergent in PARITY.md.
- car_widgets_v01: NOT a crash — 200s timeout (EXIT:124), fixture is huge (4 artboards, >23MB ops). Earlier "Abort trap" was timeout-kill artifact. 0/30 = baseline failing fixture. csvmi2 crash proven PRE-EXISTING (stashed-HEAD binary crashes identically, textDrawPath free-alignment).
- Full corpus dump running: /tmp/dump_all.sh → /tmp/corpus_ops/*.txt (433 fixtures, ~40 done at last check). tier1_compare over all after.
- dump_vmbound + dump_unbound built at /tmp via main-checkout libs (worktree has no rive-cpp dir — it's main-only).

## UPDATE 16 (seat correction: poll to completion inside turn)
- Seat ruled: poll the 433-dump to completion → tier1 sweep → certify 60-fixture pass list → PARITY.md → multi-layer (car_widgets). Do NOT park on <90min jobs.
- Dump progress: 279/433 at last check, accelerating. Poll loop bg e42494. After DONE: `python3 oracle/tier1_compare.py $(ls oracle/goldens/corpus/*.txt | xargs -n1 basename | sed 's/.txt//')` — but only fixtures WITH /tmp/corpus_ops dumps compare; missing dumps = NO-OPS rows. Compare pass-count vs pre-change baseline (60 full-pass). Any fixture that was passing and now fails = regression to fix before multi-layer.
- Baseline-failing (0/30 expected, NOT regressions): db_health_tracker, data_viz_demo, ball_test, component_list_*, car_widgets_v01, coin verts (bone arc), component_stateful_vm_instance_2 (pre-existing crash), csvmi_*, viewmodel leftovers.

## UPDATE 17 (new residual assigned — coin bone13 VM-bind, AFTER sweep)
- t3n handoff: coin bone13 y(91) is VM-bound. F1/F2 proven: ref writes m_Y=-0.25 during advance(0) via DataBind/anim-track; -0.25 absent from file bytes = evaluated value. coin has 447x2 DataBindContext + DataConverter. Our boundStaticProp positional 446/447-adjacency walk doesn't reach bone objects; boneWorldMat uses static localMat.
- FALSIFIER to run first: confirm 446/447 DataBind targets obj24 prop91→-0.25. Then extend bound coverage to bone transform props — also fixes bone16 keyframed-scaleY f0 bug (t5n).
- Same VM-bind eval subsystem — mine. Queued AFTER corpus sweep certifies + PARITY.md + before/alongside multi-layer.

## UPDATE 18 (sweep results + regression certification in flight)
- tier1 sweep DONE: 406 fixtures compared, 129 full-pass, 191 all-zero, 333 ab-stream-equal lines. Baseline was 60 full-pass — 129 now (mechanism fixes gained more than risked; needs old-binary diff to certify zero regressions).
- Regression method: 66 all-zero fixtures WITH comparator/databind census hits re-dumped under /tmp/corpusdump_old (pre-61a298c: old 482 + autoplay-ON + auto-bind-ON) → /tmp/corpus_ops_old/. Any fixture passing old but failing new = MY regression. List: /tmp/regress_list.txt, dump bg.
- parity_baseline.json = clip-count baseline (different metric), NOT the pass list.
- After certify: PARITY.md update, then coin bone13 VM-bind falsifier (obj24 prop91→-0.25), then multi-layer car_widgets.

## UPDATE 19 (regression certification result)
- Old-binary (/tmp/corpusdump_old = pre-61a298c) re-dump of all 66 all-zero mechanism fixtures: tier1 ab-stream-equal=0 — EVERY one was already all-zero before my changes. ZERO regressions among mechanism-using failing fixtures. Certified.
- Full-pass count: 129 now vs 60 baseline (mechanism fixes gained; 8-fixture targeted set all 30/30).
- RESIDUAL (named, not hidden): 116 partial-pass fixtures with mechanism census hits were NOT old-dump-diffed — most are known-failing cluster/complex features, but a fixture that was full-pass→partial via autoplay/fail-closed can't be excluded without old dumps for all. Recommend follow-up old-dump sweep of the 116 if seat wants airtight certification.
- coin bone13 VM-bind falsifier QUEUED next (obj24 prop91→-0.25 check, then bone transform bound coverage).
