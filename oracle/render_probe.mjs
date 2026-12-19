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
import { chromium } from 'playwright-core';
import { PNG } from 'pngjs';

const [mod, tickArg, out, sizeArg, abArg, smArg] = process.argv.slice(2);
const tick = parseInt(tickArg, 10);
// sizeArg is WxH (e.g. "420x300") or a single int (square). Rendering the
// canvas at the artboard's natural size removes the letterbox/scale artifact
// that otherwise confounds non-square artboards.
const [wArg, hArg] = (sizeArg || '500').split('x');
const W = parseInt(wArg, 10);
const H = parseInt(hArg || wArg, 10);
const ROOT = '/tmp/rive_oracle';
const EXPECTED = process.env.RIVE_EXPECT || '2.37.0';
const versions = {};
for (const m of ['rive_canvas', 'rive_webgl']) {
  try { versions[m] = JSON.parse(fs.readFileSync(`${ROOT}/node_modules/${m}/package.json`)).version; }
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
const SM = smArg === undefined ? 'State Machine 1' : smArg;
const VMNAME = process.env.RIVE_VM || '';
const VMINST = process.env.RIVE_VM_INST || '';
// SM input schedule: RIVE_INPUTS="Hover:true@5;Row@10;Speed:2.5@3"
//   name:value@tick -> set input.value at pump step tick
//   name@tick       -> fire() a trigger input at pump step tick
const INPUTS = (process.env.RIVE_INPUTS || '').split(';').map(s => s.trim()).filter(Boolean).map(s => {
  const m = s.match(/^([^:@]+)(?::([^@]*))?@(-?\d+)$/);
  if (!m) throw new Error(`RIVE_INPUTS bad entry: ${s}`);
  const raw = m[2];
  let value = raw;
  if (raw !== undefined) {
    if (raw === 'true') value = true; else if (raw === 'false') value = false;
    else if (raw !== '' && !isNaN(Number(raw))) value = Number(raw);
  }
  return { name: m[1], value, fire: raw === undefined, tick: parseInt(m[3], 10) };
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
    for (const cb of q) cb(window.__fakeNow); } };
</script>
<script src="/node_modules/${m}/rive.js"></script>
<script>
(async () => {
  const params = new URLSearchParams(location.search);
  const tick = parseInt(params.get('tick')||'1');
  const w = parseInt(params.get('w') || params.get('size') || '500');
  const h = parseInt(params.get('h') || params.get('size') || '500');
  const canvas = document.createElement('canvas');
  canvas.width = w; canvas.height = h; canvas.style.display='block';
  document.body.appendChild(canvas);
  const { Rive, Layout, Fit, Alignment } = window.rive;
  const buf = await (await fetch('/fixture.riv')).arrayBuffer();
  window.__ready = new Promise((res, rej) => {
    const r = new Rive({
      buffer: buf, canvas,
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
            // property — that is the ViewModel a component list binds. Blind
            // first-index pick starves clv (index0=ItemVM has no list; the
            // items live in Doc@idx1).
            const cands = []; const seen = new Set();
            const pushVm = (v) => { if (v && !seen.has(v)) { seen.add(v); cands.push(v); } };
            for (const n of vmNames) { try { pushVm(r.viewModelByName ? r.viewModelByName(n) : null); } catch (e) {} }
            for (let i = 0; i < 64; i++) { try { pushVm(r.viewModelByIndex ? r.viewModelByIndex(i) : null); } catch (e) { break; } }
            const instOf = (v) => { try { return (v.instanceByName && v.instanceByName('Default')) || (v.defaultInstance && v.defaultInstance()) || (v.instance && v.instance()) || (v.instanceByIndex && v.instanceByIndex(0)) || null; } catch (e) { return null; } };
            const hasListProp = (v) => { try { const ins = instOf(v); const ps = ins && ins.properties; return Array.isArray(ps) && ps.some(p => p && p.type === 'list'); } catch (e) { return false; } };
            let vm = null;
            for (const c of cands) { if (hasListProp(c)) { vm = c; break; } }
            if (!vm && cands.length) vm = cands[0];
            let inst = null;
            const instIdx = parseInt(${JSON.stringify(VMINST)} || '-1', 10);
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
          } catch (e) { window.__bound = 'err:' + e.message; }
        }
        try {
          const pb={};
          pb.vmNames=[]; try{for(let i=0;i<64;i++){const v=r.viewModelByIndex? r.viewModelByIndex(i):null; if(!v)break; pb.vmNames.push(v.name||('?'+i));}}catch(e){pb.vmE=String(e)}
          let bvm=window.__boundInst||null;
          if(bvm){pb.bMeths=[]; try{for(const k of Object.getOwnPropertyNames(Object.getPrototypeOf(bvm)||{}))pb.bMeths.push(k);}catch(e){}
            pb.propsArr=[];
            try{
              const P=bvm.properties;
              pb.propsIsArr=Array.isArray(P);
              for(let i=0;i<Math.min((P||[]).length,20);i++){
                const d={i};
                try{
                  const p=P[i];
                  for(const k of Object.keys(p||{})){ try{const v=p[k]; d[k]=(v&&typeof v==='object')?('[obj '+Object.prototype.toString.call(v)+']'):String(v).slice(0,60);}catch(e){d[k]='?';} }
                }catch(e){d.err=String(e).slice(0,50)}
                pb.propsArr.push(d);
              }
              // try typed accessors on each discovered property name
              pb.lists=[];
              for(const pd of pb.propsArr){
                const nm=pd.name||pd.propertyName||pd.n;
                if(!nm) continue;
                for(const acc of ['list','propertyFromPath']){
                  try{
                    const lv = acc==='list' ? bvm.list(nm) : bvm.propertyFromPath(nm);
                    if(lv){ const dd={nm,acc,t:typeof lv}; for(const m of ['count','length','size','items']){try{if(lv[m]!==undefined)dd[m]=(typeof lv[m]==='function'?lv[m]():lv[m]);}catch(e){}} if(lv.items&&typeof lv.items==='function'){try{dd.nItems=lv.items().length;}catch(e){}} pb.lists.push(dd);}
                  }catch(e){}
                }
              }
            }catch(e){pb.propsErr=String(e).slice(0,80)}
          }
          pb.allVm=[];
          try{
            for(let i=0;i<64;i++){
              let vmx=null; try{vmx=r.viewModelByIndex?r.viewModelByIndex(i):null;}catch(e){break;} if(!vmx)break;
              const vd={i,nm:vmx.name||('?'+i)};
              try{const ips=vmx.instances?vmx.instances():(vmx.instance? [vmx.instance()]:[]); vd.nInst=(ips||[]).length;
                vd.insts=[];
                for(let j=0;j<Math.min((ips||[]).length,8);j++){
                  const ins=ips[j]; const id={j};
                  try{const pp=ins.properties||[]; id.props=(pp||[]).map(p=>p.name+':'+p.type).slice(0,12); id.nProps=(pp||[]).length;}catch(e){id.perr=String(e).slice(0,40)}
                  vd.insts.push(id);
                }
              }catch(e){vd.ierr=String(e).slice(0,50)}
              pb.allVm.push(vd);
            }
          }catch(e){pb.allVmErr=String(e).slice(0,60)}
          window.__probe=pb;
        }catch(e){window.__probe='PERR:'+e.message;}
        // Staged pump: apply SM inputs at their scheduled ticks so listener
        // -> boolean/trigger paths are exercised deterministically.
        const sched = ${JSON.stringify(INPUTS)};
        window.__smLog = [];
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
          const inp = smInputs().find(i => i.name === ev.name);
          if (!inp) { window.__smLog.push('MISSING:' + ev.name + ' avail=' + smInputs().map(i => i.name).join(',')); continue; }
          try {
            if (ev.fire) inp.fire(); else inp.value = ev.value;
            window.__smLog.push(ev.name + '@' + ev.tick + '=' + (ev.fire ? 'fire' : String(ev.value)));
          } catch (e) { window.__smLog.push('ERR:' + ev.name + ':' + e.message); }
        }
        if (tick > cur) window.__pump(tick - cur);
        r.draw(); window.__redraw = () => r.draw(); res('ok');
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

const browser = await chromium.launch({
  executablePath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  headless: true,
  args: ['--use-gl=angle', '--use-angle=swiftshader', '--enable-unsafe-swiftshader', '--disable-gpu-sandbox'],
});
const page = await browser.newPage({ viewport: { width: W, height: H } });
const errors = [];
page.on('pageerror', (e) => errors.push(String(e)));
page.on('console', (m) => { if (m.type() === 'error' || process.env.RIVE_DEBUG) errors.push(m.type()+': '+m.text()); });

await page.goto(`http://127.0.0.1:${port}/?tick=${tick}&w=${W}&h=${H}&bind=${process.env.BIND_VM === '1' ? 1 : 0}`, { waitUntil: 'load' });
let ready;
try {
  ready = await page.evaluate(() => window.__ready, { timeout: 60000 });
} catch (e) {
  ready = 'timeout';
}
if (ready !== 'ok') {
  console.error('not ready:', ready, errors.slice(0, 3));
  await browser.close(); server.close(); process.exit(3);
}

// Prefer the canvas's own pixels; fall back to a composited screenshot when a
// WebGL context has no preserveDrawingBuffer (toDataURL then returns blank).
// A WebGL context created without preserveDrawingBuffer returns a blank
// toDataURL, so composite instead: redraw, then screenshot the element.
const viaShot = mod === 'rive_webgl';
let buf;
if (viaShot) {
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
if (stats.maxA === 0 || stats.nonEmpty === 0) {
  console.error(`BLANK RENDER: ${mod} tick=${tick} size=${W}x${H} ab=${AB} sm=${SM} alphaMax=${stats.maxA}`);
  await browser.close(); server.close();
  process.exit(3);
}
fs.writeFileSync(out, buf);
const bound = await page.evaluate(() => window.__bound || false);
const smLog = await page.evaluate(() => window.__smLog || []).catch(() => []);
const cbCounts = await page.evaluate(() => window.__cbCounts || []).catch(() => []);
const probe = await page.evaluate(() => window.__probe || null).catch(() => null);
console.log(JSON.stringify({ mod, version: versions[mod], tick, size: `${W}x${H}`, out, ab: AB, sm: SM, bound, viaScreenshot: viaShot, alphaMax: stats.maxA, nonEmptyPx: stats.nonEmpty, smLog, cbCounts, probe, errors: errors.slice(0, 2) }));
await browser.close();
server.close();
process.exit(0);
