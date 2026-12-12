# Event-channel spec — VM trigger fire + bind-instance (un-holing 3 gates)

Tree pinned: worktree `koru-rive-eventchan-spec`, master `55c38aa` (+ fc69040
number-condition eval, bone-constraint eval). Investigation only — no source
edits made. Ref-runtime probes ran against `/tmp/rive_oracle/node_modules`
(`rive_canvas`/`rive_webgl` 2.37.0) via a patched copy of
`oracle/render_browser.mjs` at `/tmp/vmfire_probe/render_browser.mjs`
(diff = `vm:` schedule prefix + `__boundInst` capture + blank-path debug
dump; repo file untouched).

## Q1 — ours-side today: what exists, what's missing

### What works

- SM trigger *inputs* (`sm.fire` kind): decoded (`71/70/68` cluster at
  `rive/rive_core.zig:2194-2204`), emitted as `s.input_<name>` bool fields,
  one-shot consume-and-reset at `spike3/index.kz:5276-5283` (root) and
  `5300-5304` (children). `RIVE_INPUTS`-grammar prologue in emitted
  `__advanceSm` (`spike3/index.kz:5229-5245`) already handles
  `name@tick` trigger arms (`__tk + 1 == __idx`, exact-tick) — but nothing
  feeds `RIVE_INPUTS` to the ours exe today; `SPIKE3_INPUTS` is number-only.
- Bool/number `TransitionViewModelCondition`s: 482 clusters decode
  (`rive_core.zig:2075-2228`), live `__SmVmc` specs + `__vmcOk`
  (`spike3/index.kz:4705`), static `t_vmc` verdict is emitted but never read
  at runtime (`_ = t_vmc` in `__tickSmChild`; root `condOk` at
  `spike3/index.kz:~5254` uses only `__vmcOk`/`__abcOk`/input-cond).
- List rows: `SPIKE3_LIST_ROWS` gate (`index.kz:2262-2303`) →
  `listRowsSpike` (1009-1133) resolves 559→447→441→427 and recurses through
  `collectArtboard` — nested lists inside row artboards get the same
  treatment. `bind_vm` manifest flag → `SPIKE3_LIST_ROWS` +
  `SPIKE3_NOVMC`-off + `SPIKE3_VM_NAME` (`scoreboard.py:176-205`).

### What's missing (all three holes share this)

1. **Trigger-type VM conditions are never decoded.** The cluster matcher
   accepts bindables `472/473/474` only (`rive_core.zig:2103`) and value
   comparators `481/484/485` only (`rive_core.zig:2170`). A
   `TransitionViewModelCondition` whose left is `479 + 503
   BindablePropertyTrigger` and right is `505 TransitionValueTriggerComparator`
   (the `ConditionComparisonSelf` shape — the only trigger comparison that
   exists) leaves `vmcBindT`/`vmcCmpT` unset → `t_vmc=0` +
   `maxInt` sentinel spec → `__vmcOk` false forever. Fail-closed, silent.
2. **`ViewModelInstanceTrigger` (501) values are absent from
   `vmInstanceValues`** (`rive_core.zig:1750-1782` handles 449/442/432/444
   only) → the trigger's `(vmId<<32|propId)` key never enters
   `vmValueTable`/`s.sm_vm` → no vi for a fire mark to target.
   (`isVmInstanceValueType`/`VM_VALUE_TYPES` in index.kz already list 501 —
   only the table builder and `vmScalarNumSpike` lack it.)
3. **No VM-trigger fire channel.** `SPIKE3_INPUTS` is number `sm.set`
   only; `RIVE_INPUTS` is not passed to the ours exe at all
   (`scoreboard.py:534-540` sets only `SPIKE3_INPUTS`).

## Q2 — ref-side today + proof the channel works

`render_browser.mjs` (282 lines): `RIVE_INPUTS` grammar `name:val@tick` /
`name@tick` parsed at L53-63 → `{name,value,fire,tick}`; onLoad binds VM at
L116-148 (`BIND_VM`/`RIVE_VM`/`RIVE_VM_INST` → `r.bindViewModelInstance(inst)`);
staged pump L164-184 applies events between `__pump` advances via
`stateMachineInputs(n)` → `inp.fire()`/`inp.value=`. **SM inputs only — no
VM-trigger path exists.** The bound `inst` is block-scoped inside the bind
`if` and discarded.

### Probe proof (rive_canvas 2.37.0, /tmp/vmfire_probe copy)

Patched page script: hoisted `window.__boundInst = inst` at bind; added
`vm:` prefix to the schedule grammar; `vm:name@t` →
`boundInst.trigger(name).trigger()` (`ViewModelInstance.trigger(path)` →
`ViewModelInstanceTrigger.trigger()`, rive.d.ts L886/L967).

- `reverse_state_freeze.riv`, `BIND_VM=1 RIVE_VM=Panel
  RIVE_INPUTS="vm:show@1"`, tick 20 → **nonEmptyPx=10000** (full square,
  `vm:show@1=fire` in smLog). Same run without the event → **blank**
  (alphaMax=0). The trigger fire drives opacity 0→1 via `showHide`.
- `list_item_parent_trigger.riv`, `BIND_VM=1 RIVE_VM=Root
  RIVE_INPUTS="vm:play@1"`, tick 10 → `vm:play@1=fire`, bound=true —
  **still blank, correctly**: the .riv contains zero drawables (see Q3).

So: ref-side `fire trigger X` = ~15 lines in `render_browser.mjs`
(grammar token + one branch in the sched loop + hoist `inst`). No new
runtime feature needed — `NEEDS-ref-runtime-feature` does NOT apply.

## Q3 — quiet_hosting_rows: the "blank even bound" claim is refuted

The earlier probe report ("BIND_VM blank t1-60 even RIVE_VM=Root+VM_INST=0")
does not reproduce. Direct renders of `quiet_hosting_rows.riv` (300x300,
ab=Main, sm="Main Machine"):

- `BIND_VM=1 RIVE_VM=Root` → **nonEmptyPx=858, bound=true** @ tick 1.
- `BIND_VM=1 RIVE_VM=Root RIVE_VM_INST=0` → same.
- No `BIND_VM` → blank (expected — component list has no data context).

Instance-vs-artboard resolution: `RIVE_VM=Root` → `viewModelByName('Root')`
→ `instOf` tries `instanceByName('Default')` first — Root's instance IS
named 'Default' (bind dump obj24 k4='Default') → bound. `RIVE_VM_INST`
only matters when the wanted instance isn't 'Default'/first; here 0 and
unset are equivalent. The manifest simply lacks the fields:

```json
"bind_vm": true, "vm_name": "Root"
```

(`vm_inst` unnecessary — 'Default' is the only/default instance.)

Ours-side for the same manifest delta: `bind_vm:true` ⇒ `SPIKE3_LIST_ROWS=1`
+ NOVMC off (`scoreboard.py:176,203-205,519-522,537-538`). Rows resolve
through the `haveList` path (`index.kz:1085-1119`) — Root.items is a real
441 `ViewModelInstanceList`, so `SPIKE3_VM_NAME` is not strictly required
(it only gates the `!haveList` converter fallback at L1099-1119 via
`boundVmIdSpike`). **Residual risks the implementation leg must measure:**

- Nested lists: Host Row's `Tags` 559 binds `{1,1}` = Item.tags. Each row
  should show ITS item's tags (A→2, B→1); `listRowsSpike` always resolves
  the FIRST same-vmId instance (`findVmInstanceSpike(dec,vmId,0)` /
  `findVmInstanceLocalSpike`) → both rows likely render A's tags. Ink-count
  divergence ~1 orange 10x10 rect; Tag.n→Node.y per-row values likewise
  collapse to one file-wide `sm_vm` slot.
- `selected` (444 viewmodel prop) is in `VM_VALUE_TYPES` so list scanning
  is safe; Badge NestedArtboard + its child SM (bool conditions on
  Item.online, both default false → Offline/gray both sides) should match.

## The channel (minimal honest design)

**One new canonical kind: `vm.fire`** — fire a `ViewModelInstanceTrigger`
on the bound view-model instance. Not `sm.fire`: these fixtures have zero
SM inputs (bind dumps show no 56/58/59 objects); the trigger lives on the
VM, and ref consumption is per-`StateMachineInstance` pending-change
windows (`state_machine_instance.cpp:6917-7056`), which the file-wide
`sm_vm` model can express as a one-advance pend mark.

### Canonical schema (`scoreboard.py`)

- `INPUT_EVENT_KINDS` (L303-306): add `"vm.fire"`.
- `parse_input_events` (L350-360): accept `vm.fire` with `input` (reuses
  the `sm.set`/`sm.fire` branch — just widen the kind tuple).
- `schedule_envs` (L418-423): `vm.fire` → `ref_parts.append(f"vm:{name}@{t}")`;
  **no SPIKE3_INPUTS translation** (channel doesn't exist there) — instead
  ours receives the *same* `RIVE_INPUTS` string (below), so no warning.
- `build_frames` run env (L534-540): add
  `env["RIVE_INPUTS"] = schedule_envs(spec)["ref"] or legacy` alongside
  `SPIKE3_INPUTS`. The ours `__advanceSm` prologue already parses the full
  `RIVE_INPUTS` grammar (`name:val@t` sets, `name@t` trigger arms,
  `pointermove:`) — passing it through makes `sm.fire`, bool `sm.set`, and
  `vm.fire` expressible ours-side for free and subsumes the number-set
  role of `SPIKE3_INPUTS` (idempotent: both write the same level fields).
  Cache key (L497) must include the ref schedule string — today it keys on
  `ours_sched` only, so `vm.fire`-only schedules would collide.

### Env grammar (both backends, one string)

`vm:<propName>@<t>` inside `RIVE_INPUTS`. `propName` = the
`ViewModelPropertyTrigger` name ('show', 'hide', 'play'). Same `@t`
semantics as existing kinds: first visible to advance t+1; t=0 inherits
the existing "not uniformly expressible" warning.

### Ref implementation (`oracle/render_browser.mjs`)

1. INPUTS parse L53-63: regex `^(vm:)?([^:@]+)(?::([^@]*))?@(-?\d+)$`,
   carry `vm: !!m[1]` (name→m[2], value→m[3], tick→m[4]).
2. Bind block L116-148: hoist `let boundInst = null` outside the
   `params.get('bind')` if; set `boundInst = inst` where
   `window.__bound = true` is set (L145).
3. Sched loop L174-183: before the `smInputs().find` lookup, branch
   `if (ev.vm)` → `boundInst.trigger(ev.name)` → `.trigger()`; log
   `vm:<name>@<tick>=fire` / `MISSING-VM:<name>` into `__smLog` (same
   diagnostics shape as SM inputs; `_ref_input_errors` can watch it).

Verified end-to-end by probe (Q2): fire → transition → ink.

### Ours implementation

**`rive/rive_core.zig`**

- `vmInstanceValues` L1750-1782: add `o.type_key == 501` →
  `map.put(key, .{ .kind = 4, .ival = 0, .fval = 0 })` so trigger props
  get `sm_vm` vi slots (value unused).
- `extractSm` cluster decode: L2103 `472, 473, 474` → add `503`
  (BindablePropertyTrigger); L2170 `481, 484, 485` → add `505`
  (TransitionValueTriggerComparator). Trigger semantics = "self
  comparison": the 503+505 pair means *this trigger fired*, no literal.
  Guard: `vmcBindT==503` requires `vmcCmpT==505`, else fail-closed
  sentinel as today. `evalVmCondition` static verdict for 503 → 0
  (never fired at rest; `t_vmc` is unread anyway).
- `VmcSpec`/`recordSpec`: trigger specs need a kind bit. Cheapest honest
  encoding: new parallel `[]__SmVmt{ti,vi}` table (NOT overloading
  `__SmVmc.op` — level ops are 0-5 and AND-ed unconditionally today).

**`spike3/index.kz`**

- `smCondVmValueSpike` L1494-1527: `vmScalarNumSpike` L1347-1355 add
  `501 => 0.0` — presence-check only at the L5042 vi gate; returning a
  scalar keeps the gate non-null. (Audit other `vmScalarNumSpike` callers
  — trigger-as-0.0 must not leak into bound-prop reads; if it does, gate
  the 501 arm to the smCond path instead.)
- Emission ~L5028-5060 (child) and ~L4904-4960 (root): collect trigger-kind
  specs into `__sm{N}_vmt`/`__sm_vmt` arrays; resolve each `(vmId,propId)`
  → vi via existing `vmKeyToVi`; resolve prop NAME via
  `vmObjectAtSpike`+`vmPropertyAtSpike` (L1247-1277; name prop = 557
  `ViewModelComponent.name`).
- `__advanceSm` prologue L5229-5245: inside the `RIVE_INPUTS` entry loop,
  add `vm:` arms — `if (__tk + 1 == __idx and std.mem.startsWith(u8, __e, "vm:") and std.mem.eql(u8, __e[3..__at], "show")) s.sm_vmpend[VI] = 1;`
  per unique trigger name→vi. (Names sanitized like `smInputs`.)
- Scene struct (~L4770 area, beside `sm_vm`): `sm_vmpend: [N]u8` sized to
  `sm_vm.len`; init zero.
- Eval: new `__vmtOk(pend, specs, ti)` AND-ed into `condOk` beside
  `__vmcOk` — root blob (~L5254) and `__tickSmChild` (L5094 signature +
  L5299 call site gain a `vmt`/`pend` param pair, same style as `vmc`).
- Pend lifecycle: set during advance `__idx` in the prologue → visible to
  root SM eval AND all `__tickSmChild` calls in the same advance → clear
  once at end of `__advanceSm`, just before `s.clock += dt * 30.0`
  (L5322). One fire = one advance of pending, seen by every SM instance —
  matches ref's per-SMI pending-change windows closely enough for these
  fixtures (see divergences).

### Manifest diffs

```jsonc
// reverse_state_freeze
"bind_vm": true,
"input_events": [{"t": 1, "kind": "vm.fire", "input": "show"},
                 {"t": 8, "kind": "vm.fire", "input": "hide"}]
//   tick stays 1? NO — gate needs motion ticks; see note below.

// list_item_parent_trigger
"bind_vm": true, "vm_name": "Root",
"input_events": [{"t": 1, "kind": "vm.fire", "input": "play"}]

// quiet_hosting_rows
"bind_vm": true, "vm_name": "Root"
```

`reverse_state_freeze` timing detail: the manifest `tick:1` renders a
single frame; the fire must precede it. `vm:show@0`? t=0 is the known
skew zone. Options: (a) keep tick=1 with `t:0` and accept ref's
post-advance-1 degradation vs ours' in-advance-1 — the two sides would
see the fire one advance apart → opacity differs by one frame at t=1
(faint either way, ~1/15 opacity — likely sub-threshold); (b) move the
gate to the frames/motion path where ticks 1,3,5,7,9 give the transition
room — but then it's no longer the static gate. Recommendation: (a) for
the static gate + rely on the frames path for motion coverage; flag the
t=0 skew in the gate note. The implementation leg should measure both.

## Per-gate verdicts

| gate | verdict | why |
|---|---|---|
| `reverse_state_freeze` | **PLUMBABLE-small** | Ref channel proven (probe: 10000px ink). Ours needs: 501→vmValueTable, 503/505 cluster decode, `vm:` prologue arms, pend array + `__vmtOk`. ~4 small sites, no runtime feature. |
| `list_item_parent_trigger` | **RETIRE-candidate** (as pixel gate) | The .riv has ZERO drawables — RML confirms only artboards/SMs/anims/VMs, no shapes/fills. Ref is blank under every schedule (probe: fired `play`, still blank); ours blank too → gate is vacuous by construction, dist 0 forever. The trigger machinery above would make it *capable* of inking only if the fixture gained shapes. Re-scope as a state-probe gate (compare SM state names via smLog/state introspection — a different oracle channel, out of scope) or retire. |
| `quiet_hosting_rows` | **PLUMBABLE-small** | Ref proven: `bind_vm+vm_name:"Root"` → 858px @t1. Ours needs only the manifest fields (`SPIKE3_LIST_ROWS` path exists). Nested-list first-instance resolution + file-wide `sm_vm` per-row values are named residuals — leg must measure the diff. |

## Named divergences / edge cases (for the implementation leg)

- **Per-SMI consumption**: ref consumes a pending change once per layer
  per SMI (`changesUsed`); ours' pend is visible to every matching
  transition in the advance. Single-fire fixtures unaffected (post-fire
  state guards `t_to[i] == sm_state`); a fixture with two same-trigger
  transitions chained in one advance would double-fire ours-side.
- **t=0 skew**: ref `@0` degrades to post-advance-1; ours `vm:name@0`
  fires in advance 1 (prologue `__tk+1==__idx`). Warned, not fixed.
- **Row-scoped VM resolution**: nested lists and per-row VM values
  resolve against the first same-vmId instance file-wide; rows sharing a
  VM but different instances collapse. Affects `quiet_hosting_rows`
  fidelity (expected small diff), not correctness of the channel.
- **Duplicate trigger names across VMs**: `vm:name@t` arms are
  name→vi; two VMs with same-named triggers collide (first arm wins).
  Fixtures don't hit this; spec should emit a koruc warning on collision.
- **`SPIKE3_INPUTS` vs `RIVE_INPUTS` double-application**: number `sm.set`
  arrives via both envs once scoreboard passes `RIVE_INPUTS` through —
  writes are idempotent level sets, ordering preserved (canon sorted by
  t). No action needed; noted so the leg doesn't "fix" it.

## Addendum — `advances` field (settle leg, 2026-12-12)

`"advances": N` on a gate spec makes `build_ours` emit N chained
`kr/spike3:advance(s, dt: 1/30)` calls instead of one compressed
`dt=tick/30` advance. Ours-side only; ref always pumps `tick` advances.
Use when an `input_events` schedule fires mid-timeline and the scored
frame must show post-fire animation state — a single compressed advance
leaves the entered state's `state_time` at 0 (entry animation evaluates
at frame 0).

Timing alignment (verified on reverse_state_freeze): ours `vm:name@t`
marks pend during advance `t+1` and consumes same-advance; ref fires the
trigger post-pump-`max(t,1)` and consumes the next advance. For `t>=1`
both consume advance `t+1` — identical. For `t=0` ours is one advance
early (ref @0 lands post-advance-1). Rule: **schedule `t>=1` whenever
`advances` is used** — t=0's skew warning disappears and ours/ref
consumption advances coincide exactly.

Measured result (rsf, advances=3, vm.fire@1, tick=3): ours renders the
PanelShown ramp at state_time=1 -> opacity 1/7.5 -> composite (34,0,0),
the same animation time ref reaches at t3. dist unchanged at 0.84802 —
not a channel failure: ours' BMP output flattens alpha onto opaque black
while the ref PNG preserves it (convert("RGB") drops alpha -> pure
(255,0,0)). frame_diff sees |221|, coverage sees 0.133 < 0.15 -> our_ink
stays 0. The unblock is alpha-preserving ours output (PNG-with-alpha or
unpremultiplied readback), named as follow-up; `advances=4` would cross
the 0.15 ink threshold but compares ours' t4-equivalent frame against
ref's t3 — rejected as timeline gaming.

Frames-series path needs NO settle: the frames exe already advances
1/30 per frame. With t=1 ours frames align exactly with ref tick series
(f4 op 0.4 == ref t5 op 0.4, etc.). ours_motion vs ref_motion=0 is the
same alpha-flatten quirk (ours RGB visibly ramps; ref's ramp lives in
the alpha channel that convert("RGB") discards) — separate harness
limitation, not a settle gap.
