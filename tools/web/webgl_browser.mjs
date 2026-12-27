// Canvases drawn with WebGL2 where there is no WebGPU: pixels against the CPU
// renderer, input, idle, resize/DPR, a lost and restored context, failover
// from WebGPU, Canvas 2D where WebGL2 fails too, and a Worker.
import assert from 'node:assert/strict';

const noWebGPU = () => Object.defineProperty(navigator, 'gpu', { value: undefined });

async function open(context, url, errors, init = noWebGPU) {
  const page = await context.newPage();
  page.on('pageerror', e => errors.push(e.message));
  // An invalid WebGL call is a warning in the console.
  page.on('console', m => {
    const text = m.text();
    if ((m.type() === 'error' && !text.startsWith('Failed to load resource')) || /INVALID_|GL_INVALID/.test(text)) errors.push(text);
  });
  await page.addInitScript(init);
  await page.goto(url);
  await page.waitForFunction(() => window.nanoui?.exports.nanoui_web_frames() > 0);
  // The browser's focus ring is no part of the frame.
  await page.addStyleTag({ content: 'canvas { outline: none; }' });
  return page;
}

// Waits until no frame has been drawn for a while.
function idle(page) {
  return page.waitForFunction(async () => {
    const before = window.nanoui.host.stats.callbacks;
    await new Promise(resolve => setTimeout(resolve, 300));
    return window.nanoui.host.stats.callbacks === before;
  });
}

async function compare(page) {
  await idle(page);
  const png = await page.screenshot({ scale: 'device' });
  return page.evaluate(async data => {
    const { exports: e, canvas } = window.nanoui;
    const bytes = Uint8Array.from(atob(data), c => c.charCodeAt(0));
    const bitmap = await createImageBitmap(new Blob([bytes], { type: 'image/png' }));
    const scratch = new OffscreenCanvas(canvas.width, canvas.height).getContext('2d');
    scratch.drawImage(bitmap, 0, 0);
    bitmap.close();
    const rgba = scratch.getImageData(0, 0, canvas.width, canvas.height).data;
    const ptr = e.nanoui_web_snapshot();
    if (!ptr) throw new Error('CPU snapshot failed');
    const bgra = new Uint8Array(e.memory.buffer, ptr, rgba.length);
    let sum = 0, worst = 0, off = 0;
    for (let i = 0; i < rgba.length; i++) {
      const d = Math.abs(rgba[i] - bgra[i % 4 === 0 ? i + 2 : i % 4 === 2 ? i - 2 : i]);
      sum += d;
      worst = Math.max(worst, d);
      off += Number(d > 8);
    }
    return { mean: sum / rgba.length, worst, off, width: canvas.width, height: canvas.height };
  }, png.toString('base64'));
}

async function matches(page, message) {
  const result = await compare(page);
  console.log('WebGL2', message, result);
  assert.ok(result.mean < 0.05 && result.off === 0, `${message} matches the CPU renderer`);
  return result;
}

// Links fail from here on, as on a driver that refuses the shaders.
const refuseShaders = () => {
  WebGL2RenderingContext.prototype.getProgramParameter = () => false;
  console.error = () => {};
};

const renderer = page => page.evaluate(() => window.nanoui.host.renderer);
const count = (page, value) => page.waitForFunction(n => Number(window.nanoui.exports.counter_value()) === n, value);

// The screen's pixels against the average of the CPU renderer's larger frame.
async function averages(page, message) {
  await idle(page);
  const png = await page.screenshot({ scale: 'device' });
  const result = await page.evaluate(async data => {
    const { exports: e, canvas: { width, height } } = window.nanoui;
    const bitmap = await createImageBitmap(await (await fetch(`data:image/png;base64,${data}`)).blob());
    const scratch = new OffscreenCanvas(bitmap.width, bitmap.height).getContext('2d');
    scratch.drawImage(bitmap, 0, 0);
    const rgba = scratch.getImageData(0, 0, width, height).data;
    // Making it may move the memory.
    const at = e.nanoui_web_snapshot();
    if (!at) throw new Error('CPU snapshot failed');
    const larger = new Uint8Array(e.memory.buffer, at, width * height * 16);
    let sum = 0, off = 0, detail = 0;
    for (let y = 0; y < height; y++) for (let x = 0; x < width; x++) for (let k = 0; k < 3; k++) {
      const first = (y * width * 2 + x) * 8 + 2 - k, row = width * 8;
      const four = [larger[first], larger[first + 4], larger[first + row], larger[first + row + 4]];
      const d = Math.abs(rgba[(y * width + x) * 4 + k] - (four[0] + four[1] + four[2] + four[3]) / 4);
      sum += d;
      off += Number(d > 8);
      detail += Number(Math.max(...four) - Math.min(...four) > 32);
    }
    return { mean: sum / (width * height * 3), off, detail, width, height, screen: [bitmap.width, bitmap.height] };
  }, png.toString('base64'));
  console.log('WebGL2', message, result);
  assert.deepEqual([result.width, result.height], result.screen, `${message}: the canvas has the screen's pixels`);
  assert.ok(result.detail > 100, `${message} has detail to average`);
  assert.ok(result.mean < 0.1 && result.off === 0, `${message} is the average of a frame twice its size`);
}

// `minScale`: a frame of twice the screen's pixels, averaged down to them.
async function drawsLarger(browser, base, errors) {
  const context = await browser.newContext({ viewport: { width: 1200, height: 900 }, deviceScaleFactor: 1 });
  await context.route('**/*-webgl.html', async route => {
    const response = await route.fetch();
    const body = await response.text();
    assert.ok(body.includes('webglFallback: true'));
    await route.fulfill({ response, body: body.replace('webglFallback: true', 'webglFallback: true, minScale: 2') });
  });
  const size = page => page.evaluate(() => [window.nanoui.canvas.width, window.nanoui.canvas.height]);
  {
    const page = await open(context, base + '/gallery-webgl.html', errors);
    assert.equal(await renderer(page), 'WebGL2');
    await averages(page, 'gallery drawn larger');
    await page.evaluate(() => window.nanoui.exports.gallery_page(6));
    await averages(page, 'glass drawn larger');
    await page.close();
  }
  const page = await open(context, base + '/counter-webgl.html', errors);
  await page.setViewportSize({ width: 420, height: 300 });
  await page.waitForFunction(() => window.nanoui.canvas.width === 420);
  await page.mouse.click(207, 185);
  await count(page, 1);
  await averages(page, 'click drawn larger');
  // While the context is gone the window changes, and nothing tells its limits.
  const objects = await page.evaluate(async () => {
    const { canvas, webgl } = window.nanoui, objects = webgl.size;
    window.lost = canvas.getContext('webgl2').getExtension('WEBGL_lose_context');
    const taken = new Promise(resolve => canvas.addEventListener('webglcontextlost', resolve, { once: true }));
    window.lost.loseContext();
    await taken;
    return objects;
  });
  await page.setViewportSize({ width: 600, height: 400 });
  await page.waitForFunction(() => window.nanoui.canvas.width === 600);
  const frames = await page.evaluate(() => { window.lost.restoreContext(); return window.nanoui.exports.nanoui_web_frames(); });
  await page.waitForFunction(n => window.nanoui.exports.nanoui_web_frames() > n, frames);
  await averages(page, 'restored context drawn larger');
  assert.equal(await page.evaluate(() => window.nanoui.webgl.size), objects, 'restoring leaks no objects');
  // The sizes drawn at: the frame's, then the canvas's where it is averaged.
  await page.evaluate(() => {
    const { viewport } = WebGL2RenderingContext.prototype;
    window.widths = new Set();
    WebGL2RenderingContext.prototype.viewport = function (x, y, w, h) { window.widths.add(w); return viewport.call(this, x, y, w, h); };
  });
  const widths = async expected => {
    await idle(page);
    assert.deepEqual(await page.evaluate(() => { const seen = [...window.widths]; window.widths.clear(); return seen; }), expected);
  };
  // To a screen with those pixels, whose canvas has them all, and back. A
  // screenshot would undo it.
  const session = await context.newCDPSession(page);
  const moveTo = (deviceScaleFactor, height) => session.send('Emulation.setDeviceMetricsOverride', { width: 600, height, deviceScaleFactor, mobile: false });
  await moveTo(2, 396);
  await page.waitForFunction(() => window.nanoui.canvas.width === 1200);
  await widths([1200]);
  await moveTo(1, 400);
  await page.waitForFunction(() => window.nanoui.canvas.width === 600);
  await widths([1200, 600]);
  // Where a texture can't be that large, as much larger as fits.
  await page.evaluate(() => {
    const { canvas, host } = window.nanoui;
    canvas.getContext('webgl2').getParameter = () => 900;
    host.resize(600, 400, 1);
  });
  await widths([900, 600]);
  // Canvas 2D leaves the averaging to the browser, from a larger canvas.
  await page.evaluate(() => {
    WebGL2RenderingContext.prototype.getProgramParameter = () => false;
    console.error = () => {};
    const lose = window.nanoui.canvas.getContext('webgl2').getExtension('WEBGL_lose_context');
    window.nanoui.canvas.addEventListener('webglcontextlost', () => setTimeout(() => lose.restoreContext()), { once: true });
    lose.loseContext();
  });
  await page.waitForFunction(() => window.nanoui.host.renderer === 'Canvas 2D');
  assert.deepEqual(await size(page), [1200, 800]);
  await page.mouse.click(297, 235);
  await count(page, 2);
  await context.close();
}

// A frame like the last asks for no memory.
async function steadyFrame(browser, base, errors) {
  const context = await browser.newContext({ viewport: { width: 420, height: 900 }, deviceScaleFactor: 2 });
  const page = await open(context, base + '/allocation-probe.html', errors);
  assert.equal(await renderer(page), 'WebGL2');
  await page.getByRole('button', { name: 'Button 3', exact: true }).waitFor({ state: 'attached' });
  const calls = await page.evaluate(async () => {
    const { host, exports } = window.nanoui;
    const draw = async n => {
      const end = exports.nanoui_web_frames() + n;
      while (exports.nanoui_web_frames() < end) {
        host.requestFrame();
        await new Promise(requestAnimationFrame);
      }
      return exports.allocation_calls();
    };
    const warm = await draw(20);
    return { warm, steady: await draw(30) - warm };
  });
  assert.ok(calls.warm > 0, 'the first frames ask for memory');
  assert.equal(calls.steady, 0, 'a frame like the last asks for no memory');
  await context.close();
}

export async function checkWebGL(browser, base, errors) {
  const context = await browser.newContext({ viewport: { width: 420, height: 300 }, deviceScaleFactor: 2 });
  {
    const page = await open(context, base + '/counter-webgl.html', errors);
    assert.equal(await renderer(page), 'WebGL2');
    await matches(page, 'counter');
    // Copying the frame to the canvas takes a software renderer longer than drawing it.
    await page.evaluate(() => {
      const copy = WebGL2RenderingContext.prototype.blitFramebuffer;
      window.copies = 0;
      WebGL2RenderingContext.prototype.blitFramebuffer = function (...args) { window.copies++; return copy.apply(this, args); };
    });
    await page.mouse.click(207, 185);
    await count(page, 1);
    await matches(page, 'click');
    assert.equal(await page.evaluate(() => window.copies), 0, 'a frame without glass is drawn on the canvas itself');
    await page.setViewportSize({ width: 600, height: 400 });
    await page.waitForFunction(() => window.nanoui.canvas.width === 1200);
    await matches(page, 'resize');
    // The browser takes the context away: the view, its state and its canvas
    // stay, and nothing is drawn until the context is back.
    const before = await page.evaluate(async () => {
      const { canvas, webgl, host, exports } = window.nanoui;
      const size = webgl.size;
      window.lost = canvas.getContext('webgl2').getExtension('WEBGL_lose_context');
      const taken = new Promise(resolve => canvas.addEventListener('webglcontextlost', resolve, { once: true }));
      window.lost.loseContext();
      await taken;
      const frames = exports.nanoui_web_frames();
      host.requestFrame();
      await new Promise(resolve => setTimeout(resolve, 200));
      if (exports.nanoui_web_frames() !== frames) throw new Error('Drew without a context');
      window.lost.restoreContext();
      return { size, frames };
    });
    await page.waitForFunction(n => window.nanoui.exports.nanoui_web_frames() > n, before.frames);
    await count(page, 1);
    await matches(page, 'restored context');
    assert.equal(await page.evaluate(() => window.nanoui.webgl.size), before.size, 'restoring leaks no objects');
    await page.mouse.click(297, 235);
    await count(page, 2);
    assert.equal(await page.evaluate(() => { window.nanoui.destroy(); return window.nanoui.webgl.size; }), 0);
    await page.close();
  }
  {
    // A context that comes back unusable leaves the view to Canvas 2D.
    const page = await open(context, base + '/counter-webgl.html', errors);
    await page.mouse.click(207, 185);
    await count(page, 1);
    await page.evaluate(async () => {
      const { canvas } = window.nanoui;
      window.first = canvas;
      canvas.focus();
      const gl = canvas.getContext('webgl2');
      const taken = new Promise(resolve => canvas.addEventListener('webglcontextlost', resolve, { once: true }));
      const lose = gl.getExtension('WEBGL_lose_context');
      lose.loseContext();
      await taken;
      // A context can't be restored until its event has been delivered.
      await new Promise(resolve => setTimeout(resolve));
      gl.getProgramParameter = () => false;
      console.error = () => {};
      lose.restoreContext();
    });
    await page.waitForFunction(() => window.nanoui.host.renderer === 'Canvas 2D');
    assert.equal(await page.evaluate(() => !window.first.isConnected && document.activeElement === window.nanoui.canvas), true);
    await page.mouse.click(207, 185);
    await count(page, 2);
    await page.close();
  }
  {
    // A context the browser never restores: Canvas 2D, with the same state.
    const page = await open(context, base + '/counter-webgl.html', errors);
    await page.mouse.click(207, 185);
    await count(page, 1);
    await page.evaluate(() => {
      window.first = window.nanoui.canvas;
      window.first.focus();
      window.first.getContext('webgl2').getExtension('WEBGL_lose_context').loseContext();
    });
    await page.waitForFunction(() => window.nanoui.host.renderer === 'Canvas 2D');
    assert.equal(await page.evaluate(() => !window.first.isConnected && document.activeElement === window.nanoui.canvas), true);
    await matches(page, 'never restored (Canvas 2D)');
    await page.mouse.click(207, 185);
    await count(page, 2);
    // Without Canvas 2D it is reported once, and a late context still draws.
    const late = await page.evaluate(async () => {
      const { start } = await import('./nanoui.js');
      window.nanoui.destroy();
      const canvas = document.createElement('canvas');
      document.body.append(canvas);
      const reported = [];
      let failed;
      const failure = new Promise(resolve => { failed = resolve; });
      const runtime = await start({
        canvas, url: './counter-webgl.wasm', webglFallback: true,
        onError: error => { reported.push(error.message); failed(); },
      });
      const lose = canvas.getContext('webgl2').getExtension('WEBGL_lose_context');
      lose.loseContext();
      await failure;
      const frames = runtime.exports.nanoui_web_frames();
      lose.restoreContext();
      while (runtime.exports.nanoui_web_frames() === frames) await new Promise(requestAnimationFrame);
      const { renderer } = runtime.host;
      runtime.destroy();
      return { reported, renderer };
    });
    assert.deepEqual(late, { reported: ['The browser did not restore the WebGL2 context'], renderer: 'WebGL2' });
    await page.close();
  }
  {
    // Shaders refused at startup, then after a lost device: Canvas 2D again.
    const page = await open(context, base + '/counter-webgl.html', errors, `(${noWebGPU})();(${refuseShaders})();`);
    assert.equal(await renderer(page), 'Canvas 2D');
    await matches(page, 'refused shaders (Canvas 2D)');
    await page.mouse.click(207, 185);
    await count(page, 1);
    await page.close();
    const failover = await open(context, base + '/counter-webgl.html', errors, refuseShaders);
    assert.equal(await renderer(failover), 'WebGPU');
    await failover.mouse.click(207, 185);
    await count(failover, 1);
    await failover.evaluate(() => {
      navigator.gpu.requestAdapter = async () => null;
      window.nanoui.host.debugLoseDevice();
    });
    await failover.waitForFunction(() => window.nanoui.host.renderer === 'Canvas 2D');
    assert.equal(await failover.evaluate(() => document.querySelectorAll('canvas').length), 1);
    await failover.mouse.click(207, 185);
    await count(failover, 2);
    await failover.close();
  }
  {
    // Pictures, glyphs, clips and glass.
    const wide = await browser.newContext({ viewport: { width: 1200, height: 900 }, deviceScaleFactor: 1 });
    const page = await open(wide, base + '/gallery-webgl.html', errors);
    assert.equal(await renderer(page), 'WebGL2');
    await matches(page, 'gallery');
    // Glass draws its passes without instances, which nothing else does.
    await page.evaluate(() => {
      const draw = WebGL2RenderingContext.prototype.drawArrays;
      window.passes = 0;
      WebGL2RenderingContext.prototype.drawArrays = function (...args) {
        window.passes++;
        return draw.apply(this, args);
      };
      window.nanoui.exports.gallery_page(6);
    });
    await page.waitForFunction(() => window.passes > 0);
    await matches(page, 'glass');
    await wide.close();
  }
  {
    // A driver that draws on the CPU, as this one, has its draws batched, and
    // so has one the browser does not name; a GPU has not.
    for (const [name, batched] of [[null, true], ['Generic Renderer', true], ['', true], ['ANGLE (AMD, AMD Radeon Graphics)', false]]) {
      const context = await browser.newContext({ viewport: { width: 420, height: 300 }, deviceScaleFactor: 2 });
      await context.addInitScript(told => {
        const { getParameter, drawElements } = WebGL2RenderingContext.prototype;
        window.batches = 0;
        WebGL2RenderingContext.prototype.drawElements = function (...args) { window.batches++; return drawElements.apply(this, args); };
        // UNMASKED_RENDERER_WEBGL
        if (told !== null) WebGL2RenderingContext.prototype.getParameter = function (name) { return name === 0x9246 ? told : getParameter.call(this, name); };
      }, name);
      const page = await open(context, base + '/counter-webgl.html', errors);
      assert.equal(await renderer(page), 'WebGL2');
      const driver = name === null ? 'its own driver' : `a driver called "${name}"`;
      await matches(page, driver);
      assert.equal(await page.evaluate(() => window.batches > 0), batched, driver);
      await context.close();
    }
  }
  {
    // WebGL2 draws a DPR 3 canvas in full, where Canvas 2D caps the scale.
    const dense = await browser.newContext({ viewport: { width: 420, height: 300 }, deviceScaleFactor: 3 });
    const page = await open(dense, base + '/counter-webgl.html', errors);
    assert.deepEqual(await page.evaluate(() => [window.nanoui.canvas.width, window.nanoui.canvas.height]), [1260, 900]);
    await dense.close();
  }
  await drawsLarger(browser, base, errors);
  await steadyFrame(browser, base, errors);
  {
    const page = await open(context, base + '/counter-webgl.html', errors, () => {});
    await page.waitForFunction(() => window.nanoui.gpu?.stats.frames > 0);
    assert.equal(await renderer(page), 'WebGPU');
    await page.mouse.click(207, 185);
    await count(page, 1);
    await page.evaluate(() => {
      const { canvas, gpu, host } = window.nanoui;
      window.lostGPU = { canvas, gpu };
      canvas.focus();
      navigator.gpu.requestAdapter = async () => null;
      host.debugLoseDevice();
    });
    await page.waitForFunction(() => window.nanoui.host.renderer === 'WebGL2');
    assert.equal(await page.evaluate(() => {
      const { canvas, gpu } = window.lostGPU;
      return window.nanoui.gpu === null && gpu.objects.size === 0 && !canvas.isConnected &&
        document.activeElement === window.nanoui.canvas;
    }), true, 'failover retires the device and keeps the focus');
    await count(page, 1);
    await matches(page, 'failover');
    await page.mouse.click(207, 185);
    await count(page, 2);
    await page.close();
  }
  {
    // Neither: the same build draws with Canvas 2D.
    const page = await open(context, base + '/counter-webgl.html', errors, () => {
      Object.defineProperty(navigator, 'gpu', { value: undefined });
      const getContext = HTMLCanvasElement.prototype.getContext;
      HTMLCanvasElement.prototype.getContext = function (kind, ...args) {
        return kind === 'webgl2' ? null : getContext.call(this, kind, ...args);
      };
    });
    assert.equal(await renderer(page), 'Canvas 2D');
    await matches(page, 'refused (Canvas 2D)');
    const refused = await page.evaluate(async () => {
      const { start } = await import('./nanoui.js');
      try {
        await start({ canvas: document.createElement('canvas'), url: './counter-webgl.wasm', webglFallback: true });
      } catch (error) { return error.message; }
    });
    assert.equal(refused, 'WebGPU and WebGL2 are unavailable');
    await page.close();
  }
  {
    // Startup fails instead of resolving broken when the renderer fails and
    // Canvas 2D is not enabled.
    const page = await open(context, base + '/counter-webgl.html', errors);
    const failed = await page.evaluate(async () => {
      const { start } = await import('./nanoui.js');
      window.nanoui.destroy();
      const getProgramParameter = WebGL2RenderingContext.prototype.getProgramParameter;
      WebGL2RenderingContext.prototype.getProgramParameter = () => false;
      try {
        await start({ canvas: document.createElement('canvas'), url: './counter-webgl.wasm', webglFallback: true });
      } catch (error) { return error.message; }
      finally { WebGL2RenderingContext.prototype.getProgramParameter = getProgramParameter; }
    });
    assert.equal(failed, 'Could not create WebGL2 renderer');
    await page.close();
  }
  {
    // WebGL2 is asked for, and never when the CPU is or in a build without it.
    const page = await open(context, base + '/counter-webgl.html', errors);
    const renderers = await page.evaluate(async () => {
      const { start } = await import('./nanoui.js');
      window.nanoui.destroy();
      const used = [];
      for (const options of [
        { url: './counter-webgl.wasm', webglFallback: true },
        { url: './counter-webgl.wasm', cpuFallback: true },
        { url: './counter-webgl.wasm', webglFallback: true, cpuFallback: true, cpu: true },
        { url: './counter.wasm', webglFallback: true, cpuFallback: true },
      ]) {
        const canvas = document.createElement('canvas');
        document.body.append(canvas);
        const runtime = await start({ canvas, ...options });
        used.push(runtime.host.renderer);
        runtime.destroy();
      }
      return used;
    });
    assert.deepEqual(renderers, ['WebGL2', 'Canvas 2D', 'Canvas 2D', 'Canvas 2D']);
    await page.close();
  }
  {
    // A Worker starts on WebGPU, loses it, and goes on with WebGL2 in a
    // canvas from the page.
    const page = await open(context, base + '/counter-webgl.html', errors);
    await page.route('**/worker.js', async route => {
      const response = await route.fetch();
      await route.fulfill({ response, body: (await response.text()) + `
        self.addEventListener("message", ({ data }) => {
          if (!data.loseDevice) return;
          navigator.gpu.requestAdapter = async () => null;
          runtime.host.debugLoseDevice();
        });` });
    });
    const started = await page.evaluate(async () => {
      window.nanoui.destroy();
      document.querySelector('canvas').remove();
      const { startWorker } = await import('./worker_page.js');
      const canvas = document.createElement('canvas');
      canvas.style.cssText = 'display:block;width:420px;height:300px';
      document.body.append(canvas);
      const worker = new Worker('./worker.js', { type: 'module' });
      window.view = startWorker({ canvas, worker, url: './counter-webgl.wasm', webglFallback: true });
      await window.view.ready;
      let seq = 0;
      window.info = () => new Promise(resolve => {
        const id = ++seq;
        const listener = ({ data }) => {
          if (data.id !== id) return;
          worker.removeEventListener('message', listener);
          resolve(data);
        };
        worker.addEventListener('message', listener);
        worker.postMessage({ info: id, read: ['counter_value'] });
      });
      return (await window.info()).renderer;
    });
    assert.equal(started, 'WebGPU');
    await page.mouse.click(207, 185);
    await page.waitForFunction(async () => (await window.info()).exports.counter_value === 1);
    await page.evaluate(() => window.view.worker.postMessage({ loseDevice: true }));
    await page.waitForFunction(async () => (await window.info()).renderer === 'WebGL2');
    await page.mouse.click(207, 185);
    await page.waitForFunction(async () => (await window.info()).exports.counter_value === 2);
    await page.evaluate(() => window.view.destroy());
    await page.close();
  }
  await context.close();
}
