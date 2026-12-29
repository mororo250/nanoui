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

// Return and Space on a focused button or link are the browser's: they press or
// follow it. With Ctrl or Meta, Return on a button is the app's and presses nothing.
export async function checkButtonChords(browser, url, errors) {
  const context = await browser.newContext({ viewport: { width: 400, height: 300 } });
  const page = await context.newPage();
  page.on('pageerror', e => errors.push(e.message));
  await page.goto(url);
  await page.evaluate(async () => {
    const { bindInput } = await import('./input.js');
    document.body.innerHTML = '<canvas></canvas><div><button>press</button><a href="#there">there</a></div>';
    const [canvas, semantics] = document.body.children;
    window.seen = [];
    window.clicks = 0;
    semantics.children[0].onclick = () => window.clicks++;
    const none = () => {};
    bindInput(canvas, {
      pointer: none, pinch: none, wheel: none, resize: none,
      key: (kind, code, mods) => { if (kind === 0 && code === 13) window.seen.push(mods); },
    }, { keyboard: () => true, keyTargets: [canvas, semantics] });
  });
  // The keys that reached the app, by their modifiers, and the button's presses.
  const press = async (selector, key) => {
    await page.locator(selector).focus();
    await page.keyboard.press(key);
    return page.evaluate(() => ({ app: window.seen.splice(0), clicks: window.clicks }));
  };
  assert.deepEqual(await press('button', 'Control+Enter'), { app: [2], clicks: 0 }, 'Ctrl+Return on a button');
  assert.deepEqual(await press('button', 'Meta+Enter'), { app: [8], clicks: 0 }, 'Meta+Return on a button');
  assert.deepEqual(await press('button', 'Enter'), { app: [], clicks: 1 }, 'Return on a button');
  assert.deepEqual(await press('button', 'Space'), { app: [], clicks: 2 }, 'Space on a button');
  assert.deepEqual(await press('a', 'Control+Enter'), { app: [], clicks: 2 }, 'Ctrl+Return on a link');
  await context.close();
}

// A finger that lifts after 500 ms held still is the secondary button's press:
// not sooner, not once it has dragged or met a second finger, and not on a field
// or a link, whose long press is the browser's. A drag after a rest still drags.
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
  await page.clock.runFor(1000);
  assert.deepEqual(await taken(), [], 'while the finger is held');
  await touch('touchEnd');
  assert.deepEqual(await taken(), [menu], 'a long press lifted');

  // The next finger taps as ever, to the last moment before the time.
  await touch('touchStart', [50, 60]);
  await page.clock.runFor(499);
  await touch('touchEnd');
  assert.deepEqual(await taken(), [[1, 50, 60, 0], [2, 50, 60, 0]], 'a tap');
  await touch('touchStart', [50, 60]);
  await page.clock.runFor(500);
  await touch('touchEnd');
  assert.deepEqual(await taken(), [menu], 'held for 500 ms');

  // Less than a drag's 5 px is a finger held still.
  await touch('touchStart', [50, 60]);
  await touch('touchMove', [53, 60]);
  await page.clock.runFor(500);
  await touch('touchEnd');
  assert.deepEqual(await taken(), [menu], 'a finger that shakes');

  for (const rest of [0, 1000]) {
    await touch('touchStart', [50, 60]);
    await page.clock.runFor(rest);
    await touch('touchMove', [90, 60]);
    await page.clock.runFor(1000);
    // Even back where it began, a finger that has dragged asks for nothing.
    await touch('touchMove', [50, 60]);
    await touch('touchEnd');
    assert.deepEqual(await taken(), [[1, 50, 60, 0], [0, 90, 60, 0], [0, 50, 60, 0], [2, 50, 60, 0]], `a drag after ${rest} ms`);
  }

  await touch('touchStart', [50, 60]);
  await touch('touchStart', [50, 60], [150, 60, 2]);
  await page.clock.runFor(1000);
  await touch('touchMove', [40, 60], [160, 60, 2]);
  await touch('touchEnd');
  const pinched = await taken();
  assert.ok(pinched.length > 0 && pinched.every(e => e === 'pinch'), `a pinch: ${JSON.stringify(pinched)}`);

  // A second finger after the time, too, takes the menu away.
  await touch('touchStart', [50, 60]);
  await page.clock.runFor(1000);
  await touch('touchStart', [50, 60], [150, 60, 2]);
  await touch('touchEnd');
  assert.deepEqual(await taken(), [], 'a second finger after a rest');

  await touch('touchStart', [50, 60]);
  await page.clock.runFor(1000);
  await touch('touchCancel');
  assert.deepEqual(await taken(), [], 'a cancelled press');

  // Their lift is the tap it always was.
  for (const [name, x, y] of [['a field', 50, 220], ['a link', 350, 50]]) {
    await touch('touchStart', [x, y]);
    await page.clock.runFor(1000);
    await touch('touchEnd');
    assert.deepEqual(await taken(), [[1, x, y, 0], [2, x, y, 0]], `a long press on ${name}`);
  }
  await context.close();
}
