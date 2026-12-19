// Independent Rive browser probe. Uses only the npm packages in this folder.
import { chromium } from 'playwright-core';
import { PNG } from 'pngjs';
import { readFileSync, writeFileSync, mkdirSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { join } from 'node:path';

const [asset, out] = process.argv.slice(2);
if (!out) throw Error('Usage: node oneshot.mjs path/to/oneshotblend.riv output-directory');
const fixture = readFileSync(asset);
const hash = createHash('sha256').update(fixture).digest('hex');
if (hash !== '3f04a91767fab4c83ec8014647f8979c8a805b90042c095635408eb25e7678de')
  throw Error('Expected the oneshotblend.riv fixture from rive-cpp ab31250');
mkdirSync(out, {recursive:true});
const browser = await chromium.launch({
  channel:'chrome', headless:true,
  args:['--use-gl=angle','--use-angle=swiftshader','--enable-unsafe-swiftshader']
});
const results = {hash, chrome:browser.version(), frames:[]};

async function capture(mod, tick) {
  const pkg = file => new URL('./node_modules/'+mod+'/'+file, import.meta.url);
  const {version} = JSON.parse(readFileSync(pkg('package.json')));
  const page = await browser.newPage({viewport:{width:500,height:500}, deviceScaleFactor:1});
  try {
    const files = {
      '/':['text/html','<body style="margin:0"><canvas width="500" height="500"></canvas><script src="/rive.js"></script>'],
      '/rive.js':['text/javascript',readFileSync(pkg('rive.js'))],
      '/rive.wasm':['application/wasm',readFileSync(pkg('rive.wasm'))],
      '/fixture.riv':['application/octet-stream',fixture]
    };
    await page.route('**/*', route => {
      const file = files[new URL(route.request().url()).pathname];
      return file ? route.fulfill({contentType:file[0],body:file[1]}) : route.abort();
    });
    await page.addInitScript(() => {
      let now = 0, queue = [];
      performance.now = () => now;
      const RealDate = Date;
      window.Date = class extends RealDate {
        constructor(...args) { super(...(args.length ? args : [now])); }
        static now() { return now; }
      };
      Object.defineProperty(Document.prototype,'timeline',{get:()=>({currentTime:now})});
      window.requestAnimationFrame = fn => queue.push(fn);
      window.cancelAnimationFrame = () => {};
      window.step = () => {
        now += 1000/30;
        const pending = queue;
        queue = [];
        pending.forEach(fn => fn(now));
      };
    });
    await page.goto('http://rive.test/');
    const trace = await page.evaluate(async tick => {
      rive.RuntimeLoader.setWasmUrl('/rive.wasm');
      const buffer = await (await fetch('/fixture.riv')).arrayBuffer();
      const canvas = document.querySelector('canvas');
      return new Promise((resolve,reject) => {
        const r = new rive.Rive({
          buffer, canvas, artboard:'New Artboard', stateMachines:'State Machine 1',
          autoplay:true, shouldDisableRiveListeners:true,
          layout:new rive.Layout({fit:rive.Fit.Contain,alignment:rive.Alignment.Center}),
          onLoadError:reject,
          onLoad() {
            r.resizeDrawingSurfaceToCanvas();
            const trace = [];
            const sm = r.animator.stateMachines[0];
            const advance = sm.advanceAndApply;
            sm.advanceAndApply = function(dt,...rest) {
              trace.push(dt);
              return advance.call(this,dt,...rest);
            };
            for(let i=0;i<tick;i++) window.step();
            r.draw(performance.now());
            r.draw(performance.now());
            resolve(trace);
          }
        });
        setTimeout(()=>reject(Error('load timed out')),15000);
      });
    },tick);
    const bytes = await page.locator('canvas').screenshot({omitBackground:true});
    const {width,height,data} = PNG.sync.read(bytes);
    if (width!==500 || height!==500 || !data.some((v,i)=>i%4===0 && v>200))
      throw Error('Missing arrow or invalid size');
    const file = mod+'-'+tick+'.png';
    writeFileSync(join(out,file),bytes);
    return {version,trace,data,file};
  } finally { await page.close(); }
}

try {
  for (const tick of [1,2,7]) {
    const a = await capture('rive_canvas',tick);
    const b = await capture('rive_webgl',tick);
    if (a.version!==b.version || !a.trace.length || JSON.stringify(a.trace)!==JSON.stringify(b.trace))
      throw Error('Different versions or advance sequences');
    let count=0;
    for(let i=0;i<a.data.length;i+=4)
      if ([0,1,2].some(c=>Math.abs(a.data[i+c]-b.data[i+c])>16)) count++;
    results.frames.push({tick,version:a.version,advanceSeconds:a.trace,canvas:a.file,webgl:b.file,count});
    console.log(tick,count);
  }
  writeFileSync(join(out,'results.json'),JSON.stringify(results,null,2));
  const rows = results.frames.map(({tick,canvas,webgl,count,advanceSeconds})=>{
    const images = [canvas,webgl].map(file=>{
      const url = readFileSync(join(out,file)).toString('base64');
      return `<img alt="${file}" src="data:image/png;base64,${url}">`;
    }).join('');
    return `<section>${images}<div><strong>Tick ${tick}</strong><br>${count.toLocaleString('en-US')} pixels differ<br>${(count/2500).toFixed(3)}% of frame<p>Elapsed time<br>${Math.round(advanceSeconds.reduce((a,b)=>a+b,0)*1000)} ms</p></div></section>`;
  });
  writeFileSync(join(out,'index.html'), `<!doctype html><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Rive browser comparison · oneshotblend</title>
<style>
body{font:16px/1.45 system-ui;background:#171a1e;color:#eef1f4;max-width:860px;margin:4% auto;padding:0 3%}
h1{letter-spacing:-.04em}p{color:#b7c0c8}strong,b{color:#7ae6c6}
section,header{display:grid;grid-template-columns:1fr 1fr 0.64fr;gap:1%;margin:10px 0;align-items:center}
img{width:100%}div{padding-left:5%}@media(max-width:600px){body{font-size:13px}section,header{grid-template-columns:1fr 1fr}div{grid-column:1/-1;padding:0}div p,div br{display:none}strong{margin-right:10px}}
</style>
<h1>One arrow, two Rive players</h1>
<p>oneshotblend.riv · New Artboard · State Machine 1 · Rive ${results.frames[0].version} · Chrome ${results.chrome} · SwiftShader</p>
<header><b>Canvas</b><b>WebGL</b></header>${rows.join('')}
<p>Each capture starts in a fresh page at 500 × 500. Both players received the same observed state machine steps after load, including two redraws at zero elapsed time. Counts use an absolute difference above 16 in any RGB channel. The captures show a pose difference. They cannot establish which pose is intended.</p>`);
} finally { await browser.close(); }
