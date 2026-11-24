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

## UPDATE 20 (coin bone13 falsifier — partial)
- Property key map CONFIRMED: RootBone.y=91 (root_bone_base.hpp:18), TransformComponent.rotation=15, Node.x=13/y=14, scaleX=16/scaleY=17, Joystick.y=300.
- coin has EXACTLY 2 DataBindContexts: obj22 (propertyKey=15=rotation, srcPathIds{0,1}, converterId=0) and obj84 (propertyKey=300=Joystick.y, srcPathIds{0,0}, converterId=2). NEITHER binds bone y=91 directly.
- obj24 = RootBone (Bone.length=89, parent obj23 Node). bone13 = obj24 presumably.
- OPEN: -0.25 source not yet located — candidates: (a) anim-track keyframe on bone y=91 sampled at f0 (keyframe arc, not databind); (b) rotation bind obj22 feeding parent transform that composes into bone world-y; (c) a 446 bindable I haven't found (grep only showed 447s — bindables may be other type keys). Next: check coin's LinearAnimation keyframes targeting prop91, and whether obj22's rotation bind is on a bone ancestor.
- boundStaticProp 446/447-adjacency + boneWorldMat static localMat remain the suspected gaps per t5n.

## UPDATE 21 (coin bone13 = ANIM TRACK on skinned bone + FULL SKINNING SPEC)
- FALSIFIER RESOLVED: NOT a databind. LinearAnimation 'Vertical' (obj93) → KeyedObject objectId=16 → KeyedProperty prop91 (RootBone.y): keyframes f0=0.5, f60=-16. prop17 (scaleY): f0=1.0, f60=0.0922. boneId=16 in Tendons = the animated bone. -0.25 = ref bone world-y at advance(0) (keyed local + parent composition).
- ROOT GAP: our runtime has ZERO bone-skinning. Skin(43)/Tendon(44)/CubicWeight(46) props NAMED but never read — vertices emit REST pose. Affects bad_skin(39), bullet_man(147), coin(14), zombie_skins(121) CubicWeights — 4 fixtures.
- REF MATH (skin.cpp/vertex.cpp/weight.cpp/cubic_vertex.cpp):
  * Skin::deform → per-tendon boneTransform[i] = tendon->bone()->worldTransform() * tendon->inverseBind() (6 floats Mat2D); buffer[0]=identity.
  * tendon->bone() via Tendon.boneId(95); tendon->inverseBind() = Tendon props 96-101 (xx,yx,xy,yy,tx,ty).
  * Skin world = Skin(43) props 104-109 (xx,yy,tx,ty) + its own transform chain.
  * Vertex::deform: Weight::deform(bindPos, indices, weights, skinWorld, boneTransforms).
  * Weight::deform: 4 slots, byte i of values(u32,prop102)/weights & indices(u32,prop103); weight=byte/255, boneIdx=byte; sum boneTransform[boneIdx*6..+6]*w → blended Mat2D; result = blended × (skinWorld × bindPos).
  * CubicVertex: also deforms inPoint/outPoint via CubicWeight inValues(110)/inIndices(111)/outValues(112)/outIndices(113) + base values(102)/indices(103) for pos.
  * Vertex→Weight link: CubicWeight parent_obj = vertex object. Vertex→Skin: via PointsPath skin() (TBD resolution).
- bone worldTransform must be ANIMATED (localMatA path) — this is why prop91/17 keyframes matter.

## UPDATE 22 (skinning impl landed, debugging transform space)
- Implemented 2D bone skinning in index.kz (~150 lines after matMul): matInvert, boneWorldMat (localMatA up parent_obj chain, EXCLUDES artboard type-1 x/y=scene placement), slotToIndex (boneId/objectId==slot), skinBindMat (Skin props 104-109→Mat2 {p104,p106,p105,p107,p108,p109}), tendonInvBind (Tendon props 96-101 bind→matInvert; bind={p96,p98,p97,p99,p100,p101}), skinBoneTransforms ([identity]+per-tendon boneWorld×invBind), weightDeformPoint (4 slots, byte-packed values/indices u32, /255 weights), deformSkinnedVert (pos via 102/103, in via 110/111, out via 112/113), pathSkin (Skin type43 parent_obj==pathIdx).
- Hooked into collectShapePaths type-16 branch: pathSkin detect → deformSkinnedVert per vertex child, fallback fileVert.
- BUG FOUND+FIXED: boneWorldMat included artboard Node.x=2332/y=1047 → bt.tx=2316 explosion. Artboard transform is scene placement NOT applied to children world → excluded type-1 from chain. Rebuilding+retesting coin.
- coin still 0/30 pre-fix; skinning IS reached (4332 diff lines vs old). Other fileVert call sites (2409,5229,7744,8027) may need same treatment later.

## UPDATE 23 (skinning transforms sane, space mismatch remains)
- Artboard-exclusion FIX worked: bt now tx=-15.5 ty=-17.4/11.6 (was 2316). bone16 scaleY=0.546 (keyframed deform active). coin still 0/30 but verts now in plausible range.
- SPACE MISMATCH: golden verts centered ~(0,0) r~21; ours centered ~(46,56) r~45 — offset+~2x scale. Deformed pos = blended×(skinBind×bindPos) lands in bone-world space; pathSpaceMat(cm) then applies path→shape ancestors → DOUBLE-APPLIES shared ancestors (bones+path share shape→artboard chain). For skinned paths ref pathTransform=identity; need to determine correct residual transform (likely cm should be identity or shape-only, not full ancestor chain).
- NEXT: check ref mesh/points_path render — does shape worldTransform apply on top of deformed verts? Likely deformed verts are already in drawable space → skip cm or reduce to shape-local.

## UPDATE 24 (skinning ~90% — X exact, Y residual = bone scaleY/y keyframe bug)
- invPathWorld fix: deformed verts now path-local. X coords match golden EXACTLY (11.7559, 21.2859, 21.2860). Y close but compressed: golden y range -21.29..20.57 (~42), ours -11.73..20.68 (~32) — vertical scale too small.
- ROOT of Y residual = the predicted "bone16 keyframed-scaleY f0 bug": boneTransform yy=0.546 but prop17 scaleY keyframe f0=1.0 (f60=0.0922). Our keyframedValue(slot16,17,f0) likely returning wrong value OR bone's static scaleY composing wrong. prop91 y keyframe f0=0.5 also suspect.
- This IS the coin bone13 y(91) residual — skinning pipeline correct, animated bone props mis-sampled.
- NEXT: verify keyframedValue(16,17,0) and (16,91,0) return 1.0/0.5; check animOwnerOf scoping for bone slot16 (animation obj93 'Vertical' may not be the active owner at f0, or owner resolution picks wrong anim).

## UPDATE 25 (skinning X-exact; Y residual isolated to bone animated props)
- coin verts now path-local, X exact vs golden. Y compressed (range 32 vs 42). bt.yy=0.546 — need to determine if that's ancestor-scale (correct) or mis-sampled keyframed scaleY.
- OPEN: does hasKeyframed/keyframedValue resolve bone slot16 prop17/91? RIVE_TRACE_KFC grep empty — trace may key on different slot or animOwnerOf rejects 'Vertical' anim at f0. objectId=16==slot16 assumed; verify.
- bone obj27 RootBone props: length=32.78, y(91)=0.5 static shown but keyframed 0.5→-16.

## UPDATE 26 (GOLDEN STATIC — autoplay-off CORRECT; skinning must reproduce bind pose)
- VERIFIED: golden coin identical all 30 frames (V4=11.7559,-21.2859 every frame). 'Vertical' standalone LinearAnimation does NOT play in ref — SM has only Entry/Any/Exit states, no AnimationState. autoplay-off was RIGHT.
- dump.cpp harness: only sm->advanceAndApply + inst->advance — no standalone anim playback. Confirms.
- CONSEQUENCE: skinning at bind pose must reproduce bind verts EXACTLY (inverse-bind makes deform=identity). My Y-compression = transform composition bug, NOT animation. boneWorldMat static transform or invPathWorld wrong.
- bt.yy=0.546 at "bind" — boneWorld×invBind should be ~identity if bone at bind. 0.546≠1 → boneWorldMat includes wrong ancestors OR tendonInvBind bind matrix incomplete (tendon obj39 only authored tx/ty, xx/yy default 1 → invBind=pure translation, may not match bone's real bind world which has ancestor scale).
- DEBUG NEXT: compute boneWorldMat(obj27) static vs tendon bind — is boneWorld×invBind≈identity? If not, boneWorldMat ancestor chain wrong (which ancestors? obj23,21 nodes + ?). The -15.5 tx suggests partial cancellation.

## UPDATE 27 (bind-pose identity broken — keyframe sampling suspect)
- bone obj27 ancestors: obj23 Node(y=-0)→obj21 Node(x=46,y=45.4)→artboard(excl). No ancestor scale → boneWorld.yy should=bone's own scaleY. bt.yy=0.546 means bone scaleY evaluating to 0.546 at f0 (should be 1.0 static OR keyframe f0=1.0).
- HYPOTHESIS: keyframedValue(slot16,17,0) returns 0.546 not 1.0 — either keyframe track found but samples wrong (frame units/time), OR hasKeyframed true but owner-gate (kfOwnerOk) not applied in localMatA path so inactive-anim track still samples.
- localMatA uses hasKeyframed+keyframedValue directly — does keyframedValue internally check kfOwnerOk? If NOT, inactive animation keyframes leak into bone transform → deform≠bind.
- NEXT: probe keyframedValue(16,17,0)/(16,91,0); check if kfOwnerOk gates keyframedValue or only SM-condition paths.

## UPDATE 28 (0.546 = keyframe@frame30 midpoint — track IS live, frame/time wrong)
- bt.yy=0.546 decodes EXACTLY: scaleY keyframe f0=1.0,f60=0.0922, t=0.5→frame30. So keyframed track IS being sampled (kfOwnerOk passing → 'Vertical' considered active during deform) AND frame≈30 not 0.
- Two bugs possible: (a) 'Vertical' wrongly active (SM winners=[] said none — but deform-time g_activeAnim may differ), (b) frame/time unit mismatch — keyframes f0/f60 sampled at wrong t.
- hasKeyframed(3337)+keyframedValue(3577) both gate kfOwnerOk. If owner gate passes, 'Vertical' is in active set during boneWorldMat.
- NEXT: trace g_activeAnim/g_activeAnims + keyframedValue(16,17,frame) at deform time; check frame units (keyframe frames 0/60 vs our frame 0-29 or seconds).

## UPDATE 29 (skinning ~99% — residual = bone13(slot24) y=-0.25, uniform ~0.116 Y offset)
- FIXED joystick scrub bug: computeScrubOverrides used keyframedValue(300/299) returning 0 for untracked props → axis=0 → scrubT=30 → scaleY 0.546. Now propFAnim reads authored prop300=-1 → scrubT=0 → bind pose. kv17=1.0 correct.
- Verts now near-exact: first curve IDENTICAL to golden. Remaining: uniform ~0.116 Y offset (ours -0.3199 vs golden -0.4363; 11.436 vs 11.320; 20.683 vs 20.566).
- Residual = bone13 (slot13, obj24) y=-0.25 per fleet-board — SECOND skinned bone (boneId=13→obj24). Both bones deform verts via separate tendons/weights. Our bone13 transform slightly off.
- obj24 RootBone: only Bone.length=32.78 authored (props=2: parentId,length) — NO y/rot/scale props → all defaults. y(91) absent→0. Ref writes -0.25 via DataBind/track.
- obj22 DataBindContext binds propKey=15(rotation) sourcePath{0,1} converter0 — rotation bind, but fleet says it produces y=-0.25 on bone13? OR separate mechanism.
- NEXT: trace slot13 boneWorldMat/localMatA — what does prop91/15 evaluate to; is there a keyframe or bind producing -0.25.

## UPDATE 30 (coin residual = bone13 CONSTRAINT-driven transform, not databind)
- bone13=obj24 RootBone(slot13): NO transform props (all defaults). Driven by CONSTRAINTS: obj25 TranslationConstraint(strength=-0.5, targetId=16=bone16) + obj26 ScaleConstraint. These compute bone13 world from bone16 → produces y=-0.25.
- Our boneWorldMat uses localMatA (static+keyframe only) — NO constraint eval → bone13=identity → ~0.116 uniform Y offset in verts.
- constrainedWorld() exists (handles TransformConstraint83+FollowPath165) but NOT TranslationConstraint87/ScaleConstraint88, and boneWorldMat doesn't call it anyway.
- TranslationConstraint math (ref translation_constraint.cpp): translationB from targetWorld.translation, copy/offset/destSpace/minmax branches, strength blend. Complex (~100 lines) + ScaleConstraint similar.
- STATUS: skinning pipeline CORRECT (X exact, verts near-golden). Remaining coin gap = bone constraint eval — separate subsystem, deferred as named residual. Joystick scrub fix (propFAnim) is a real correctness win.
- NEXT: verify skinning helps bad_skin/bullet_man/zombie_skins + no regression on 8 mechanism fixtures → commit → report. Bone TranslationConstraint/ScaleConstraint = follow-up arc.

## UPDATE 31 (multi-layer verified structurally; car_widgets dump impractical)
- Multi-layer SM mechanism CONFIRMED in code: smActiveAnimIdx collects ONE winner PER StateMachineLayer base (resolvedBases dedupe, trans.base=layer idx) → g_smAnimList → g_activeAnims → all play simultaneously, topmost layer wins shared props (keyframedValueT winOwnKF). Pass1=EntryState-owned transitions, Pass2=first-passing-per-layer fallback.
- car_widgets_v01: 4 artboards (Main_Artboard:90, TIRE PRESSURE:1259, COMPASS:6171, G_Meter:10881), ~22k objects, VM-bound (ViewModelComponent G_Meter/TIRE PSI/COMPASS). SM has MANY layers (1253,6099,6117,6135+) each with AnimationStates→animationIds. "Level"/"Angle" = widget animations needing simultaneous play.
- BLOCKER: full 30-frame dump impractical — Main_Artboard frame0 alone >8min CPU (pre-existing slowness, documented "car_widgets 60s/probe before layout cache"; 22k objects × SM/VM/path eval). NOT caused by skinning (car_widgets has 0 Skin/Tendon/CubicWeight). Killed stale 181-min + 12-min dumps.
- PERF GUARD added: Riv.has_skin flag (computed once at load) → pathSkin early-returns on no-skin files, removing my O(paths×objects) scan regression on car_widgets-scale fixtures.
- NEED: faster oracle path for car_widgets (reduced frames, or SM-resolution-only probe) OR accept structural verification + ledger as residual.

## UPDATE 32 (smprobe = faster oracle; car_widgets resolves only 1 winner, 3 empty)
- BUILT smprobe (pub proc + smprobe.k): runs smActiveAnimIdx+syncActiveAnims per artboard/frame, SKIPS collectArtboardOps emit. car_widgets completes in SECONDS vs >8min/frame full dump — emit was the bottleneck, SM eval is fast.
- RESULT car_widgets_v01: ab90 Main_Artboard winners=[1251]='Timeline 1' (single); ab1259 TIRE/ab6171 COMPASS/ab10881 G_Meter winners=[] ALL FRAMES. Only ONE winner total, no multi-layer simultaneous anims.
- IMPLICATION: multi-layer winner-COLLECTION works (g_smAnimList per-layer), but car_widgets' widget artboards resolve ZERO — their SM transitions/conditions (VM-bound: G_Meter/TIRE PSI/COMPASS ViewModelComponents) fail → no AnimationState entered → no anim. Divergence is in SM CONDITION/VM-BINDING eval, not winner mechanics. "Level"/"Angle" not found as LinearAnimation names — likely NestedAnimation or widget-internal anims gated by VM conditions.
- NEXT: trace WHY widget artboards resolve empty — RIVE_TRACE_TRANS/COND on ab1259/6171/10881 to see failing transition conditions (VM binds unbound → fail-closed per native, OR conditions evaluating wrong).

## UPDATE 33 (EXACT failing condition named: findVmInstance vmId=3 -> null)
- RIVE_TRACE_TRANS/COND on car_widgets widget artboards: EVERY transition fails identically.
- Pattern: `vmval-fail tgt=<obj> pk=636 vmId=3 stage=findinst` then `cond482 ab=1259 obj=<cond> op=4|5 left=true right=false`.
- MECHANISM: 482 conditions compare left(component value=true) vs right(VM value). Right operand = smCondVmScalar -> boundStaticProp ok? no -> findVmInstance(r, vmId=3, wantOrd) returns NULL -> right=false -> op fails -> transition blocked -> no AnimationState -> winners=[].
- vmId=3 = the widget artboard's ViewModelInstance (G_Meter/TIRE PSI/COMPASS are VM-bound ViewModelComponents). findVmInstance can't locate it — either instance not created for these artboards, or vmId→instance index mapping wrong, or artboard-scope isolation.
- This is the "unbound-VM/comparator edge" cluster — but car_widgets IS VM-bound so instance SHOULD resolve. NOT a legit fail-closed (that'd be unbound fixtures); it's a VM-instance-resolution gap.
- propKey=636 = VM property being compared. op=4/5 = comparator ops (likely !=/== variants).
- NEXT: inspect findVmInstance + how ViewModelInstances are instantiated per artboard for car_widgets — does ab1259/6171/10881 get a VM instance bound? vmId=3 resolution path.

## UPDATE 34 (RESOLVED: id-mapping works; gap = mounted-artboard VM auto-bind)
- type-437 ViewModelInstances in car_widgets: obj62 vmId=1, obj69 vmId=2, obj78 vmId=3, obj87 vmId=4 — ALL parent=-1 top-level. vmId=3 EXISTS (obj78) → findVmInstance(3,0) WOULD return it. ID-MAPPING IS NOT THE GAP.
- NestedArtboards obj1086/1088/1090 (parent_obj=1085) carry artboardId=3/2/1 → mount the widget artboards. Widget artboards have ViewModelComponents.
- smCondVmScalar resolution (2078-2094): resolved stays -1 unless g_rowInstOrd OR r.vm_bound set for that vmId → falls to stage=findinst fail-closed. findVmInstanceLocal's mount-scoping + file-ord0 fallback is DISABLED here (comment 2088: unbound oracle semantics).
- ROOT CAUSE: for car_widgets widget artboards mounted via NestedArtboard, ref AUTO-BINDS the mounted artboard's ViewModelInstance (viewModelId match) to that artboard's VM scope. Our harness sets no row-bind/vm.bind for nested mounts → conditions fail closed → winners=[]. It's a MOUNT-SCOPE AUTO-BIND gap, NOT id-mapping, NOT legit unbound-fail-closed (file HAS the instances + mounts).
- FIX DIRECTION: when evaluating SM conditions for an artboard reached via NestedArtboard mount, auto-resolve ViewModelInstance by viewModelId through findVmInstanceLocal mount-parentage (infra exists: mountVmInstance/vmInstanceOrdinal/vmValueInScope). Needs the mounted-artboard→instance binding wired into the SM eval scope.

## UPDATE 35 (nested-mount VM auto-bind LANDED — car_widgets multi-layer resolves)
- ROOT CAUSE of findinst fail: ref StateMachineInstance::completeViewModelInstances auto-binds file's default ViewModelInstance for artboard.viewModelId — BUT only meaningfully for MOUNTED artboards (NestedArtboard drives bindViewModelInstances). Standalone viewModelId artboards with NO mount keep unbound fail-closed.
- DISCRIMINATOR (empirical): car_widgets has 3 NestedArtboard mounts targeting widget artboards (artboardId ordinals 1,2,3 = TIRE/COMPASS/G_Meter); custom_property_enum + viewmodel_based_condition have ZERO mounts. First attempt (gate=viewModelId only) BROKE both (0/30) — resolved instances golden expects unbound.
- FIX: artboardIsMountTarget(r,abIdx) — artboard ordinal ∈ {NestedArtboard(92)/mount(451/452).artboardId(197)}. Auto-bind fires only when artboard has viewModelId(583) AND is a mount target → findVmInstanceLocal(vmId,abIdx).
- RESULT smprobe car_widgets: ab1259 TIRE winners=[6031 5976 5820 5774] (4 anims, multi-layer!), ab6171 COMPASS=[10756], ab10881 G_Meter=[11914 11907] (2 anims), ab90 Main=[1251]. Was all winners=[] before.
- GATE VERIFIED: custom_property_enum 30/30, viewmodel_based_condition 30/30 restored; component_based_conditions/state_machine_triggers/data_bind_artboard_input/scripted_transition_condition/transition_self_comparator_test/component_stateful_vm_instance ALL 30/30 zero regression; coin unchanged (0/30, bone13-constraint residual, not a mount target).
- Level+Angle multi-layer CONFIRMED resolving — widget artboards now return multiple simultaneous winners.

## UPDATE 36 (static preamble emission landed — corpusdump now emits '--- static ---' pass)
- corpusdump emits `=== ab N static ===` block per artboard BEFORE frames, via collectOps(r,abIdx,-1) = static/bind pose path (localMat/vertPos static). Mirrors ref dump.cpp pass1 (inst->advance(0.0f);draw -> '--- static t=0 ---').
- tier1_compare parse_ops updated: recognizes `=== ab N static ===`, captures under (ab,'static') key — CANNOT bleed into previous artboard's last frame (was a real corruption risk), and isn't compared to golden frame sections -> zero tier1 verdict change.
- VERIFIED: coin/cbc/vmbc/cpe all correct post-change (cbc/vmbc/cpe 30/30, coin 0/30 bone13 residual unchanged). Static block emits real ops (coin 141 OP lines).
- CAVEAT: frame=-1 = bind pose; ref advance(0)=SM-entry+anims@t0. For SM-animated fixtures static pose may differ from ref's exact advance(0) — named residual if count doesn't balance. car_widgets full-dump count-confirm impractical (22k objs) but mechanism + zero-regression verified.

## UPDATE 37 (rive-bone-constraint-eval LANDED — TranslationConstraint87/ScaleConstraint88)
- Implemented both in constrainedWorld per translation_constraint.cpp/scale_constraint.cpp. Both extend TransformComponentConstraintY -> share keys 172-195 (strength/tgtId/spaces/copyFactor/doesCopy/offset/minMax/min/max). Defaults: doesCopy=doesCopyY=true, copyFactor=copyFactorY=1, offset=false, all spaces=world(0), min/max=false.
- hasConstraintChild now matches 87/88; boneWorldMat routes through constrainedWorld when a bone has constraint children (bone=TransformComponent). Target world = worldNoConstraints (pre-constraint; bone16 unconstrained in coin).
- VERIFIED FIRES: RIVE_TRACE_CON coin -> node24(bone13) ty87 tgt27(bone16) str=-0.5 world y 45.398->45.148 = EXACTLY the -0.25 t5n documented. ty88 str=1.0 scale-copy applies after.
- GATE: mechanism fixtures 30/30 zero regression (cbc/vmbc/cpe/stmt). Coin verts that align = BYTE-EXACT (draw0 n=8 delta=0.0000, draw7 n=6 delta=0.0000).
- REMAINING coin residual RE-ISOLATED: NOT constraint. Skinned path STRUCTURE diverges — golden draw1 = TWO contours [0,1,1,1,5 triangle]+[0,4x6,5 cubic], ours emits only the cubic contour (missing the triangular subpath). 6/8 draws struct-mismatch (verb counts), 2/8 byte-exact. This is a skinning path-tessellation/multi-contour emit gap, separate mechanism -> ledger as new residual.

## UPDATE 38 (rive-skin-path-contours — stage isolated, fix not landed)
- FALSIFIER target: coin draw1 golden=[0,1,1,1,5 tri]+[0,4x6,5 cubic] (13 verbs), ours=[0,4x6,5] only (8 verbs). Missing = triangular subpath.
- STAGE ISOLATED to path->verb emission, NOT deform: collectShapePaths(type16) collects ALL isVertexType children -> PVs (deformSkinnedVert OR fileVert fallback, line 1730-1737 — verts NOT dropped at collection). buildPath(verts) treats the PV list as ONE contour: single verb-0 moveTo at start, linear segment walk, NO contour-boundary detection.
- coin structure: multiple PointsPath(16) each own Skin(43); verts = CubicDetachedVertex(6)+StraightVertex(5)+CubicWeight(46). Golden draw1's two contours likely = vertices the emitter must split into 2 moveTo runs but buildPath merges into one OR a second PointsPath's verts never reach the shared pathVs.
- NEXT falsifier: dump the PV list for coin's skinned path — count verts & check for a contour boundary marker (StraightVertex run vs CubicDetachedVertex run, or a second PointsPath sibling). If PVs contain both contours' verts -> fix = contour-split in buildPath (emit verb-0 at boundary). If triangle verts absent -> fix upstream in collectShapePaths child iteration.

## UPDATE 39 (rive-skin-path-contours — structure mapped, emit-stage next)
- DECISIVE STRUCTURE: coin triangle = obj11 Shape(parent_obj=10) -> obj12 PointsPath -> StraightVertex x4 (obj13-16), UNSKINNED (no Skin child). Skinned cubics = obj28 Shape->obj29 PointsPath (Skin38) and obj43 Shape->obj44 PointsPath (Skin53), CubicDetachedVertex+CubicWeight. obj61 another skinned path.
- So triangle and cubic are SEPARATE Shape drawables, not contours of one path. Golden draw1 verb-stream [0,1,1,1,5 tri]+[0,4x6,5 cubic] inside ONE draw event means ref's RecordingRenderer concatenates a drawable's sub-paths OR the shapes nest under a shared fill — OR my draw-index pairing conflated adjacent drawPaths.
- EMIT-STAGE HYPOTHESIS (next probe): our op stream likely emits the triangle drawable as its OWN drawPath at a different index (draw-order/parent transform differs) OR drops it via collapse/opacity. Falsifier: grep /tmp/corpus_ops/coin.txt for the triangle's StraightVertex coords (~-21.28,-21.28 region) to see if it emits at all and under which ab/fr/draw index vs golden's draw1.
- NOT a deform bug: deformSkinnedVert/fileVert never drop verts; buildPath is single-contour-per-call but each PointsPath gets own call. The gap is drawable-level emit/ordering, not contour splitting inside buildPath.

## UPDATE 40 (rive-skin-path-contours — obj11 death localized to emit/clip chain)
- CONFIRMED via coord-grep: quad verts (StraightVertex obj13-16, x=+-26.88,y=-30..+12) are ABSENT from /tmp/corpus_ops/coin.txt fr0 — only circle verts (+-21.28) emit. obj11 drawable dies upstream of path emission (fleet-board branch 2 confirmed).
- RULED OUT: opacity (obj11 k18=0.8 not 0), collapse (coin has NO Solo(147)/ScriptedTransition(110) objects), pathFlags-hidden (obj12 has only parentId+isClosed, no prop128), vertex-drop (StraightVertex are isVertexType, fileVert emits them).
- REMAINING CANDIDATES for obj11 death: (a) LinearGradient fill resolution fails -> drawable skipped; (b) ClippingShape obj20(sourceId=32) clips obj11's subtree and our clip path drops the whole drawable where ref emits it clipped; (c) obj11 under Artboard(10) directly vs skinned shapes under obj21(Node) — a parent-type emit gate. NEXT: check if obj11's Shape reaches the drawable-emit loop (trace shape emit for slot1) and whether clip/collapse ancestor-walk kills it; read ref drawable.cpp for the same-Shape multi-path->single-drawPath concat rule (fillRule=2 evenOdd) that parity ALSO needs.

## UPDATE 41 (rive-skin-path-contours — RE-ATTRIBUTED + mechanism narrowed)
- FLEET CORRECTION: obj11 sparkle (obj12 StraightVertex x4, +-26.88) IS emitted byte-identical every frame — NOT dropped. My earlier coord-grep missed it (searched wrong band). obj11 ALIVE.
- REAL GAP = evenOdd quad contours: golden drawPaths with fillRule=2(evenOdd) emit TWO contours — a 4-lineTo quad (rounded-square at coin bounds) + the cubic circle. fillRule=0(winding) drawPaths emit circle only. Mapping: ffffec8->obj60/obj61, ffffba00+fffffd89->obj43/obj44, ffd42900->obj28/obj29. The byte-exact draws (draw0/draw7) are the fillRule=0 circle-only fills.
- OBJECT CENSUS EXHAUSTIVE: 4 Shapes(11,28,43,60), 4 PointsPath(12,29,44,61), 18 verts total = 4 StraightVertex(sparkle obj12) + 14 CubicDetachedVertex(4+4+6 across obj29/44/61). Each skinned Shape has EXACTLY 1 PointsPath + N fills. NO second path, NO extra verts.
- CONCLUSION: the quad (4 lineTo, NO file-vertex source, cubic verts can't emit lineTo) is SYNTHESIZED geometry. ref Path::buildPath=single-contour/path; Shape PathComposer composes m_Paths (all shape->paths()). For 2 contours the Shape needs 2 paths — we have 1. => either (a) decoder misses a 2nd path child, or (b) skinned path emits compound contour (bind+deformed / mesh boundary). NEXT falsifier: dump ref's actual path->paths() count for obj60-equiv OR check if skinned render emits bind contour alongside deformed. Our emit correctly produces the circle contour (matches golden's circle coords); only the synthesized quad is absent.

## UPDATE 42 (rive-skin-path-contours — MECHANISM FOUND: Feather innerPath)
- ROOT CAUSE = inner Feather, NOT a missing path. feather.cpp:85 rebuildInnerPath: m_innerPath.addRect(path->rawPath()->bounds().pad(strength*1.5)) THEN m_innerPath.addPathBackwards(*path->rawPath(), &innerOffsetTransform). => innerPath = bounds-RECT contour + REVERSED-offset path contour = the golden quad+circle 2-contour drawPath EXACTLY.
- addRect(bounds) = the 4-lineTo quad. bounds = path LOCAL AABB padded by strength*1.5. Verified: ffffec8 feather strength=0 -> quad=+-21.28 (unpadded circle bounds); ffffba00 strength=1 -> pad1.5 -> +-22.79 (audit's '+-1.5 outside'). Per-shape, only on inner feathers.
- innerOffset=(offsetX,offsetY) applied via fromTranslation to the REVERSED path only (not rect); if space==world(offsetInArtboard) offset transformed by inverse shapeWorldTransform. Feathers inner=true on fills obj87/89/90/92 (the evenOdd skinned fills); fillRule=0 fills have NO feather -> circle-only. PERFECT correlation.
- Feather prop keys: space=748, strength=749, offsetX=750, offsetY=751, inner=752. Coin feathers: obj42->obj87(str6,offY1), obj57->obj89(str1,offY2), obj59->obj90(str0,offY2), obj81->obj92(str0,offY2). offsetX/space default (0/world?).
- isInner()=inner() && parent()->is<Fill>(). draw(): if feather->isInner -> clipPath(shapePath) then pathToDraw=feather->innerPath() -> draws innerPath as the fill.
- IMPLEMENT: at fill-drawPath emit, if fill has inner feather -> emit innerPath = rect(bounds.pad(str*1.5)) + reversedPath(offset(innerOffset)) instead of plain path. Need: path local AABB, pad, addRect verbs, addPathBackwards (reverse contour + translate).

## UPDATE 43 (rive-skin-path-contours — IMPLEMENTATION SITE + PLAN)
- Emit site: collectArtboardOps fill loop ~line 9509-9570. featherInner already detected (type533 parent=fill, prop752). Currently emits clipPath(original path) correctly BUT draws useVerbs/usePts (ORIGINAL path) as fill — WRONG. Ref draws feather->innerPath() instead.
- FIX: when featherInner, replace the drawPath's verbs/pts (line 9535-9548 emit) with innerPath = addRect(bounds.pad(str*1.5)) + addPathBackwards(path, innerOffsetTransform). Keep the clip section (9517-9532) as-is.
- innerPath build (path-LOCAL space, same space as usePts before w/fw transform):
  a) bounds = AABB of usePts (path-local pts); pad by feather.strength(749)*1.5 on all sides.
  b) addRect(bounds): rect contour move(minX,minY) line(maxX,minY) line(maxX,maxY) line(minX,maxY) close — matches golden quad order TL->TR->BR->BL.
  c) addPathBackwards(path, innerOffsetTransform): REVERSED path contour translated by innerOffset=(offsetX750,offsetY751); if feather.space(748)==world, innerOffset = transformDir(offset, inverse(shapeWorldTransform)). innerOffsetTransform=fromTranslation(innerOffset) applied to path pts.
- Reversal: need reversed contour in (verbs,pts) or rebuild from reversed PV list. usePts is buildPath output (cubic ctrl pts). Reversing cubic contour: reverse vertex order + swap each cubic's in/out ctrl pts. Cleanest = collect PV list for the path, reverse+swap in_p/out_p, re-run buildPath, then prepend rect verbs. PVs available upstream in collectShapePaths (pathVs) — may need to thread through or recompute.
- Feather defaults: offsetX=0, space=0(TransformSpace local? verify enum: world likely=1). Coin feathers all inner=true; strength/offsetY vary.
- VERIFY: coin evenOdd drawPaths get quad+circle (verbs 11-13), fillRule=0 stay circle-only; mechanism fixtures 30/30.

## UPDATE 44 (rive-skin-path-contours — inner-Feather innerPath LANDED, verified)
- IMPLEMENTED buildFeatherInnerPath (rive/index.kz ~2474) + emit swap (~9624): when a Fill has inner Feather(533), drawPath emits innerPath = addRect(bounds.pad(strength*1.5)) + addPathBackwards(path, innerOffset) instead of plain path. Captured featherObj for props 748/749/750/751. spaceIsWorld->transformDir by matInverse(w).
- VERIFIED frame0 all 8 drawPaths: verb counts match golden EXACTLY [8,13,6,11,11,6,11,6] AND colors. All 4 evenOdd feathered draws (ffffec8/ffffba00/fffffd89/ffd42900) coordok=True BYTE-EXACT vs golden — rect quad + reversed-offset circle identical. FALSIFIER (verb-count parity) MET for the feather mechanism.
- REMAINING coin residual (SEPARATE, pre-existing, NOT feather): fillRule=0 non-feathered fills ffff8f00(obj43/obj44)+fff6000(obj28/obj29) emit 7 verbs vs golden 6 — skinned 4-cubic circle produces an extra segment. New named residual: skinned-circle verb-count (obj29/44 emit move+?cubic+close=7 vs golden move+4cubic+close=6). Coin still 0/30 on this + possibly later frames.

## UPDATE 45 (rive-skinned-circle-verbcount — ROOT CAUSE NAMED)
- ffff8f00/fff6000 drawPath verb seq = [0,0,4,4,4,4,5] vs golden [0,4,4,4,4,5]. The extra verb is a SPURIOUS moveTo(0,0,0,0,0,0) prepended before the real path's move — NOT an extra cubic. 4-vert skinned circle geometry is CORRECT (4 cubics match golden coords).
- The stray k=1(0,0) sits between prior drawPath's k=7-restore and this path's k=0-start -> our_events counts it into the draw's verts -> 7 not 6. Source: likely an empty/degenerate contour (a shape child contributing cpvs that buildPath emits a lone move for) OR a clip-path move leaking across the k=9/k=10 boundary. NOT a skinning deform bug — the 4 cubics are byte-correct.
- NEXT: find which child/contour emits the lone moveTo(0,0) — check if obj43/obj28 has a sibling path child producing an empty contour, or if the ClippingShape clip path's trailing move isn't flushed before the drawPath.

## UPDATE 46 — COMPARATOR BUG FOUND + COIN 30/30 FULL PARITY (610994e + oracle fix)
- t3n audit was RIGHT: emit was clean; the phantom moveTo was born in tier1_compare reconstruction. TWO oracle bugs in our_events:
  1. k=int(o[5]) read only FIRST digit -> OP k=10 (clippop/feather-restore) mis-parsed as k=1 (moveTo) -> phantom moveTo(0,0) injected into NEXT drawPath's verb list. Fix: opk() parses full int after 'k='.
  2. k==10 emitted a 'clippop' event golden's model lacks -> +5 extra events broke sequence equality. Fix: k==10 now just pend=[] (no event).
- RESULT: coin [Coin] 30/30, ab-stream-equal=1 — FULL FIXTURE PARITY. The inner-feather innerPath (610994e) + comparator fix together close coin completely.
- CORPUS SWEEP (existing 433 dumps, mostly STALE pre-emit-change): ab-stream-equal 333->338 (+5) purely from comparator fix recovering false-negatives. Emit unchanged for stale dumps so zero emit regression possible; fix only removes phantom verbs/events.
- CAVEAT: 433 dumps are stale (pre skinning/constraint/feather/SM changes). True combined effect needs fresh corpus re-dump.

## UPDATE 47 — FRESH 433-FIXTURE CORPUS RE-DUMP + TIER1 SWEEP (arc close)
- Re-dumped all 433 fixtures against current emit (post skinning/constraints/feather-innerPath/SM/static-preamble) -> /tmp/corpus_ops_fresh/. 12 timeouts (known-slow: car_widgets_v01, db_health_tracker, hunter_x_demo, death_knight, bullet_man, bad_skin, bidirectional_binding_source, echo_show_demo, feather_render_test, inventory_demo_test_v2, joel_signed, joel_v3) — all already-failing, partial dumps.
- tier1_compare gained OPS_DIR env (reads /tmp/corpus_ops_fresh vs /tmp/corpus_ops).
- RESULTS: fresh emit+fixed oracle = 341 ab-stream-equal (406 comparable); stale emit+fixed oracle = 338. Emit delta +3.
- IMPROVED full-pass: scale_constraint 30/30, translation_constraint 30/30 (constraint-eval 87/88 win). coin 30/30 (masked in delta — its stale baseline was contaminated by my earlier fresh dump; TRUE stale coin was 0/30 -> genuine +1). data_viz_demo 0/240 -> 30/240 frames (+30, partial).
- REGRESSED: ZERO. No fixture went stale-pass -> fresh-fail.
- vs pre-arc baseline (~221 ab-stream at 2f8dc76): campaign moved 221 -> 341 (+120 ab-stream-equal) across the whole arc.

## UPDATE 48 — slow-dump profiling (car_widgets_v01) + partial fix
- PROFILED: ~60s+/frame (1 frame-marker in 60s). sample(): collectOps->collectArtboardOps->emitNestedMountOps->collectArtboardOps (nested-artboard recursion) -> collectShapePaths->synthParametric->propFAnim->boundStaticProp.
- FIXED boundStaticProp: it rescanned ALL objects per call for 446/447 DataBind adjacency, invoked per-vertex via propFAnim. Added bindListFor() — indexes 447->bound-target pairs ONCE per Riv (static file property), boundStaticProp now iterates only the few binds. Byte-identical on coin (diff-verified). Helps bind-heavy fixtures; did NOT move car_widgets (few databinds there).
- NAMED remaining hotspot: per-shape/per-paint `for r.objects ... parent_obj==X` child scans = O(drawables x objects) per frame, amplified by emitNestedMountOps->collectArtboardOps recursion (each mounted artboard re-scans all 22k objects). ~30 scan sites in collectArtboardOps (lines ~8960-9700). FIX = childrenOf parent->children adjacency index (built+reverted as dead code this session — needs focused ~30-site refactor, verify byte-identical).
- FALSIFIER not met: car_widgets still times out. Partial verified fix only.

## UPDATE 49 — childrenOf refactor IN PROGRESS (commissioned, mid-flight)
- childrenOf(r,parent)->[]const u32 RE-ADDED at ~1990 (compiles). Returns child indices in OBJECT ORDER = same as the `for r.objects |*c,ci| if c.parent_obj==X continue` scan order. Built once per Riv (keyed on objects.ptr^len<<20), cached in g_children.
- CONVERSION PATTERN for each site:
    OLD: for (r.objects,0..) |*c, ci| { if (c.parent_obj != @as(i64,@intCast(P))) continue; BODY(c,ci) }
    NEW: for (childrenOf(r, @intCast(P))) |ci32| { const ci: usize = ci32; const c = &r.objects[ci]; BODY(c,ci) }
  Variants: some loops use |*cc2,ci2|, |*gc,gi2|, |*sc2,si3|, no-index |*g|, |*f|. Preserve the index var name+type the body uses. childrenOf arg = the parent index expression (si/pi/ci2/fi/lci/abIdx etc.) as i64.
- SITES to convert (parent_obj== filters inside collectArtboardOps ~8960-9710, line numbers PRE-edit drift +~40): 8968(abIdx children),9035,9088(lci),9317(si shape paths->collectShapePaths),9327,9335,9342(nested ci2),9343(ClippingShape type42 scan is type-filter NOT parent — SKIP or per-type list),9362/9386/9397(paints so2/sc),9453(gv verts parent==sci),9488(si),9504/9512/9575/9602/9625/9693(pi paints: gradients g, trim tp, feathers f). ALSO emitNestedMountOps recursion path shares collectArtboardOps so fixing here covers it.
- CAUTION: scans filtering ONLY type_key (no parent_obj) can't use childrenOf — leave or build per-type list. Scans iterating ALL objects for a purpose (not child-lookup) leave alone.
- VERIFY: build -> diff coin vs /tmp/corpus_ops_fresh/coin.txt byte-identical -> spot-check a mechanism fixture -> re-time car_widgets (was ~60s/frame, 1 marker/60s).
- boundStaticProp fix already committed 1e9e5c9.

## UPDATE 50 — childrenOf + hasKeyframed perf refactor (mid-flight, uncommitted)
- LANDED childrenOf(r,parent)->[]const u32 (two-pass count+fill adjacency, ~1990). Converted ~12 parent_obj scan sites: collectDraws paint (8248), artboard paints (9006), shape path children->collectShapePaths (9357), fill/stroke paint loop x2 via replace_all (9528 + collectDraws), SolidColor+gradient O(n^2) nested (9544->9546 childrenOf rewrite — was for-g{for-gg} = O(n^2) per paint!), hasGradChild x4 (4877/5703/8285/9613), trim-path tp (9643), featherInner f (9667), feather-offset f (9736). f32 loop-var renamed fe32 (primitive shadow).
- boundStaticProp bindListFor index committed earlier (1e9e5c9).
- NEW: kfPairsFor (3516-3546) — AutoHashMap(KfKey{slot,key},u8) superset of (slot,propKey) having ANY prop53 track; hasKeyframed early-returns false if pair absent. g_kfPairs non-optional + g_kfPairsBuilt flag (optional-unwrap & returned value-type error fixed).
- VERIFY: coin BYTE-IDENTICAL after all conversions (diff vs /tmp/corpus_ops_fresh/coin.txt).
- CAR_WIDGETS timing: 1 marker/60s (pre) -> 2 (childrenOf) -> 5/90s (hasKeyframed index). Still ~18s/frame, 124 frames needed -> still times out.
- NEXT HOTSPOT (sample): propByKey(209) + hasKeyframed(202) + animOwnerOf(74) + isKfClusterObj(70). hasKeyframed STILL scans O(objects) for ACTUALLY-keyframed props (car_widgets is highly animated -> early-false rarely hits). NEXT FIX: extend kfPairsFor to store (slot,propKey)->[(trackIdx,groupHeaderIdx)] so hasKeyframed checks only candidate tracks (kfOwnerOk+scope on headerIdx) instead of full scan. Track groupHeaderIdx = index of the prop51 object that set curSlot. prop51->curSlot+continue; prop53->record(curSlot,key)->(i,curHeaderIdx). Then hasKeyframed iterates candidates, any kfOwnerOk(headerIdx)&&scope-match -> true. Same for hasKeyframedScoped(3554+) + keyframedValue(3902+) which have parallel scans.

## UPDATE 51 — hasKeyframed FULL track-index landed (uncommitted, coin-verified)
- Replaced kfPairsFor presence-set with AutoHashMap(KfKey{slot,key}, ArrayList(i64)) storing group-HEADER indices (the prop51 object index = original curObjIdx) per (slot,key) track. hasKeyframed now iterates only candidate headers -> kfOwnerOk+animOwnerOf+animArtboard scope check, O(tracks) not O(objects). Semantics preserved: curSlot/curHeader track most-recent prop51 exactly like inGroup/curObjIdx; prop51->continue skips prop53; candidates appended in object order (any-match->true = original first-match boolean).
- Type fixes: kfOwnerOk takes i64(hdr direct), animOwnerOf usize(@intCast hdr), animArtboard usize(@as(usize,@intCast kfOwn0)).
- VERIFY: build clean, coin BYTE-IDENTICAL. Committed checkpoint d32272e (childrenOf+early-false) BEFORE this; track-index is the uncommitted delta on top.
- CAR_WIDGETS: 7 markers/90s (1->2->5->7). Still ~13s/frame -> times out. Next hotspot likely keyframedValue/hasKeyframedScoped parallel scans + propFAnim/animOwnerOf — profile next.

## UPDATE 52 — hasKeyframedScoped converted to track-index (coin-verified, uncommitted)
- hasKeyframedScoped (3580) shared the prop51/prop53 O(objects) group-walk but checks owner==active OR owner in g_smAnimList (scoped SM winners) instead of kfOwnerOk+g_kfScopeAb. Rewrote its scan to iterate kfPairsFor(r).get(slot,key) candidate headers -> animOwnerOf(hdr) -> same ok-check. The `active` smActiveAnimIdx eval stays (computed once/call, frame-dependent). Coin BYTE-IDENTICAL.
- REMAINING parallel scan: keyframedValue (~3902) — same group-walk returning the actual f32 value (needs track's keyframe data, not just header). Check if it scans O(objects); if so it needs a richer index (slot,key)->track objects w/ keyframe values, OR early-exit via kfPairsFor presence first.
- propFAnim/animOwnerOf/isKfClusterObj: animOwnerOf/isKfClusterObj are per-object helpers (O(1)-ish), propFAnim calls hasKeyframed(now indexed)+boundStaticProp(indexed)+propF — likely fine now.

## UPDATE 53 — keyframedValueT is the remaining complex scan (analysis, not yet converted)
- keyframedValueT (3750) scans O(objects) collecting ALL (f,v,own) keyframe triples for (slot,key): tracks curSlot(prop51)/curKey(prop53)/curObjIdx(prop51-idx) triple; per matching keyframe obj (prop67=time,prop70=value) calls boundKfValue(ANOTHER O(objects) 446/447 scan)+animOwnerOf+animFps, then interpolates + multi-layer winner filter. HARDER to index than hasKeyframed: needs (slot,key)->[keyframeObjIdx] AND boundKfValue is itself O(objects) per keyframe.
- CONVERSION PATH: index (slot,key)->keyframe-object indices (prop67/70 carriers) once; keyframedValueT iterates candidates only. boundKfValue could reuse bindListFor-style index (446/447->target) OR early-exit. This is the deepest remaining scan class.
- propFAnim/animOwnerOf/isKfClusterObj: helpers are O(1)-ish now that hasKeyframed/boundStaticProp are indexed.

## UPDATE 54 — keyframedValueT track-index LANDED — BREAKTHROUGH (coin-verified, uncommitted)
- kfTracksFor(r): AutoHashMap(KfKey, ArrayList(KfTr{kf,hdr})) — (slot,key)->[(keyframeObjIdx, groupHeaderIdx)] for objects carrying prop67/68/70. Same prop51/prop53 group walk as kfPairsFor but records the keyframe carrier's own index (oi) + header (curObjIdx).
- keyframedValueT collection scan (was O(objects) + boundKfValue O(objects) PER keyframe) -> iterates kfTracksFor candidates only, applies identical kfOwnerOk/scope/ignoreOwner checks + boundKfValue/animOwnerOf/animFps/propU per candidate. prop67/68/70 presence guaranteed by index -> dropped redundant check.
- VERIFY: build clean, coin BYTE-IDENTICAL.
- CAR_WIDGETS: 78 markers/90s (was 7) — ~1.15s/frame. 124 frames ~143s < 240s timeout -> FALSIFIER LIKELY MET. Full dump running.

## UPDATE 55 — FALSIFIER MET: car_widgets_v01 completes in 112s (<240s)
- Full dump: 124 markers (4 ab x static+30fr), 632,245 OP lines, EXIT=0, real 1m52s.
- Per-fix markers/90s: baseline 1/60s -> childrenOf 2 -> +kf-earlyfalse 5 -> +kf-trackindex 7 -> +keyframedValueT 78 -> full-complete.
- VERIFY byte-identical: coin + scale_constraint + translation_constraint + data_viz_demo + off_road_car + bankcard ALL IDENTICAL vs /tmp/corpus_ops_fresh. car_widgets prefix not directly diffable (old binary emitted only 'ab90 static' marker in 130s) but all changes are index-semantics-preserving (identical candidate sets, identical object-order).
- car_widgets tier1 now reads 0/30 all 4 ab — MEASURABLE parity gap (was timeout). Underdraw frontier UNBLOCKED.
- db_health_tracker: 330 markers/60s (was timeout-12). hunter_x_demo: 9/60s (improved, still slow).
- PRE-EXISTING residual: off_road_car SEGFAULTs in objCollapsed (untouched code, output byte-identical to baseline = not my regression). Named, not fixed.

## UPDATE 56 — F3 underdraw attribution: cubic->line FLATTENING (not dropped contour)
- Main_Artboard drawPath evidx=591 (STATIC across all 30 frames): gold 174 verbs {move0:9,line1:77,cubic4:79,close5:9} vs OUR 106 {0:9,line1:88,close5:9}. SAME 9 contours — but gold's 79 cubicTo become our lineTo. NOT a missing contour: CUBIC-VERTEX/RADIUS FLATTENING.
- transform sig (0.9085,0,0,0.9085,e=3170.186,g=57.9911), fill color ffcccccc. Rounded-rect-like contours (line+cubic-arc alternating).
- Two hypotheses: (a) vertex type_key NOT in isCubicType{6,34,35,36} -> is_cubic=false -> lineTo; (b) straight verts whose corner-radius (fileVert reads propFAnim prop26) evaluates 0 -> radius=0 -> no arc cubic. Gold's cubicTo = EITHER cubic verts OR radius-arcs.
- collectShapePaths (1710): type16 PointsPath -> childrenOf-style scan isVertexType -> fileVert(is_cubic=isCubicType,radius=propFAnim26) OR deformSkinnedVert(skin). synthParametric sets radius for parametric shapes.
- NEXT: identify object owning evidx591 (transform e=3170 sig) -> its path-child type_keys -> which gate (isCubicType miss vs radius prop26=0 vs skin deform dropping cubic-ness).

## UPDATE 57 — F3 narrowed: NOT vertex-radius (only 4 StraightVertex.radius=47 in file); cubic->line is is_cubic loss or parametric
- vertex_type_keys {5,6,14,34,35,36,107,108,111}; names: 5=StraightVertex,6=CubicDetachedVertex,107=Vertex,108=MeshVertex,111=ContourMeshVertex. isCubicType={6,34,35,36} covers CubicDetachedVertex(6). car_widgets census: 3914 StraightVertex + 1133 CubicDetachedVertex only.
- ONLY 4 StraightVertex.radius(key26) props in entire file (=47). Diverging path has ~40 verts/9 contours -> radius-prop26 hypothesis RULED OUT for this path.
- Remaining: (a) CubicDetachedVertex is_cubic lost via deformSkinnedVert (skinned path type16 with skin) or a parametric/synth path emitting lines; (b) parametric shape (RoundedRect/Star) radius props read 0.
- NEXT concrete: identify the object owning Main evidx591 (transform e=3170.186 g=57.99 scale0.9085 fill ffcccccc) -> check if its PointsPath children are CubicDetachedVertex going through deformSkinnedVert, or a synthParametric type. deformSkinnedVert PV may drop is_cubic.

## UPDATE 58 — F3 mesh-vertex hypothesis RULED OUT; radius likely KEYFRAMED -> keyframedValueT suspect
- FULL census car_widgets: NO MeshVertex(108)/ContourMeshVertex(111)/Vertex(107). Only StraightVertex(3914)+CubicDetachedVertex(1133)+PointsPath(27)+Shape(29). Parametric shapes: only Rectangle(2)+Ellipse(2) — NO Polygon/Star/RoundedRect. So path is PointsPath/Shape with Straight+Cubic verts.
- Gold evidx591: 79 cubicTo + 77 lineTo across 9 contours. Ours: 88 lineTo, 0 cubic. All verts reach buildPath is_cubic=false.
- CubicDetachedVertex(6) IS isCubicType -> fileVert gives is_cubic=true -> would emit cubicTo. We emit lineTo => verts are StraightVertex(is_cubic=false) AND gold's cubicTo = RADIUS ARCS.
- BUT only 4 StraightVertex.radius(key26) static props file-wide. => radius must come from KEYFRAMES (propFAnim->hasKeyframed->keyframedValue) or a path/shape-level corner radius, NOT static prop26.
- PRIME SUSPECT: propFAnim(v,26,frame) -> hasKeyframed(slot,26) true -> keyframedValue -> my kfTracksFor/keyframedValueT rewrite returns 0 (candidate-index bug for this slot/key) => radius=0 => arcs flatten to lines. STATIC divergence consistent with constant keyframe.
- DECISIVE PROBE: find the StraightVertex objects in evidx591's PointsPath, check prop26 keyframed status + keyframedValue output vs file. If keyframedValue returns 0 where ref gets radius>0 -> keyframedValueT index bug (regression from my perf work!) OR a genuinely different radius source.

## UPDATE 59 — mesh-vertex hypothesis DEFINITIVELY RULED OUT (0 Skin, 0 MeshVertex/ContourMeshVertex/Vertex in car_widgets)
- Full type census: ONLY StraightVertex(5)+CubicDetachedVertex(6) verts; 0 Skin objects; 0 MeshVertex(108)/ContourMeshVertex(111)/Vertex(107); 0 Polygon/Star/RoundedRect parametrics (only Rectangle2+Ellipse2). deformSkinnedVert NOT reachable (no skins).
- => evidx591 verts are StraightVertex(5) or CubicDetachedVertex(6) via fileVert ONLY. CubicDetachedVertex(6) IS isCubicType -> is_cubic=true -> cubicTo. We emit ALL lineTo => verts reaching buildPath are ALL is_cubic=false.
- TWO live mechanisms remain:
  (a) verts are StraightVertex(5), gold cubicTo = RADIUS ARCS; radius=propFAnim(v,26) reads 0. Only 4 static prop26 file-wide => radius likely KEYFRAMED -> keyframedValue suspect (possible kfTracksFor regression).
  (b) verts are CubicDetachedVertex but is_cubic lost — only possible via pathSkin/deformSkinnedVert, but 0 skins => fileVert used => is_cubic preserved => RULED OUT unless pathSkin finds skin w/o Skin object.
- LEADING: (a) StraightVertex radius keyframed, keyframedValue returns 0.
- DECISIVE NEXT: identify the Shape owning evidx591 (9 contours = ~9 PointsPath children or mixed verts), dump its StraightVertex objects' prop26 + keyframe tracks, check keyframedValue(slot,26,frame) output. If 0 where ref>0 -> kfTracksFor/keyframedValueT regression (my perf work) -> fix index; if radius genuinely absent -> different radius source (path-level corner radius prop).

## UPDATE 60 — F3 SITE NAMED: StraightVertex corner-radius (propFAnim key26) evaluates 0 -> arcs flatten to lineTo
- Instrumented DRAW trace with nv= (per-contour verb count; drawPath concatenates ~9 contours so no single nv=106). Confirmed emit reaches all objects.
- MECHANISM CONFIRMED: gold cubicTo(4)=StraightVertex RADIUS ARCS (buildPath radius!=0 branch emits verb4); ours lineTo(1)=radius==0. Verts are StraightVertex(5) — CubicDetachedVertex would emit cubicTo via is_cubic regardless, and we emit NONE, so path is all-StraightVertex.
- radius = fileVert .radius = propFAnim(v,26,0,frame): hasKeyframed(slot,26)?keyframedValue:boundStaticProp:propF(props,26,0). Only 4 static prop26 file-wide => radius is KEYFRAMED for these verts (keyframe carries it, static prop absent).
- PRIME SUSPECT (possible kfTracksFor/keyframedValueT regression from perf work): keyframedValue(slot,26,frame) returns 0 where ref interpolates radius>0. car_widgets never completed pre-perf so not a pass/fail regression, but a real emit bug if keyframedValue is wrong.
- ALT: radius source isn't prop26 (path/shape-level corner radius) — less likely given type table maps key26=StraightVertex.radius.
- NEXT DECISIVE: dump the ~9 PointsPath children's StraightVertex slots under the ffcccccc Shape, check hasKeyframed(slot,26)+keyframedValue output. If 0 -> keyframedValueT index bug -> fix; verify no other fixture regresses.
- NOTE: left RIVE_TRACE_DRAW nv= instrumentation in index.kz (debug-only, getenv-gated, harmless) — revert or keep per fleet preference.

## UPDATE 61 — F3 RE-ATTRIBUTED: TEXT GLYPH OUTLINE FLATTENING (not vertex radius!)
- RIVE_TAG on k=8 op tagged evidx591 drawPath: si=954, type_key=134=TEXT object. The "rounded-rect contours" were GLYPH outlines, not Shapes. My radius hypothesis was WRONG — reverted mentally.
- Path: emitTextDrawableOps(8608)->textDrawPath(6915)->glyfGlyph(5938)+emitQuadCubic(7513). quad->cubic elevation emits verb4 ONLY when hasOff (off-curve pt pending); else verb1 line.
- DECISIVE: RIVE_TRACE_GLYPH shows off=0 for ALL 1811 glyph extractions in car_widgets — glyfGlyph returns ZERO off-curve points => every glyph point reads on-curve => all lineTo. Gold's 79 cubicTo = real font curves we flatten.
- TWO candidate roots: (a) glyf flag-parsing bug — bit0 on-curve misread / flags read at wrong offset (endPts/instrLen/npts); (b) font is CFF/PostScript (cubic outlines) and we only parse glyf -> wrong/degenerate points. Need font table check ('CFF ' vs 'glyf') + raw flag byte dump of one glyph.
- emitTextDraw(7472 golden-print path) vs textDrawPath(6915 op path) — corpusdump uses emitTextDrawableOps->textDrawPath.
- NEXT: dump embedded font (prop212 bytes via dumpFont/RIVE trace), list SFNT tables, check for 'CFF '; if CFF -> need charstring parser (big); if glyf -> fix flag/on-curve decode. Also verify npts/endPts alignment on one glyph vs spec.

## UPDATE 62 — F3 ROOT CONFIRMED: TrueType glyf font, on-curve flag decode yields all-on (off=0 x1811)
- FONT table census (RIVE_TRACE_FONT): car_widgets font = TrueType, tables=[DSIG GDEF GPOS GSUB OS/2 cmap gasp glyf head hhea hmtx loca maxp name post prep], glyf=true CFF=false. NOT a CFF/outline-source issue — real glyf outlines exist.
- GLYPH trace: EVERY glyph (1811 extractions) returns off=0 — glyfGlyph marks ALL points on-curve => emitQuadCubic hasOff always false => verb1 lineTo everywhere. Gold's cubicTo = real quad->cubic curves we flatten.
- Flag decode inspection (looks correct): bit0=on(f&1), bit1=xshort(f&2), bit2=yshort(f&4), bit3=repeat(f&8), bit4=xsame(f&16), bit5=ysame(f&32). Repeat expands 1+rep. npts=lastEndPt+1. endPts@ g0+10, instrLen skip, then flags,x,y.
- SUSPECT despite correct-looking decode: (a) flag repeat overshoot makes flags.len>npts misaligning subsequent reads; (b) loca/glyf offset (locaOff/shortFmt) reads wrong glyph bytes -> flag region coincidentally all-on; (c) composite-glyph path drops off-curve.
- DECISIVE NEXT: dump ONE glyph's raw flag bytes + verify on-curve bits against spec (font bytes via prop212 FileAssetContents; fontdump tor gated by tracing() — set whatever env enables it, or add direct prop212 dump). Compare our GlyfPt.on vs independent parse.
- NOTE: fontdump_cw.k probe created (kr/rive:fontdump) but produced no /tmp/rive_font.bin — dumpFont writes only under tracing(); find tracing() env or add unconditional write.

## UPDATE 63 — F3 glyf decode EXONERATED: font_2 genuinely all-on-curve; bug is FONT SELECTION
- dumpFont fixed: was dumping ALL prop-212 objects (PNG images overwrote font); now type_key==106 only -> /tmp/rive_font_<objidx>.bin. car_widgets has 8 fonts: 4 TTF (obj2=59020,font_2; obj4=59520,font_4; obj6=805528,font_6; obj14=390340,font_14) + PNGs.
- INDEPENDENT Python glyf parse of ti=954's gids (409,410,438,413,139,99): npts/on match GLYPH trace EXACTLY -> glyfGlyph parses CORRECTLY. font_2 gids ALL off=0 (genuinely all-on-curve/polygonal font). font_4 same. font_14 HAS off-curve (gid409 off=30, gid139 off=17, gid99 off=14) -> would emit cubics.
- ti=954 uses font_2 (gid410 npts=15 matches font_2 not font_4's 16). font_2 = flattened/polygonal font, zero quad curves -> all lineTo is CORRECT per its glyf.
- NEW ROOT: we select font_2 (flattened) but gold emits cubicTo -> ref either selects a DIFFERENT (curved) font for this text OR synthesizes curves. FONT-SELECTION bug, not glyf decode.
- NEXT: trace ti=954's font-asset chain (TextValueRun->styleId->font FileAsset) — which font object SHOULD it use; check if font_14/font_6 (curved) is the intended one and our selection picks font_2 wrongly. Compare gold glyph shapes vs font_2 vs font_14 outlines.

## UPDATE 64 — F3 FIX SITE: textDrawPath font grab ignores fontAssetId (index.kz:7049-7055)
- ROOT CAUSE CONFIRMED: `var font` loop iterates ALL objects, takes FIRST type_key==106 FileAssetContents prop-212 bytes, breaks. car_widgets has 4 TTF fonts (obj2=font_2 flattened 59020b, obj4=font_4, obj6=font_6 805528b, obj14=font_14 curved 390340b) + PNG FileAssetContents. Grab-first picks font_2 (object order) regardless of text's intended font.
- font_2 glyphs genuinely all-on-curve (independent Python parse confirms off=0, npts match GLYPH trace exactly) -> all lineTo CORRECT for that font. font_14 HAS off-curve (would emit cubics = gold's cubicTo).
- So: wrong font selected -> flattened outlines -> cubic->line. NOT a glyf decode bug (exonerated), NOT radius, NOT mesh.
- FIX PATH: resolve font via style's fontAssetId (TextStyle.fontAssetId = prop key 279, field 0, on TextStylePaint type_key=137 / TextStyleGlobal) -> FontAsset(141) -> FileAsset(103, assetId prop204) -> FileAssetContents(106, prop212 bytes). Need assetId string linkage: fontAssetId value vs FontAsset/FileAsset assetId/name props.
- styleIdx already resolved (137 via styleId slot, or 1101 TextStyleGlobal->137). styleIdx object's prop279 = fontAssetId to resolve.
- NEXT: read prop279 value type on a car_widgets TextStylePaint + find FontAsset(141)/FileAsset(103) objects + their assetId props -> build fontAssetId->bytes map -> wire into textDrawPath font selection (replace grab-first).

## UPDATE 65 — F3 FIX LANDED + VERIFIED: fontAssetId resolution (commit b134294)
- Implemented font resolution: textDrawPath reads style's prop279 fontAssetId (object index into r.objects) -> FileAssetContents(106) direct OR FontAsset(141)->adjacent-106 scan(+8 bound); fallback grab-first only when no fontAssetId.
- FALSIFIER MET (mechanism): GLYPH trace ti=954 font_2(gids 409,410..off=0) -> font_6(gids 1296,1297..off=18/21/12). 144 off-curve pts corpus-wide (was 0) -> emitQuadCubic emits verb4 cubics = gold's cubicTo.
- REGRESSION CLEAN: hello_world, component_list_2, fit_font_size_test, fit_font_size_hug_test, data_bind_font_test, text_input_tray all byte-IDENTICAL vs fresh-433.
- component_list_1 DIFFERS but was a BROKEN baseline (old dump 16 lines = crashed/truncated); new = 25856 lines full output WITH cubics -> improvement, was likely one of the 12 crashers now unblocked.
- REMAINING: exact drawPath verb-count convergence to ~174v on car_widgets (mechanism proven; count is consequence). F1/F2/F4 transform/verb families still open behind this.

## UPDATE 66 — F3 CONCRETE FALSIFIER: si=954 drawPath 106v -> 141v (gold 174v)
- RIVE_TAG re-dump: text-954 drawPath now emits 141 verbs (was 106 all-lineTo). Converging toward gold's 174v — residual ~33v gap is glyph/run detail, not the flattening mechanism (off-curve->cubic proven).
- F3 text-flattening family CLOSED: root was font grab-first ignoring fontAssetId; fix resolves correct curved font per-run.

## UPDATE 67 — F1 (0,+8) cluster = 24 TEXT objects (type134), varied parents -> text-layout y-offset not single-shape transform
- RIVE_TAG si extraction: (0,+8) draws = si [6378,6374,6369,6346,6341,6336,6329,6325,6320,6314,6309,6304,6297,6292,6287,6280,6275,6270,6263,6259,6254,6247,6243,6238] — ALL type_key=134 (Text).
- Parents differ (6368,6345,6335,6319,6253,6237...) = per-row containers, NOT one shared parent -> NOT a single ancestor transform bug.
- Uniform +8 y on 24 texts = systematic TEXT vertical-position error: baseline/ascender/line-height metric misread (likely shared font's hhea ascender/descent or text y-prop), OR a list-layout cross-gap offset. All texts same font -> same +8.
- (0,+30)=8 si [906,894,882,870,866,528,365,211]; (+30,+30)=3 si [3833,10263,11768] — separate objects, lower priority.
- NEXT: check if the +8 texts share a font/style; trace text y-position source (baseline calc in textDrawPath uses asc/desc/gap from hhea — a metric read could be off by 8 units = e.g. reading wrong hhea field or upem scale).
