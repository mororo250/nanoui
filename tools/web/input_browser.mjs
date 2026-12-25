// What `bindInput` makes of wheel events.
import assert from 'node:assert/strict';

// A trackpad pinch arrives as a wheel with Ctrl held: exp(-pixels / 1000),
// the pixels capped at 400, so 10 px is 1 % and not 10 %.
export async function checkPinchCurve(browser, url, errors) {
  const context = await browser.newContext({ viewport: { width: 400, height: 300 } });
  const page = await context.newPage();
  page.on('pageerror', e => errors.push(e.message));
  await page.goto(url);
  const factors = await page.evaluate(async () => {
    const { bindInput } = await import('./input.js');
    const canvas = document.createElement('canvas');
    document.body.append(canvas);
    const seen = [];
    const none = () => {};
    const unbind = bindInput(canvas, {
      pointer: none, key: none, resize: none,
      pinch: (x, y, factor) => seen.push(factor),
      wheel: () => seen.push('wheel'),
    });
    for (const [deltaY, deltaMode] of [[10, 0], [-10, 0], [2, 1], [1000, 0], [-1000, 0]])
      canvas.dispatchEvent(new WheelEvent('wheel', { deltaY, deltaMode, ctrlKey: true, cancelable: true }));
    unbind();
    canvas.remove();
    return seen;
  });
  const expected = [0.990049834, 1.010050167, 0.968506582, 0.670320046, 1.491824698];
  assert.equal(factors.length, expected.length, `pinches: ${factors}`);
  factors.forEach((factor, i) => assert.ok(Math.abs(factor - expected[i]) < 1e-6, `pinch ${i} is ${factor}, not ${expected[i]}`));
  await context.close();
}
