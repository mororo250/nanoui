// Tab to controls scrolled out of view, on `scroll_probe.zig`.
import assert from 'node:assert/strict';

export async function checkScrollFocus(browser, url, errors) {
  const context = await browser.newContext({ viewport: { width: 420, height: 360 } });
  const page = await context.newPage();
  page.on('pageerror', e => errors.push(e.message));
  await page.goto(url + '/scroll-probe.html');
  await page.waitForFunction(() => window.nanoui?.exports.nanoui_web_frames() > 0);
  const layer = page.locator('[data-nanoui-semantics]');
  const button = name => layer.getByRole('button', { name, exact: true });
  const frames = () => page.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))));
  const height = name => button(name).evaluate(node => node.getBoundingClientRect().height);
  // The focus is on `name`, and all of it has been scrolled into view.
  const on = async (name, full) => {
    await frames();
    await frames();
    assert.equal(await page.evaluate(() => document.activeElement.getAttribute('aria-label')), name);
    assert.equal(await height(name), full, `${name} is not wholly in view`);
  };
  const walk = async (prefix, from) => {
    const full = await height(`${prefix} 1`);
    await button(from).focus();
    for (let i = 1; i <= 30; i++) {
      await page.keyboard.press('Tab');
      await on(`${prefix} ${i}`, full);
    }
    for (let i = 29; i >= 1; i--) {
      await page.keyboard.press('Shift+Tab');
      await on(`${prefix} ${i}`, full);
    }
  };

  await button('Open').waitFor();
  assert.equal(await button('Row 30').count(), 1);
  // Out of view, the pointer does not reach it; clipped without a scroll, nothing does.
  assert.equal(await button('Row 30').evaluate(node => node.style.height), '1px');
  assert.equal(await button('Never').count(), 0);
  await walk('Row', 'Open');
  // Straight to one many screens away.
  await button('Row 30').focus();
  await on('Row 30', await height('After'));

  await button('Open').focus();
  await page.keyboard.press('Enter');
  const dialog = layer.getByRole('dialog', { name: 'Long' });
  await dialog.waitFor();
  const full = await height('Item 1');
  await button('Item 1').focus();
  for (let i = 2; i <= 30; i++) {
    await page.keyboard.press('Tab');
    await on(`Item ${i}`, full);
  }
  // Round to the first, and back to the last.
  await page.keyboard.press('Tab');
  await on('Item 1', full);
  await page.keyboard.press('Shift+Tab');
  await on('Item 30', full);
  for (let i = 29; i >= 1; i--) {
    await page.keyboard.press('Shift+Tab');
    await on(`Item ${i}`, full);
  }
  await context.close();
}

// A finger that drags over the list scrolls it, presses nothing and lets it
// coast; a tap presses, and a tap on a coasting list only stops it.
export async function checkTouchScroll(browser, url, errors) {
  const context = await browser.newContext({ viewport: { width: 420, height: 360 }, hasTouch: true });
  const page = await context.newPage();
  page.on('pageerror', e => errors.push(e.message));
  await page.clock.install();
  await page.goto(url + '/scroll-probe.html');
  const layer = page.locator('[data-nanoui-semantics]');
  const run = ms => page.clock.runFor(ms);
  await run(500);
  const first = layer.getByRole('button', { name: 'Row 1', exact: true });
  await first.waitFor();
  // The semantic nodes are cut to what shows, so how far the list is scrolled
  // is read off a row that is wholly in view.
  const rows = () => layer.getByRole('button', { name: /^Row / }).evaluateAll(nodes => nodes.map(node =>
    [Number(node.getAttribute('aria-label').slice(4)), parseFloat(node.style.top), parseFloat(node.style.height)]));
  const [[, head, height], [, next]] = await rows();
  const scrolled = async () => {
    const [number, at] = (await rows()).find(row => row[2] === height);
    return head + (number - 1) * (next - head) - at;
  };
  const pressed = async count => assert.equal(await layer.getByText(`Pressed ${count}`, { exact: true }).count(), 1, `pressed ${count}`);
  const box = await first.boundingBox();
  const x = box.x + box.width / 2, y = box.y + 60;
  const cdp = await context.newCDPSession(page);
  await page.evaluate(() => {
    window.movedTo = undefined;
    addEventListener('pointermove', e => { window.movedTo = e.clientY; }, true);
  });
  // Chromium may hold a move back until its next frame, then hand it over with
  // the lift: each one is waited for.
  const touch = async (type, at) => {
    await cdp.send('Input.dispatchTouchEvent', { type, touchPoints: at === undefined ? [] : [{ x, y: at }] });
    while (type === 'touchMove' && await page.evaluate(() => window.movedTo) !== at) await page.evaluate(() => 0);
  };
  const drag = async (by, rest) => {
    await touch('touchStart', y);
    for (let i = 1; i <= 5; i++) {
      await run(16);
      await touch('touchMove', y + by * i / 5);
    }
    await run(rest);
    await touch('touchEnd');
    await run(50);
  };

  // All but the 10 px it took to tell a drag from a tap, and no coast after a rest.
  await drag(-60, 200);
  await run(1000);
  assert.equal(await scrolled(), 50);
  await pressed(0);
  await drag(60, 200);
  assert.equal(await scrolled(), 0);

  // Let go moving, it coasts.
  await drag(-60, 0);
  const released = await scrolled();
  await run(100);
  const coasting = await scrolled();
  assert.ok(coasting > released, `coasted from ${released} to ${coasting}`);
  // A finger on it stops it there, and presses nothing.
  await touch('touchStart', y);
  await run(50);
  const stopped = await scrolled();
  await run(500);
  await touch('touchEnd');
  await run(100);
  assert.equal(await scrolled(), stopped);
  await pressed(0);

  // A tap that wanders less than a scroll still presses. Back at the top, so
  // both its ends are on one row.
  await drag(200, 200);
  assert.equal(await scrolled(), 0);
  await pressed(0);
  await touch('touchStart', y);
  await touch('touchMove', y - 7);
  await touch('touchEnd');
  await run(100);
  assert.equal(await scrolled(), 0);
  await pressed(1);
  await context.close();
}
