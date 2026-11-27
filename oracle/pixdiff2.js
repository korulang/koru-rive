// pixdiff2.js <ref.png> <ours.bmp> — alpha-normalized: composites ref onto
// opaque white (matching our clear), compares RGB everywhere + alpha only
// where ref is opaque.
const fs = require('fs');
const { PNG } = require('/tmp/rive_oracle/node_modules/pngjs');
function readBmp(p) {
  const b = fs.readFileSync(p);
  const off = b.readUInt32LE(10), w = b.readInt32LE(18), h = b.readInt32LE(22), bpp = b.readUInt16LE(28);
  const topDown = h < 0; const H = Math.abs(h);
  const px = Buffer.alloc(w * H * 4);
  const stride = Math.ceil(w * bpp / 32) * 4;
  for (let y = 0; y < H; y++) {
    const sy = topDown ? y : H - 1 - y;
    for (let x = 0; x < w; x++) {
      const si = off + sy * stride + x * (bpp / 8);
      const di = (y * w + x) * 4;
      px[di] = b[si + 2]; px[di+1] = b[si+1]; px[di+2] = b[si]; px[di+3] = bpp === 32 ? b[si+3] : 255;
    }
  }
  return { w, h: H, data: px };
}
const ref = PNG.sync.read(fs.readFileSync(process.argv[2]));
const our = readBmp(process.argv[3]);
if (ref.width !== our.w || ref.height !== our.h) { console.log(JSON.stringify({ sizeMismatch: [ref.width, ref.height, our.w, our.h] })); process.exit(1); }
let diff = 0, sumAbs = 0, maxD = 0, n = ref.width * ref.height, inkBoth = 0;
for (let i = 0; i < n * 4; i += 4) {
  const ra = ref.data[i+3] / 255;
  // composite ref onto opaque white
  const rr = ref.data[i]*ra + 255*(1-ra), rg = ref.data[i+1]*ra + 255*(1-ra), rb = ref.data[i+2]*ra + 255*(1-ra);
  const dr = Math.abs(rr - our.data[i]), dg = Math.abs(rg - our.data[i+1]), db = Math.abs(rb - our.data[i+2]);
  const d = Math.max(dr, dg, db);
  if (d > 8) diff++;
  sumAbs += dr + dg + db; if (d > maxD) maxD = d;
  if (ra > 0.5 && our.data[i+3] > 128) inkBoth++;
}
console.log(JSON.stringify({ w: ref.width, h: ref.height, mismatchGt8: +(100*diff/n).toFixed(3), meanAbs: +(sumAbs/(n*3)).toFixed(3), maxDelta: maxD, inkOverlapPx: inkBoth }));
