// A link with an address is the browser's link for its menu and for tabs, and
// the view's box for everything else, on `link_probe.zig`.
import assert from 'node:assert/strict';

export async function checkLink(browser, url, errors) {
  const context = await browser.newContext({ viewport: { width: 420, height: 400 }, hasTouch: true });
  const page = await context.newPage();
  page.on('pageerror', e => errors.push(e.message));
  await page.goto(url + '/link-probe.html');
  await page.waitForFunction(() => window.nanoui?.exports.nanoui_web_frames() > 0);
  const layer = page.locator('[data-nanoui-semantics]');
  const link = layer.getByRole('link', { name: 'Run 7', exact: true });
  const cover = layer.getByRole('button', { name: 'Cover', exact: true });
  const said = await layer.getByRole('status').last().elementHandle();
  const reads = text => page.waitForFunction(([node, t]) => node.textContent === t, [said, text], { timeout: 5000 })
    .catch(async () => assert.fail(`the line reads "${await said.textContent()}", not "${text}"`));
  const frames = () => page.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))));
  await link.waitFor();
  assert.equal(await link.evaluate(node => node.tagName), 'A');
  assert.equal(await link.getAttribute('href'), '?run=7');
  const box = await link.boundingBox();
  const at = [box.x + box.width / 2, box.y + box.height / 2];

  // The pointer over the link is over the view's box.
  await page.mouse.move(...at);
  await reads('followed 0, covered 0, hovered');
  assert.equal(await page.evaluate(([x, y]) => document.elementFromPoint(x, y).tagName, at), 'A');
  await page.mouse.move(at[0], 300);
  await reads('followed 0, covered 0');

  // A plain click activates the box once, and the page stays.
  await page.mouse.click(...at);
  await reads('followed 1, covered 0, hovered');
  assert.equal(page.url(), url + '/link-probe.html');

  // A middle or modified click is the browser's, and the box's not.
  const tab = async (act, what) => {
    const opened = context.waitForEvent('page', { timeout: 5000 }).catch(() => assert.fail(`no tab: ${what}`));
    await act();
    const other = await opened;
    await other.waitForURL(url + '/link-probe.html?run=7');
    await other.close();
    await page.bringToFront();
    await frames();
  };
  await tab(() => page.mouse.click(...at, { button: 'middle' }), 'middle click');
  for (const key of ['Control', 'Shift']) {
    await page.keyboard.down(key);
    await tab(() => page.mouse.click(...at), `${key} click`);
    await page.keyboard.up(key);
  }
  await reads('followed 1, covered 0, hovered');

  // A right click leaves the browser its menu, on the link.
  await page.evaluate(() => window.addEventListener('contextmenu', e => {
    window.menu = [e.target.getAttribute('href'), e.defaultPrevented];
  }));
  await page.mouse.click(...at, { button: 'right' });
  assert.deepEqual(await page.evaluate(() => window.menu), ['?run=7', false]);
  await page.keyboard.press('Escape');
  await reads('followed 1, covered 0, hovered');

  // The keyboard, and a screen reader, which clicks without a press.
  await link.focus();
  await frames();
  await page.keyboard.press('Enter');
  await reads('followed 2, covered 0, hovered');
  await page.keyboard.press('Space');
  await reads('followed 3, covered 0, hovered');
  await tab(() => page.keyboard.press('Control+Enter'), 'Ctrl+Return');
  await link.evaluate(node => node.click());
  await reads('followed 4, covered 0, hovered');
  assert.equal(page.url(), url + '/link-probe.html');

  // A tap.
  await page.mouse.move(at[0], 300);
  await reads('followed 4, covered 0');
  await page.touchscreen.tap(...at);
  await page.waitForFunction(node => node.textContent.startsWith('followed 5,'), said, { timeout: 5000 });
  await frames();
  assert.ok((await said.textContent()).startsWith('followed 5,'), 'one tap, one activation');

  // The wheel over the link scrolls the page under it.
  await page.mouse.move(...at);
  await page.mouse.wheel(0, 10);
  await page.waitForFunction(([node, y]) => node.getBoundingClientRect().y < y - 5, [await link.elementHandle(), box.y]);
  await page.mouse.wheel(0, -10);
  await page.waitForFunction(([node, y]) => Math.abs(node.getBoundingClientRect().y - y) < 1, [await link.elementHandle(), box.y]);

  // Under a box, the pointer is the box's.
  await cover.focus();
  await page.keyboard.press('Enter');
  await page.waitForFunction(node => node.style.pointerEvents === 'none', await link.elementHandle(), { timeout: 5000 });
  await page.mouse.click(...at);
  await page.waitForFunction(node => node.textContent.startsWith('followed 5, covered 1'), said, { timeout: 5000 });
  await context.close();
}
