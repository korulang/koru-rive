// browser_bench — per-frame wall-time benchmark of the OFFICIAL Rive web
// runtimes (rive_canvas Canvas2D / rive_webgl WebGL2), same pinned packages
// and fake-clock pump discipline as render_browser.mjs.
//
//   node browser_bench.mjs <mod> <frames> <warmup> [ab]
//     mod: rive_canvas | rive_webgl
//   env: RIVE_FIXTURE (required), RIVE_VM, RIVE_VM_INST, BIND_VM=1,
//        RIVE_INPUTS (same grammar as render_browser.mjs),
//        RIVE_BROWSER_GPU=1 -> ANGLE/Metal args (default: swiftshader,
//        matching the correctness harness's deterministic GL)
//
// Method (recorded in output JSON):
//   * RAF + performance.now + Date + document.timeline are faked BEFORE the
//     runtime loads, so advance dt is exactly 33.33ms per step — identical
//     motion to the koru bench and the correctness refs.
//   * The runtime's own RAF callback does advance+apply+draw+submit; we wall-
//     time each callback with the REAL clock (stashed before faking). That
//     callback time IS the product frame cost — what a player pays per vsync.
//   * GPU completion is not awaited (gl.finish never called): WebGL submits
//     command buffers asynchronously, same convention as vsync budgeting.
//     Under swiftshader everything is synchronous anyway.
//   * Harness overhead: one page.evaluate round-trip per run (batched loop
//     inside the page) — sub-ms, amortized over `frames` samples.
//   * warmup pumps are untimed (JIT/alloc warmup); steady state = frames.
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';

const [mod, framesArg, warmupArg, abArg] = process.argv.slice(2);
const FRAMES = parseInt(framesArg || '320', 10);
const WARMUP = parseInt(warmupArg || '10', 10);
const [wArg, hArg] = (process.env.BENCH_SIZE || '500').split('x');
const W = parseInt(wArg, 10);
const H = parseInt(hArg || wArg, 10);
const localPackages = fileURLToPath(new URL('./comparison/', import.meta.url));
const ROOT = path.resolve(process.env.RIVE_ORACLE_ROOT ||
  (fs.existsSync(path.join(localPackages, 'node_modules/rive_canvas/package.json')) ? localPackages : '/tmp/rive_oracle'));
const require = createRequire(path.join(ROOT, 'package.json'));
const { chromium } = require('playwright-core');
const EXPECTED = process.env.RIVE_EXPECT || '2.37.0';
const player = m => EXPECTED === '2.57.0' && ROOT === path.resolve(localPackages) ? m + '_257' : m;
const versions = {};
for (const m of ['rive_canvas', 'rive_webgl']) {
  try { versions[m] = JSON.parse(fs.readFileSync(`${ROOT}/node_modules/${player(m)}/package.json`)).version; }
  catch (e) { versions[m] = 'MISSING'; }
}
if (versions.rive_canvas !== versions.rive_webgl) {
  console.error(`REFUSING: backends are different versions (${versions.rive_canvas} vs ${versions.rive_webgl})`);
  process.exit(4);
}
if (EXPECTED !== 'any' && versions[mod] !== EXPECTED) {
  console.error(`REFUSING: ${mod} is ${versions[mod]}, expected ${EXPECTED}`);
  process.exit(4);
}
const FIXTURE = process.env.RIVE_FIXTURE;
if (!FIXTURE || !fs.existsSync(FIXTURE)) {
  console.error('RIVE_FIXTURE required and must exist');
  process.exit(2);
}
const AB = abArg || process.env.RIVE_AB || 'Main';
const VMNAME = process.env.RIVE_VM || '';
const VMINST = process.env.RIVE_VM_INST || '';
const BIND = process.env.BIND_VM === '1' ? '1' : '';
const GPU = process.env.RIVE_BROWSER_GPU === '1';
// drive=raf: wall-time the runtime's own RAF callbacks (autoplay path —
//   static scenes self-throttle to ~zero draws, that IS the product idle).
// drive=manual: autoplay off; each step bumps fakeNow then r.draw(t) —
//   the runtime's own advance+draw entry — forcing every frame to measure
//   production cost, matching the koru ledger's forced-frame model.
const DRIVE = process.env.BENCH_DRIVE || 'manual';
// BENCH_SYNC=finish|readpixels bills GPU completion inside the timed
// window — koru's render_us includes waitUntilCompleted, the RAF callback
// alone does not. finish() waits for GL completion; readpixels forces a
// 1px CPU readback (stronger serialization).
const SYNC = process.env.BENCH_SYNC || '';
// SM input schedule — identical grammar/semantics to render_browser.mjs.
const sched = (process.env.RIVE_INPUTS || '').split(';').map(s => s.trim()).filter(Boolean).map(s => {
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

const PAGE = `<!doctype html><html><body style="margin:0;background:transparent">
<script>
  // Stash the REAL clock before faking — bench wall-times come from this.
  window.__realNow = performance.now.bind(performance);
  window.__rafQueue=[]; window.__fakeNow=0; window.__DT=1000/30;
  performance.now = () => window.__fakeNow;
  const __RealDate = Date;
  window.Date = class extends __RealDate {
    constructor(...a){ super(...(a.length ? a : [window.__fakeNow])); }
    static now(){ return window.__fakeNow; }
  };
  window.requestAnimationFrame = cb => { window.__rafQueue.push(cb); return 1; };
  window.cancelAnimationFrame = () => {};
  // GPU-drain billing (BENCH_SYNC): finish() waits for submitted GL work;
  // readpixels additionally forces a 1px readback — both serialize the
  // pipeline like koru's waitUntilCompleted.
  window.__gpuSync = (() => {
    const mode = ${JSON.stringify(SYNC)};
    if (!mode) return null;
    let gl = null, px = null;
    return () => {
      if (!gl) {
        const c = document.querySelector('canvas');
        gl = c && (c.getContext('webgl2') || c.getContext('webgl'));
        px = new Uint8Array(4);
        if (!gl) return;
      }
      if (mode === 'readpixels') {
        gl.readPixels(0, 0, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, px);
      } else {
        gl.finish();
      }
    };
  })();
  try {
    Object.defineProperty(Document.prototype, 'timeline', {
      configurable: true,
      get: () => ({ currentTime: window.__fakeNow }),
    });
  } catch (e) {}
  // One step = advance fake clock by one 33.33ms frame, then either run
  // queued RAF callbacks (drive=raf) or call the runtime's own draw entry
  // (drive=manual). Wall-times each unit of work with the real clock.
  window.__benchStep = () => {
    window.__fakeNow += window.__DT;
    const out = [];
    if (window.__driveManual) {
      window.__rafQueue = []; // drop self-scheduled RAF duplicates — we drive
      const t0 = window.__realNow();
      window.__rive.draw(window.__fakeNow);
      // canvas2d backend queues ctx calls into renderer.I; the RAF
      // multiplexer's post-callback hook (resolveAnimationFrame -> module-
      // scoped drain) executes them — NOT exported on window.rive. Manual
      // drive must execute the same queue or it measures queue-building
      // only. splice+run is exactly what the runtime drain does per frame.
      if (window.__modCanvas) {
        const q = window.__rive.renderer.I.splice(0, window.__rive.renderer.I.length);
        for (const f of q) { try { f(); } catch (e) {} }
        window.__drainedCmds = (window.__drainedCmds || 0) + q.length;
      }
      if (window.__gpuSync) window.__gpuSync();
      out.push(window.__realNow() - t0);
      return out;
    }
    const q = window.__rafQueue; window.__rafQueue = [];
    for (const cb of q) {
      const t0 = window.__realNow();
      cb(window.__fakeNow);
      out.push(window.__realNow() - t0);
    }
    // GPU-drain billing: attribute the pipeline wait to the frame's last
    // callback (cbs/step ~1 for animated fixtures; documented approximation
    // for multi-callback steps).
    if (window.__gpuSync && out.length) {
      const t0 = window.__realNow();
      window.__gpuSync();
      out[out.length - 1] += window.__realNow() - t0;
    }
    return out;
  };
  window.__benchFrames = n => {
    const out = [];
    for (let i = 0; i < n; i++) out.push(...window.__benchStep());
    return out;
  };
</script>
<script src="/node_modules/${player(mod)}/rive.js"></script>
<script>
window.__ready = (async () => {
  const canvas = document.createElement('canvas');
  canvas.width = ${W}; canvas.height = ${H}; canvas.style.display='block';
  document.body.appendChild(canvas);
  const { Rive, Layout, Fit, Alignment } = window.rive;
  window.rive.RuntimeLoader.setWasmUrl('/node_modules/${player(mod)}/rive.wasm');
  const buf = await (await fetch('/fixture.riv')).arrayBuffer();
  return new Promise((res, rej) => {
    const r = new Rive({
      buffer: buf, canvas,
      ${GPU && mod === 'rive_webgl' ? 'enableGPUCanvas: true,' : ''}
      artboard: ${JSON.stringify(AB)},
      autoplay: true, shouldDisableRiveListeners: true,
      // manual drive forces every frame through the raster path
      // (koru renders unconditionally); raf drive keeps the product
      // default DrawOnChanged so static scenes report their true idle.
      ${DRIVE === 'manual' ? 'drawingOptions: window.rive.DrawOptimizationOptions.AlwaysDraw,' : ''}
      layout: new Layout({ fit: Fit.Contain, alignment: Alignment.Center }),
      onLoad: () => {
        window.__rive = r;
        window.__driveManual = ${JSON.stringify(DRIVE === 'manual')};
        window.__modCanvas = ${JSON.stringify(mod === 'rive_canvas')};
        r.resizeDrawingSurfaceToCanvas();
        // ViewModel binding (same candidate logic as render_browser.mjs).
        if (${JSON.stringify(BIND)} === '1') {
          try {
            const vmNames = ${JSON.stringify(VMNAME)} ? [${JSON.stringify(VMNAME)}, ${JSON.stringify(AB)}, 'Main', 'Default'] : [${JSON.stringify(AB)}, 'Main', 'Default'];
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
            if (vm && ${JSON.stringify(VMINST)} === 'fresh') { inst = vm.instance(); }
            if (vm && instIdx >= 0) { try { inst = vm.instanceByIndex ? vm.instanceByIndex(instIdx) : null; } catch (e) {} }
            if (vm && !inst) {
              try { inst = vm.instanceByName ? vm.instanceByName('Default') : null; } catch (e) {}
              if (!inst) { try { inst = vm.defaultInstance ? vm.defaultInstance() : null; } catch (e) {} }
              if (!inst) { try { inst = vm.instance ? vm.instance() : null; } catch (e) {} }
            }
            if (inst) { r.bindViewModelInstance(inst); window.__bound = true; }
            else window.__bound = 'no-instance(vm=' + !!vm + ')';
          } catch (e) { window.__bound = 'err:' + e.message; }
        }
        // SM input schedule — identical grammar/semantics to render_browser.
        const sched = ${JSON.stringify(sched)};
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
        if (sched.length) { window.__benchStep(); cur = 1; }
        for (const ev of sched) {
          if (ev.tick > ${FRAMES} + ${WARMUP}) break;
          if (ev.tick > cur) { for (let i = cur; i < ev.tick; i++) window.__benchStep(); cur = ev.tick; }
          if (ev.vm) {
            try {
              const bi = window.__boundInst;
              if (!ev.fire) {
                if (typeof ev.value === 'boolean') {
                  const flag = bi.boolean(ev.name);
                  if (!flag) throw Error('Unknown Boolean property');
                  flag.value = ev.value; window.__smLog.push('vm:' + ev.name + '=' + ev.value); continue;
                }
                const property = bi.artboard(ev.name);
                const board = r.getBindableArtboard(ev.value);
                if (!property || !board) throw Error('Unknown artboard property or local board');
                property.value = board; window.__smLog.push('vm:' + ev.name + '=' + ev.value); continue;
              }
              const vt = bi && bi.trigger ? bi.trigger(ev.name) : null;
              if (vt && vt.trigger) { vt.trigger(); window.__smLog.push('vm:' + ev.name + '=fire'); }
              else window.__smLog.push('MISSING-VM:' + ev.name);
            } catch (e) { window.__smLog.push('ERR-VM:' + ev.name + ':' + e.message); }
            continue;
          }
          const inp = smInputs().find(i => i.name === ev.name);
          if (!inp) { window.__smLog.push('MISSING:' + ev.name); continue; }
          try { if (ev.fire) inp.fire(); else inp.value = ev.value; window.__smLog.push(ev.name + '@' + ev.tick); }
          catch (e) { window.__smLog.push('ERR:' + ev.name + ':' + e.message); }
        }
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
  if (u.pathname === '/') {
    res.writeHead(200, { 'content-type': 'text/html' });
    return res.end(PAGE);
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

const browser = await chromium.launch({
  executablePath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  headless: true,
  args: GPU
    ? ['--use-gl=angle', '--use-angle=metal', '--enable-gpu', '--ignore-gpu-blocklist']
    : ['--use-gl=angle', '--use-angle=swiftshader', '--enable-unsafe-swiftshader', '--disable-gpu-sandbox'],
});
const page = await browser.newPage({ viewport: { width: W, height: H } });
page.on('console', () => {});
page.on('pageerror', (e) => console.error('PAGEERROR:', e.message));
await page.goto(`http://127.0.0.1:${port}/`, { waitUntil: 'load' });
await page.waitForFunction(() => window.__ready !== undefined, { timeout: 60000 });
const loadRes = await page.evaluate(() => window.__ready);
if (loadRes !== 'ok') { console.error('LOAD FAIL', loadRes); process.exit(3); }

// WebGL renderer string — proves which rasterizer actually ran.
let glRenderer = null;
try {
  glRenderer = await page.evaluate(() => {
    const c = document.createElement('canvas');
    const gl = c.getContext('webgl2') || c.getContext('webgl');
    if (!gl) return 'NO-WEBGL';
    const ext = gl.getExtension('WEBGL_debug_renderer_info');
    return ext ? gl.getParameter(ext.UNMASKED_RENDERER_WEBGL) : gl.getParameter(gl.RENDERER);
  });
} catch (e) { glRenderer = 'ERR:' + e.message; }

// Instrument the raster path before the timed loop — PIXEL_PROBE runs only
// (a per-frame wrapper on the hottest call must not tax timed rows).
// NOTE: only artboard.draw is patched — the canvas2d renderer is a Proxy
// whose set-trap queues ctx assignments; patching renderer methods
// corrupts the Canvas2D state machine.
if (process.env.PIXEL_PROBE === '1') await page.evaluate(() => {
  const r = window.__rive;
  window.__drawStats = { artboardDraw: 0 };
  try {
    const ad = r.artboard.draw.bind(r.artboard);
    r.artboard.draw = (...a) => { window.__drawStats.artboardDraw++; return ad(...a); };
  } catch (e) { window.__drawStats.err = String(e); }
});
// Untimed warmup, then one batched timed loop.
await page.evaluate((n) => { for (let i = 0; i < n; i++) window.__benchStep(); }, WARMUP);
const samples = await page.evaluate((n) => window.__benchFrames(n), FRAMES);
const smLog = await page.evaluate(() => window.__smLog || []);
const bound = await page.evaluate(() => window.__bound || null);
const drawStats = await page.evaluate(() => window.__drawStats || null);
// Canvas2d pixel probe: proves the raster actually landed (Canvas2D records
// ops async — wall time alone can't distinguish "drew" from "skipped").
// WebGL canvases read blank without preserveDrawingBuffer; probe is
// canvas-backend only.
let pixelProbe = null;
if (process.env.PIXEL_PROBE === '1' && mod === 'rive_canvas') {
  pixelProbe = await page.evaluate(() => {
    const c = document.querySelector('canvas');
    const g = c.getContext('2d');
    const d = g.getImageData(0, 0, c.width, c.height).data;
    const colors = new Set(); let lit = 0;
    for (let i = 0; i < d.length; i += 4 * 97) {
      const key = (d[i] << 16) | (d[i + 1] << 8) | d[i + 2];
      colors.add(key);
      if (d[i] + d[i + 1] + d[i + 2] > 30) lit++;
    }
    return { w: c.width, h: c.height, distinct_colors: colors.size,
             lit_samples: lit, total_samples: Math.ceil(d.length / 4 / 97) };
  });
  pixelProbe.runtime = await page.evaluate(() => {
    const r = window.__rive;
    const ren = r && r.renderer;
    const qlen = ren && ren.I ? ren.I.length : null;
    const rafType = window.rive && window.rive.resolveAnimationFrame
      ? typeof window.rive.resolveAnimationFrame : 'absent';
    return r ? { frameCount: r.frameCount, drawOptimization: r.drawOptimization,
                resolveAnimFrame: rafType,
                isPlaying: r.animator && r.animator.isPlaying,
                needsRedraw: r._needsRedraw,
                hasZeroSize: r._hasZeroSize,
                didChange: r.artboard ? r.artboard.didChange() : null,
                cmd_queue_len: qlen } : null;
  });
  // Canvas2d renderer queues ctx calls; if the queue is non-empty after the
  // bench, try the runtime's own drain first, then manual drain — proves
  // queued-vs-executed and whether resolveAnimationFrame is the drain.
  if (pixelProbe.runtime && pixelProbe.runtime.cmd_queue_len > 0) {
    pixelProbe.drain_probe = await page.evaluate(() => {
      const ren = window.__rive.renderer;
      const before = ren.I.length;
      let viaRuntime = null;
      try {
        if (window.rive.resolveAnimationFrame) window.rive.resolveAnimationFrame();
        viaRuntime = { called: true, queue_after: ren.I.length };
      } catch (e) { viaRuntime = { called: true, error: String(e), queue_after: ren.I.length }; }
      const q = ren.I.splice(0, ren.I.length);
      for (const f of q) { try { f(); } catch (e) {} }
      const c = document.querySelector('canvas');
      const g = c.getContext('2d');
      const d = g.getImageData(0, 0, Math.min(c.width, 400), Math.min(c.height, 400)).data;
      const colors = new Set(); let lit = 0;
      for (let i = 0; i < d.length; i += 4 * 13) {
        colors.add((d[i] << 16) | (d[i + 1] << 8) | d[i + 2]);
        if (d[i] + d[i + 1] + d[i + 2] > 30) lit++;
      }
      return { queue_before: before, via_runtime: viaRuntime,
               manual_executed: q.length, distinct_colors: colors.size, lit_samples: lit };
    });
    pixelProbe.drained = pixelProbe.drain_probe;
  }
}

await browser.close();
server.close();

const sorted = [...samples].sort((a, b) => a - b);
const q = (p) => sorted[Math.min(sorted.length - 1, Math.floor(sorted.length * p))];
const stats = {
  n: samples.length,
  min: sorted.length ? sorted[0] : null,
  p50: q(0.5), p90: q(0.9),
  mean: samples.length ? samples.reduce((a, b) => a + b, 0) / samples.length : null,
  max: sorted.length ? sorted[sorted.length - 1] : null,
};
// Per-frame-step cost assumes ~1 RAF callback per pump step; record the
// callback count so a runtime that batches differently stays honest.
const out = {
  mod, drive: DRIVE, frames: FRAMES, warmup: WARMUP, size: `${W}x${H}`,
  fixture: path.basename(FIXTURE), ab: AB, bind_vm: BIND === '1',
  runtime_version: versions[mod], gl_renderer: glRenderer,
  gpu_args: GPU, sync: SYNC || null,
  callbacks_per_step_avg: samples.length / Math.max(1, FRAMES),
  frame_ms: stats,
  samples_ms: samples,
  sm_log: smLog.slice(0, 50), bound, pixel_probe: pixelProbe,
  draw_stats: drawStats,
  method: (DRIVE === 'manual'
    ? 'manual drive: per step fakeNow += 33.33ms then r.draw(t) + canvas2d queue drain — runtime advance+draw+present entry, every frame forced '
    : 'RAF drive: wall time of each runtime RAF callback (autoplay path; static scenes self-throttle) ')
    + (SYNC ? `+ ${SYNC} GPU-drain billed in-window ` : 'GPU completion not awaited; ')
    + '; real clock; fake 33.33ms dt; one evaluate round-trip',
};
process.stdout.write(JSON.stringify(out, null, 1) + '\n');
