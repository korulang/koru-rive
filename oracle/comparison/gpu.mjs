// Replay the pinned RSTB WGSL in Chrome independently of Koru's Metal
// pipeline. The split-stage fixture derives its tint independently.
import { chromium } from 'playwright-core';
import fs from 'node:fs';
import path from 'node:path';
import { pathToFileURL } from 'node:url';

const dir = path.resolve(process.argv[2]);
const browser = await chromium.launch({ channel: 'chrome' });
try {
    const page = await browser.newPage();
    const file = path.join(dir, 'reference.html');
    fs.writeFileSync(file, '<!doctype html><title>Shader reference</title>');
    await page.goto(pathToFileURL(file).href);
    const split = process.argv[3] === 'split';
    const cases = split ? [1, 13, 25].map(t => ['tick-' + t, 256, 256, 1, t]) : [
        ['aura', 480, 270, 1], ['particles', 1600, 900, 20], ['burst', 1600, 900, 22],
    ];
    for (const [name, width, height, count, tick] of cases) {
        const read = ext => fs.readFileSync(path.join(dir, name + '.' + ext));
        const wgsl = stage => split ? fs.readFileSync(path.join(dir, 'split_' + stage + '.wgsl'), 'utf8') : read('wgsl').toString();
        const tint = split && new Float32Array([1, 0.5 + 0.5 * Math.sin(2 * (tick - 1) / 30), 1, 1]);
        const rgba = await page.evaluate(async ({ vs, fs, width, height, count, uniform, instances, split }) => {
            const adapter = await navigator.gpu.requestAdapter();
            if (!adapter) throw Error('WebGPU unavailable');
            const device = await adapter.requestDevice();
            device.pushErrorScope('validation');
            const module = device.createShaderModule({ code: vs });
            const fragment = split ? device.createShaderModule({ code: fs }) : module;
            const instanced = count > 1;
            const format = 'rgba8unorm';
            const add = { srcFactor: 'one', dstFactor: 'one', operation: 'add' };
            const pipeline = await device.createRenderPipelineAsync({
                layout: 'auto',
                vertex: { module, entryPoint: 'vs_main', buffers: instanced ? [{
                    arrayStride: 16, stepMode: 'instance',
                    attributes: [{ shaderLocation: 0, offset: 0, format: 'float32x4' }],
                }] : [] },
                fragment: { module: fragment, entryPoint: 'fs_main', targets: [{
                    format, blend: instanced ? { color: add, alpha: add } : undefined,
                }] },
            });
            const upload = (bytes, usage) => {
                const buffer = device.createBuffer({ size: bytes.length, usage: usage | GPUBufferUsage.COPY_DST });
                device.queue.writeBuffer(buffer, 0, new Uint8Array(bytes));
                return buffer;
            };
            const texture = device.createTexture({ size: [width, height], format,
                usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.COPY_SRC });
            const encoder = device.createCommandEncoder();
            const pass = encoder.beginRenderPass({ colorAttachments: [{
                view: texture.createView(), clearValue: [0,0,0,split ? 1 : 0], loadOp: 'clear', storeOp: 'store',
            }] });
            pass.setPipeline(pipeline);
            pass.setBindGroup(0, device.createBindGroup({
                layout: pipeline.getBindGroupLayout(0),
                entries: [{ binding: 0, resource: { buffer: upload(uniform, GPUBufferUsage.UNIFORM) } }],
            }));
            if (instanced) pass.setVertexBuffer(0, upload(instances, GPUBufferUsage.VERTEX));
            pass.draw(instanced ? 6 : 3, count);
            pass.end();
            const stride = Math.ceil(width / 64) * 256;
            const dst = device.createBuffer({ size: stride * height, usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ });
            encoder.copyTextureToBuffer({ texture }, { buffer: dst, bytesPerRow: stride }, [width, height]);
            device.queue.submit([encoder.finish()]);
            const error = await device.popErrorScope();
            if (error) throw Error(error.message);
            await dst.mapAsync(GPUMapMode.READ);
            const bytes = new Uint8Array(dst.getMappedRange());
            const rows = [];
            for (let y = 0; y < height; y++)
                rows.push(String.fromCharCode(...bytes.subarray(y * stride, y * stride + width * 4)));
            const result = btoa(rows.join(''));
            device.destroy();
            return result;
        }, { vs: wgsl('vs'), fs: wgsl('fs'), width, height, count, split,
             uniform: split ? [...new Uint8Array(tint.buffer)] : [...read('uniform')],
             instances: split ? [] : [...read('instances')] });
        fs.writeFileSync(path.join(dir, name + '.browser'), Buffer.from(rgba, 'base64'));
    }
} finally {
    await browser.close();
}
