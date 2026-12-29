// What `bindInput` makes of wheel events and held fingers.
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

// A finger held still for 500 ms is the secondary button's press: not before,
// not once it has moved or met a second finger, and not on a field or a link,
// whose long press is the browser's. Its release presses nothing.
export async function checkLongPress(browser, url, errors) {
  const context = await browser.newContext({ viewport: { width: 400, height: 300 }, hasTouch: true });
  const page = await context.newPage();
  page.on('pageerror', e => errors.push(e.message));
  await page.clock.install();
  await page.goto(url);
  await page.evaluate(async () => {
    const { bindInput } = await import('./input.js');
    document.body.innerHTML = '<canvas style="position:fixed;left:0;top:0;width:400px;height:300px"></canvas>' +
      '<div><a href="#there" style="position:fixed;left:300px;top:0;width:100px;height:100px">there</a></div>' +
      '<button style="position:fixed;left:0;top:250px">elsewhere</button>';
    const [canvas, links, other] = document.body.children;
    window.seen = [];
    window.other = other;
    const none = () => {};
    window.unbind = bindInput(canvas, {
      pointer: (kind, x, y, button) => window.seen.push([kind, Math.round(x), Math.round(y), button]),
      pinch: () => window.seen.push('pinch'), wheel: none, key: none, resize: none,
    }, { keyboard: () => false, links, focusAt: (x, y) => y > 200 ? other : null });
  });
  const cdp = await context.newCDPSession(page);
  const touch = (type, ...points) => cdp.send('Input.dispatchTouchEvent',
    { type, touchPoints: points.map(([x, y, id = 1]) => ({ x, y, id })) });
  // What the sink was given, and forgets it.
  const taken = () => page.evaluate(() => window.seen.splice(0));
  const menu = [1, 50, 60, 2];

  await touch('touchStart', [50, 60]);
  await page.clock.runFor(499);
  assert.deepEqual(await taken(), [], 'held for less than 500 ms');
  await page.clock.runFor(1);
  assert.deepEqual(await taken(), [menu], 'held for 500 ms');
  // Nor does the finger drag once it has been held.
  await touch('touchMove', [90, 60]);
  await touch('touchEnd');
  await page.clock.runFor(1000);
  assert.deepEqual(await taken(), [], 'after a long press');

  // The next finger taps as ever; a tap is over before the time.
  await touch('touchStart', [50, 60]);
  await page.clock.runFor(100);
  await touch('touchEnd');
  await page.clock.runFor(1000);
  assert.deepEqual(await taken(), [[1, 50, 60, 0], [2, 50, 60, 0]], 'a tap');

  // Less than a drag's 5 px is a finger held still.
  await touch('touchStart', [50, 60]);
  await touch('touchMove', [53, 60]);
  await page.clock.runFor(500);
  await touch('touchEnd');
  assert.deepEqual(await taken(), [menu], 'a finger that shakes');

  await touch('touchStart', [50, 60]);
  await touch('touchMove', [56, 60]);
  await page.clock.runFor(1000);
  await touch('touchEnd');
  assert.deepEqual(await taken(), [[1, 50, 60, 0], [0, 56, 60, 0], [2, 56, 60, 0]], 'a drag');

  await touch('touchStart', [50, 60]);
  await touch('touchStart', [50, 60], [150, 60, 2]);
  await page.clock.runFor(1000);
  await touch('touchMove', [40, 60], [160, 60, 2]);
  await touch('touchEnd');
  const pinched = await taken();
  assert.ok(pinched.length > 0 && pinched.every(e => e === 'pinch'), `a pinch: ${JSON.stringify(pinched)}`);

  await touch('touchStart', [50, 60]);
  await touch('touchCancel');
  await page.clock.runFor(1000);
  assert.deepEqual(await taken(), [], 'a cancelled press');

  for (const [name, x, y] of [['a field', 50, 220], ['a link', 350, 50]]) {
    await touch('touchStart', [x, y]);
    await page.clock.runFor(1000);
    assert.deepEqual(await taken(), [], `a long press on ${name}`);
    await touch('touchCancel');
    await taken();
  }

  await touch('touchStart', [50, 60]);
  await page.evaluate(() => window.unbind());
  await page.clock.runFor(1000);
  assert.deepEqual(await taken(), [], 'unbound while held');
  await context.close();
}
