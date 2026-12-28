// Render a .riv through a chosen Rive WEB runtime in headless Chrome.
//
//   node render_browser.mjs <mod> <tick> <out.png> [size]
//     mod: rive_canvas (Canvas2D backend) | rive_webgl (WebGL2 backend)
//
// Both packages are the same version, so the comparison isolates the
// RENDERER BACKEND, not version drift -- the mistake of comparing three
// builds of one package.
//
// Determinism: requestAnimationFrame and performance.now are replaced before
// the runtime loads, so `tick` is an exact number of 1/30 s steps rather than
// a race against wall-clock time.
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';

const [mod, tickArg, out, sizeArg, abArg, smArg] = process.argv.slice(2);
const tick = parseInt(tickArg, 10);
// RIVE_BROWSER_SERIES=<existing dir> saves tick-1.png ... tick-N.png
// from the RAF callbacks, with no extra draw calls on either backend.
// Sparse readback still pumps every RAF, including events between captures.
const captures = process.env.RIVE_CAPTURE_TICKS?.split(',').map(Number);
const pumpOnly = Boolean(process.env.RIVE_BROWSER_SERIES);
const seriesDir = process.env.RIVE_BROWSER_SERIES || process.env.RIVE_CANVAS_SERIES;
if (!pumpOnly && seriesDir && mod !== 'rive_canvas') throw new Error('Frame capture requires Canvas2D');
// sizeArg is WxH (e.g. "420x300") or a single int (square). Rendering the
// canvas at the artboard's natural size removes the letterbox/scale artifact
// that otherwise confounds non-square artboards.
const [wArg, hArg] = (sizeArg || '500').split('x');
const W = parseInt(wArg, 10);
const H = parseInt(hArg || wArg, 10);
const localPackages = fileURLToPath(new URL('./comparison/', import.meta.url));
const ROOT = path.resolve(process.env.RIVE_ORACLE_ROOT ||
  (fs.existsSync(path.join(localPackages, 'node_modules/rive_canvas/package.json')) ? localPackages : '/tmp/rive_oracle'));
const require = createRequire(path.join(ROOT, 'package.json'));
const { chromium } = require('playwright-core');
const { PNG } = require('pngjs');
const EXPECTED = process.env.RIVE_EXPECT || '2.37.0';
// Explicit per-case pin. Read the package metadata, JS and WASM from
// the same alias. Isolated Ball Agent installs use the unsuffixed names.
const player = m => EXPECTED === '2.57.0' && ROOT === path.resolve(localPackages) ? m + '_257' : m;
const versions = {};
for (const m of ['rive_canvas', 'rive_webgl']) {
  try { versions[m] = JSON.parse(fs.readFileSync(`${ROOT}/node_modules/${player(m)}/package.json`)).version; }
  catch (e) { versions[m] = 'MISSING'; }
}
if (versions.rive_canvas !== versions.rive_webgl) {
  console.error(`REFUSING: backends are different versions (${versions.rive_canvas} vs ${versions.rive_webgl}); ` +
                `the comparison would confound backend with version drift.`);
  process.exit(4);
}
if (EXPECTED !== 'any' && versions[mod] !== EXPECTED) {
  console.error(`REFUSING: ${mod} is ${versions[mod]}, expected ${EXPECTED}. Rive rendering is version-dependent; ` +
                `pin it (RIVE_EXPECT=any to override deliberately).`);
  process.exit(4);
}
const FIXTURE = process.env.RIVE_FIXTURE || '/Users/larsde/src/koru-rive/rive-cpp/tests/unit_tests/assets/component_list_follow_path.riv';

const AB = abArg || 'Main';
// No sm argument means NO stateMachines key at all: the runtime then applies
// its standard default (atLeastOne — first animation, else first state
// machine), which is what a plain embedder gets. Forcing the literal name
// 'State Machine 1' here mis-bared every reference whose artboard's machine
// has any other name: initStateMachines warns, instances nothing, and the
// atLeastOne fallback never fires — a static rest pose as the "reference".
const SM = smArg;
const VMNAME = process.env.RIVE_VM || '';
const VMINST = process.env.RIVE_VM_INST || '';
// SM input schedule: RIVE_INPUTS="Hover:true@5;Row@10;Speed:2.5@3"
//   name:value@tick -> set input.value at pump step tick
//   name@tick       -> fire() a trigger input at pump step tick
//   vm:name@tick    -> fire a ViewModelInstanceTrigger on the bound VM
//   vm:name:board@tick -> select a named local artboard on the bound VM
const INPUTS = (process.env.RIVE_INPUTS || '').split(';').map(s => s.trim()).filter(Boolean).map(s => {
  const m = s.match(/^(vm:)?([^:@]+)(?::([^@]*))?@(-?\d+)$/);
  if (!m) throw new Error(`RIVE_INPUTS bad entry: ${s}`);
  const raw = m[3];
  let value = raw;
  if (raw !== undefined) {
    if (raw === 'true') value = true; else if (raw === 'false') value = false;
    else if (raw !== '' && !isNaN(Number(raw))) value = Number(raw);
  }
  return { vm: !!m[1], name: m[2], value, fire: raw === undefined, tick: parseInt(m[4], 10) };
}).sort((a, b) => a.tick - b.tick);
const SMPROP = SM ? `stateMachines: ${JSON.stringify(SM)},` : '';
const ABPROP = AB ? `artboard: ${JSON.stringify(AB)},` : '';
const PAGE = (m) => `<!doctype html><html><body style="margin:0;background:transparent">
<script>
  window.__rafQueue=[]; window.__fakeNow=0; window.__DT=1000/30;
  performance.now = () => window.__fakeNow;
  // rive.js also reads Date.now()/new Date() on its clock path — fake them too
  // or wall-clock leaks into advance dt and motion measurements drift run to run.
  const __RealDate = Date;
  window.Date = class extends __RealDate {
    constructor(...a){ super(...(a.length ? a : [window.__fakeNow])); }
    static now(){ return window.__fakeNow; }
  };
  window.requestAnimationFrame = cb => { window.__rafQueue.push(cb); return 1; };
  window.cancelAnimationFrame = () => {};
  // drawFrame reads document.timeline.currentTime (real wall clock) as its
  // frame time — fake it or every advance dt is nondeterministic.
  try {
    Object.defineProperty(Document.prototype, 'timeline', {
      configurable: true,
      get: () => ({ currentTime: window.__fakeNow }),
    });
  } catch (e) {}
  window.__pump = n => { for (let i=0;i<n;i++){ window.__fakeNow += window.__DT;
    const q=window.__rafQueue; window.__rafQueue=[];
    (window.__cbCounts=window.__cbCounts||[]).push(q.length);
    for (const cb of q) cb(window.__fakeNow);
    window.__endBadgeTick?.();
    // Sample after the callbacks, before any inputs for the next tick or
    // the final zero-delta redraw. This leaves the runtime clock untouched.
    if (${Boolean(seriesDir)}) {
      const keep = ${JSON.stringify(captures || null)};
      (window.__frames ||= []).push(!keep || keep.includes(window.__cbCounts.length)
        ? document.querySelector('canvas').toDataURL() : null);
    }
  } };
</script>
<script src="/node_modules/${player(m)}/rive.js"></script>
<script>
window.__ready = (async () => {
  const params = new URLSearchParams(location.search);
  const tick = parseInt(params.get('tick')||'1');
  const w = parseInt(params.get('w') || params.get('size') || '500');
  const h = parseInt(params.get('h') || params.get('size') || '500');
  const canvas = document.createElement('canvas');
  canvas.width = w; canvas.height = h; canvas.style.display='block';
  document.body.appendChild(canvas);
  const { Rive, Layout, Fit, Alignment } = window.rive;
  // Use the WASM shipped with the same pinned package as the JS loader.
  window.rive.RuntimeLoader.setWasmUrl('/node_modules/${player(m)}/rive.wasm');
  const buf = await (await fetch('/fixture.riv')).arrayBuffer();
  return new Promise((res, rej) => {
    const r = new Rive({
      buffer: buf, canvas,
      ${process.env.RIVE_GPU_CANVAS === '1' && mod === 'rive_webgl' ? 'enableGPUCanvas: true,' : ''}
      ${ABPROP}
      ${SMPROP}
      autoplay: true, shouldDisableRiveListeners: true,
      layout: new Layout({ fit: Fit.Contain, alignment: Alignment.Center }),
      onLoad: () => {
        r.resizeDrawingSurfaceToCanvas();
        // Optional ViewModel binding. Without this the component list has no
        // data and Rive draws no rows -- which is exactly the ambiguity for
        // component_list_default_state_machine.
        if (params.get('bind') === '1') {
          try {
            // Bind by artboard name if possible, else the first ViewModel.
            // Hardcoding a VM name is how the dsm probe first read blank.
            const vmNames = ${JSON.stringify(VMNAME)} ? [${JSON.stringify(VMNAME)}, ${JSON.stringify(AB)}, 'Main', 'Default'] : [${JSON.stringify(AB)}, 'Main', 'Default'];
            // Candidates: name matches first (existing priority), then every VM
            // by index. Prefer the first whose instance exposes a list-typed
            // property — that is the ViewModel a component list actually binds.
            // A blind first-index pick starves clv (index0=ItemVM has no list;
            // the items live in Doc@idx1), which read as an empty list.
            const cands = []; const seen = new Set();
            const pushVm = (v) => { if (v && !seen.has(v)) { seen.add(v); cands.push(v); } };
            for (const n of vmNames) {
              try { pushVm(r.viewModelByName ? r.viewModelByName(n) : null); } catch (e) {}
              if (${JSON.stringify(VMNAME)} && cands.length) break;
            }
            const vmCount = r.viewModelCount ?? 64;
            for (let i = 0; i < vmCount; i++) { try { pushVm(r.viewModelByIndex ? r.viewModelByIndex(i) : null); } catch (e) { break; } }
            const instOf = (v) => { try { return (v.instanceByName && v.instanceByName('Default')) || (v.defaultInstance && v.defaultInstance()) || (v.instance && v.instance()) || (v.instanceByIndex && v.instanceByIndex(0)) || null; } catch (e) { return null; } };
            const hasListProp = (v) => { try { const ins = instOf(v); const ps = ins && ins.properties; return Array.isArray(ps) && ps.some(p => p && p.type === 'list'); } catch (e) { return false; } };
            let vm = ${JSON.stringify(VMNAME)} && cands.length ? cands[0] : null;
            if (!vm) for (const c of cands) { if (hasListProp(c)) { vm = c; break; } }
            if (!vm && cands.length) vm = cands[0];
            let inst = null;
            const instIdx = parseInt(${JSON.stringify(VMINST)} || '-1', 10);
            if (vm && ${JSON.stringify(VMINST)} === 'fresh') {
              inst = vm.instance();
              if (!inst) throw Error('Cannot create fresh view model');
            }
            if (vm && instIdx >= 0) {
              try { inst = vm.instanceByIndex ? vm.instanceByIndex(instIdx) : null; } catch (e) {}
            }
            if (vm && !inst) {
              try { inst = vm.instanceByName ? vm.instanceByName('Default') : null; } catch (e) {}
              if (!inst) { try { inst = vm.defaultInstance ? vm.defaultInstance() : null; } catch (e) {} }
              if (!inst) { try { inst = vm.instance ? vm.instance() : null; } catch (e) {} }
            }
            if (inst) { r.bindViewModelInstance(inst); window.__bound = true; window.__boundInst = inst; }
            else window.__bound = 'no-instance(vm=' + !!vm + ')';
            if (params.get('vmdbg') === '1') {
              const d = [];
              for (let i = 0; i < 8; i++) {
                try {
                  const v = r.viewModelByIndex ? r.viewModelByIndex(i) : null;
                  if (!v) break;
                  let inames = '?';
                  try { inames = JSON.stringify(v.instanceNames); } catch (e) {}
                  d.push('vm' + i + '=' + (v.name || '?') + ' insts=' + inames);
                } catch (e) { d.push('vm' + i + '=ERR'); break; }
              }
              try { d.push('picked.viewModelName=' + inst.viewModelName); } catch (e) {}
              try { d.push('picked.props=' + JSON.stringify((inst.properties || []).map(p => p && p.name))); } catch (e) { d.push('propsERR:' + e.message); }
              window.__smLog = window.__smLog || [];
              window.__smLog.push('VMDBG:' + d.join(' | '));
            }
          } catch (e) { window.__bound = 'err:' + e.message; }
        }
        // Optional observation only. Log actual elapsed seconds passed by
        // the pinned runtime, including zero-time initialization and redraws.
        if (${process.env.RIVE_TRACE_CLOCK === '1'}) {
          window.__clockTrace = [];
          for (const [players, method] of [[r.animator.stateMachines, 'advanceAndApply'], [r.animator.animations, 'advance']]) {
            players.forEach((player, index) => {
              const advance = player[method];
              player[method] = function(dt, ...rest) {
                window.__clockTrace.push({method, index, ms: window.__fakeNow, dt});
                const result = advance.call(this, dt, ...rest);
                if (${process.env.RIVE_TRACE_STATES === '1'} && method === 'advanceAndApply') {
                  window.__clockTrace.at(-1).changed = this.statesChanged;
                }
                return result;
              };
            });
          }
        }
        // Staged pump: apply SM inputs at their scheduled ticks so listener
        // -> boolean/trigger paths are exercised deterministically.
        const sched = ${JSON.stringify(INPUTS)};
        window.__smLog = window.__smLog || [];
        const smInputs = () => {
          const out = [];
          try {
            const names = r.stateMachineNames || [];
            for (const n of names) { try { out.push(...(r.stateMachineInputs(n) || [])); } catch (e) {} }
          } catch (e) {}
          if (!out.length) {
            try { const v = r.stateMachineInputs; if (typeof v === 'function') out.push(...(v.call(r, '') || [])); } catch (e) {}
          }
          return out;
        };
        let cur = 0;
        if (sched.length) { window.__pump(1); cur = 1; } // SM inputs populate on first advance; no schedule -> identical to old single pump
        if (sched.length) {
          const diag = {};
          for (const k of ['stateMachineInputs','stateMachines','stateMachine','artboard']) {
            try { const v = r[k]; diag[k] = typeof v === 'function' ? 'fn' : (Array.isArray(v) ? 'arr['+v.length+']' : (v && typeof v === 'object' ? 'obj{'+Object.keys(v).slice(0,12).join(',')+'}' : String(v))); } catch (e) { diag[k] = 'ERR'; }
          }
          try { const smi = smInputs(); window.__smLog.push('AVAIL:' + smi.map(i => i.name).join(',') + ' | DIAG:' + JSON.stringify(diag)); }
          catch (e) { window.__smLog.push('AVAIL-ERR:' + e.message); }
        }
        for (const ev of sched) {
          if (ev.tick > tick) break;
          if (ev.tick > cur) { window.__pump(ev.tick - cur); cur = ev.tick; }
          if (ev.vm) {
            // vm:name@tick — fire a ViewModelInstanceTrigger on the bound
            // instance. The fire bumps the instance's change sequence; every
            // state machine bound through it sees the pending change on its
            // next advance (per-SMI consumption in rive-cpp).
            try {
              const bi = window.__boundInst;
              if (!ev.fire) {
                if (typeof ev.value === 'boolean') {
                  const flag = bi.boolean(ev.name);
                  if (!flag) throw Error('Unknown Boolean property');
                  flag.value = ev.value;
                  window.__smLog.push('vm:' + ev.name + '@' + ev.tick + '=' + ev.value);
                  continue;
                }
                const property = bi.artboard(ev.name);
                const board = r.getBindableArtboard(ev.value);
                if (!property || !board) throw Error('Unknown artboard property or local board');
                property.value = board;
                window.__smLog.push('vm:' + ev.name + '@' + ev.tick + '=' + ev.value);
                continue;
              }
              const vt = bi && bi.trigger ? bi.trigger(ev.name) : null;
              if (vt && vt.trigger) { vt.trigger(); window.__smLog.push('vm:' + ev.name + '@' + ev.tick + '=fire'); }
              else {
                let diag = '';
                try {
                  const ps = bi && bi.properties ? bi.properties : [];
                  diag = 'props=' + ps.map(p => (p && (p.name || p.path || '?')) + ':' + (p && p.type)).join(',');
                  const t2 = bi && bi.trigger ? bi.trigger('show') : 'noapi';
                  diag += ' direct=' + JSON.stringify(t2 && t2.name !== undefined ? t2.name : (t2 ? 'obj' : t2));
                } catch (e) { diag = 'diagerr:' + e.message; }
                window.__smLog.push('MISSING-VM:' + ev.name + ' ' + diag);
              }
            } catch (e) { window.__smLog.push('ERR-VM:' + ev.name + ':' + e.message); }
            continue;
          }
          // Match the player's listener dispatch after coordinate conversion.
          const pointer = {pointerdown:'pointerDown', pointermove:'pointerMove',
                           pointerup:'pointerUp', pointerexit:'pointerExit'}[ev.name];
          if (typeof pointer === 'string' && typeof ev.value === 'string') {
            const [x, y, id = 0] = ev.value.split(',').map(Number);
            const machines = r.animator.stateMachines;
            if (!machines.length || !Number.isFinite(x + y + id)) throw Error('Invalid pointer input');
            for (const machine of machines) machine.instance[pointer](x, y, id);
            window.__smLog.push(ev.name + '@' + ev.tick + '=' + ev.value);
            continue;
          }
          const inp = smInputs().find(i => i.name === ev.name);
          if (!inp) { window.__smLog.push('MISSING:' + ev.name + ' avail=' + smInputs().map(i => i.name).join(',')); continue; }
          try {
            if (ev.fire) inp.fire(); else inp.value = ev.value;
            window.__smLog.push(ev.name + '@' + ev.tick + '=' + (ev.fire ? 'fire' : String(ev.value)));
          } catch (e) { window.__smLog.push('ERR:' + ev.name + ':' + e.message); }
        }
        if (tick > cur) window.__pump(tick - cur);
        // A capture redraw stays at the last pumped timestamp. Rive computes
        // elapsed time from draw(time). Omitting time feeds NaN to advance
        // and WebGL returns the first reset_phase pose at every sampled tick.
        window.__redraw = () => {
          r.draw(window.__fakeNow);
          window.__endBadgeTick?.(true);
        };
        if (!${pumpOnly}) window.__redraw();
        res('ok');
      },
      onLoadError: (e) => rej(new Error(JSON.stringify(e))),
    });
  });
})();
</script></body></html>`;

const MIME = { '.js': 'text/javascript', '.wasm': 'application/wasm', '.json': 'application/json' };
const server = http.createServer((req, res) => {
  const u = new URL(req.url, 'http://x');
  if (u.pathname === '/favicon.ico') {
    res.writeHead(204);
    return res.end();
  }
  if (u.pathname === '/') {
    res.writeHead(200, { 'content-type': 'text/html' });
    return res.end(PAGE(mod));
  }
  if (u.pathname === '/fixture.riv') {
    res.writeHead(200, { 'content-type': 'application/octet-stream' });
    return res.end(fs.readFileSync(FIXTURE));
  }
  const p = path.join(ROOT, decodeURIComponent(u.pathname));
  if (!p.startsWith(ROOT) || !fs.existsSync(p) || fs.statSync(p).isDirectory()) {
    res.writeHead(404); return res.end('no');
  }
  res.writeHead(200, { 'content-type': MIME[path.extname(p)] || 'application/octet-stream' });
  fs.createReadStream(p).pipe(res);
});
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const port = server.address().port;

// The texture diagnostic requests a second WebGL run on the system GPU.
// Never silently accept a software fallback as the hardware reference.
const metalReference = process.argv[8] === '--angle-metal';
const browser = await chromium.launch({
  executablePath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  headless: true,
  args: metalReference ? ['--use-gl=angle', '--use-angle=metal'] :
    ['--use-gl=angle', '--use-angle=swiftshader', '--enable-unsafe-swiftshader', '--disable-gpu-sandbox'],
});
const page = await browser.newPage({ viewport: { width: W, height: H } });
if (metalReference) {
  await page.addInitScript(trace => {
    let last, previous;
    function readSource(gl, image) {
      const prev = gl.getParameter(gl.READ_FRAMEBUFFER_BINDING);
      const fb = gl.createFramebuffer();
      try {
        gl.bindFramebuffer(gl.READ_FRAMEBUFFER, fb);
        gl.framebufferTexture2D(gl.READ_FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, image, 0);
        if (gl.checkFramebufferStatus(gl.READ_FRAMEBUFFER) !== gl.FRAMEBUFFER_COMPLETE)
          throw Error('Missing badge texture');
        const bytes = new Uint8Array(175 * 175 * 4);
        gl.readPixels(0, 0, 175, 175, gl.RGBA, gl.UNSIGNED_BYTE, bytes);
        return bytes;
      } finally {
        gl.bindFramebuffer(gl.READ_FRAMEBUFFER, prev);
        gl.deleteFramebuffer(fb);
      }
    }
    function shaderInputs(gl) {
      const program = gl.getParameter(gl.CURRENT_PROGRAM);
      if (gl.getProgramParameter(program, gl.ACTIVE_UNIFORM_BLOCKS) !== 1)
        throw Error('Expected a single PerlinWave uniform block');
      const slot = gl.getActiveUniformBlockParameter(program, 0, gl.UNIFORM_BLOCK_BINDING);
      const buffer = gl.getIndexedParameter(gl.UNIFORM_BUFFER_BINDING, slot);
      const offset = gl.getIndexedParameter(gl.UNIFORM_BUFFER_START, slot);
      const prev = gl.getParameter(gl.UNIFORM_BUFFER_BINDING);
      try {
        const data = new Float32Array(4);
        gl.bindBuffer(gl.UNIFORM_BUFFER, buffer);
        gl.getBufferSubData(gl.UNIFORM_BUFFER, offset, data);
        return Array.from(data);
      } finally {
        gl.bindBuffer(gl.UNIFORM_BUFFER, prev);
      }
    }
    // Compare all RGBA bytes on the same texture across the callback boundary.
    const equal = (a, b) => a.every((x, i) => x === b[i]);
    if (trace) {
      window.__badgeTrace = [];
      window.__endBadgeTick = (redraw = false) => {
        const after = readSource(last.gl, last.image);
        window.__badgeTrace.push({
          tick: window.__cbCounts.length, redraw, draws: window.__badge.length,
          uniforms: last.uniforms, sourceEmpty: !last.bytes.some(Boolean),
          endEmpty: !after.some(Boolean), changed: !equal(last.bytes, after),
          sameTexture: previous && previous.image === last.image,
          matchesPreviousEnd: previous && equal(previous.bytes, last.bytes),
        });
        previous = {image: last.image, bytes: after};
      };
    }
    const proto = WebGL2RenderingContext.prototype;
    const draw = proto.drawArrays;
    proto.drawArrays = function(...args) {
      const result = draw.apply(this, args);
      if (args[0] !== this.TRIANGLE_STRIP || args[2] !== 4 ||
          this.getParameter(this.VIEWPORT)[2] !== 175) return result;
      const ext = this.getExtension('WEBGL_debug_renderer_info');
      window.__driver = ext && this.getParameter(ext.UNMASKED_RENDERER_WEBGL);
      // Inspect the actual texture bound at the tutorial's draw. Restore
      // the read framebuffer and texture unit before Rive resumes.
      const active = this.getParameter(this.ACTIVE_TEXTURE);
      try {
        this.activeTexture(this.TEXTURE0);
        const image = this.getParameter(this.TEXTURE_BINDING_2D);
        const bytes = readSource(this, image);
        (window.__badge ||= []).push(bytes.some(Boolean));
        if (trace) last = {gl: this, image, bytes, uniforms: shaderInputs(this)};
      } finally {
        this.activeTexture(active);
      }
      return result;
    };
  }, process.env.RIVE_TRACE_BADGE === '1');
}
const errors = [];
page.on('pageerror', (e) => errors.push(String(e)));
page.on('console', (m) => { if (m.type() === 'error' || process.env.RIVE_DEBUG) errors.push(m.type()+': '+m.text()); });

await page.goto(`http://127.0.0.1:${port}/?tick=${tick}&w=${W}&h=${H}&bind=${process.env.BIND_VM === '1' ? 1 : 0}${process.env.VMDBG === '1' ? '&vmdbg=1' : ''}`, { waitUntil: 'load' });
let ready;
try {
  ready = await page.evaluate(() => Promise.race([
    window.__ready, new Promise(resolve => setTimeout(() => resolve('timeout'), 60000)),
  ]));
} catch (e) {
  ready = String(e).split('\n')[0];
}
if (ready !== 'ok') {
  console.error('not ready:', ready, errors.slice(0, 3));
  // Exit 3 is reserved for a valid transparent frame written below.
  await browser.close(); server.close(); process.exit(5);
}

// Prefer the canvas's own pixels; fall back to a composited screenshot when a
// WebGL context has no preserveDrawingBuffer (toDataURL then returns blank).
// A WebGL context created without preserveDrawingBuffer returns a blank
// toDataURL, so composite instead: redraw, then screenshot the element.
const viaShot = mod === 'rive_webgl' && !pumpOnly;
let buf;
if (pumpOnly) {
  // Readback inside the pump precedes WebGL buffer discard. A redraw
  // even with dt=0 changes the pose of oneshotblend on WebGL 2.37.0.
  const last = await page.evaluate(() => window.__frames.at(-1));
  buf = Buffer.from(last.split(',')[1], 'base64');
} else if (viaShot) {
  await page.evaluate(() => window.__redraw && window.__redraw());
  buf = await page.locator('canvas').screenshot({ omitBackground: true });
} else {
  buf = Buffer.from((await page.evaluate(() => document.querySelector('canvas').toDataURL('image/png'))).split(',')[1], 'base64');
}
// Blank guard on the ACTUAL BYTES we are about to write. The old harness wrote
// fully transparent PNGs and exited 0, and every consumer downstream treated
// them as references. Copying a WebGL canvas into a 2D context returns blank
// (no preserveDrawingBuffer), so decode the captured PNG instead.
let stats = { maxA: 0, nonEmpty: 0 };
try {
  const png = PNG.sync.read(buf);
  for (let i = 3; i < png.data.length; i += 4) {
    const a = png.data[i];
    if (a > stats.maxA) stats.maxA = a;
    if (a > 0) stats.nonEmpty++;
  }
} catch (e) {
  console.error('CAPTURE UNDECODABLE: ' + e.message);
  await browser.close(); server.close();
  process.exit(5);
}
// Even a blank capture needs the input log. A missed trigger and a
// successfully rendered transparent frame can otherwise look identical.
fs.writeFileSync(out, buf);
if (seriesDir) {
  const frames = await page.evaluate(() => window.__frames);
  if (frames.length !== tick) throw new Error('Missing browser frames');
  frames.forEach((data, i) => data && fs.writeFileSync(path.join(seriesDir, 'tick-' + (i+1) + '.png'),
    Buffer.from(data.split(',')[1], 'base64')));
}
const bound = await page.evaluate(() => window.__bound || false);
const smLog = await page.evaluate(() => window.__smLog || []).catch(() => []);
const cbCounts = await page.evaluate(() => window.__cbCounts || []).catch(() => []);
if (process.env.RIVE_TRACE_CLOCK === '1') {
  console.error('CLOCK ' + JSON.stringify(await page.evaluate(() => window.__clockTrace)));
}
const probe = metalReference ? await page.evaluate(() => ({
  driver: window.__driver, badge: window.__badge,
  trace: window.__badgeTrace, clock: window.__clockTrace,
})) : {};
console.log(JSON.stringify({ ...probe, mod, version: versions[mod], tick, size: `${W}x${H}`, out, ab: AB, sm: SM, bound, viaScreenshot: viaShot, alphaMax: stats.maxA, nonEmptyPx: stats.nonEmpty, smLog, cbCounts, errors: errors.slice(0, 2) }));
// A rejected script can leave a transparent, otherwise valid PNG.
const failed = errors.some(message => message.includes("ScriptAsset doesn't have a generator function"));
if (failed) console.error('Script initialization failed:', errors);
const blank = stats.maxA === 0 || stats.nonEmpty === 0;
if (blank) {
  console.error(`BLANK RENDER: ${mod} tick=${tick} size=${W}x${H} ab=${AB} sm=${SM} alphaMax=${stats.maxA}`);
}
await browser.close();
server.close();
process.exit(failed ? 5 : blank ? 3 : 0);
