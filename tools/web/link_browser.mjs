// A link with an address is the browser's link for its menu and for tabs, and
// the view's box for everything else, on `link_probe.zig`.
import assert from 'node:assert/strict';

// The layer alone, on items made up here: which become links, and Tab inside a
// modal dialog.
async function checkItems(page) {
  const made = await page.evaluate(async () => {
    const { createSemantics } = await import('./semantics.js');
    const canvas = document.createElement('canvas');
    document.body.append(canvas);
    const layer = createSemantics(canvas, () => {}, undefined, () => 0n);
    const rect = { x: 0, y: 0, w: 8, h: 8 };
    const item = (id, role, href, more) => ({ id, role, href, label: id, enabled: true, rect, ...more });
    const addresses = ['?a', '/a', 'https://example.com/', 'javascript:alert(1)', ' \u0001JavaScript:alert(1)',
      'java\tscr\nipt:alert(1)', 'data:text/html,x', 'http://['];
    layer.publish(JSON.stringify({ items: [
      ...addresses.map((href, i) => item(String(i + 1), 'link', href)),
      item('20', 'menu_item', '?menu'),
      item('21', 'button', '?button'),
      item('22', 'link', '?off', { enabled: false }),
    ] }));
    const tags = [...layer.root.querySelectorAll('[aria-label]')].map(node => node.tagName);
    layer.publish(JSON.stringify({ items: [
      { id: '30', role: 'dialog', label: 'd', enabled: true, modal: true, rect },
      item('31', 'button', '', { container: '30' }),
      item('32', 'link', '?in', { container: '30' }),
    ] }));
    const stops = [];
    for (let i = 0; i < 3; i++) {
      (document.activeElement ?? canvas).dispatchEvent(new KeyboardEvent('keydown', { key: 'Tab', bubbles: true, cancelable: true }));
      if (!layer.root.contains(document.activeElement)) layer.root.querySelector('[aria-label="31"]').focus();
      stops.push(document.activeElement.getAttribute('aria-label'));
    }
    layer.destroy();
    canvas.remove();
    return { tags, stops };
  });
  assert.deepEqual(made.tags, ['A', 'A', 'A', 'BUTTON', 'BUTTON', 'BUTTON', 'BUTTON', 'BUTTON', 'A', 'BUTTON', 'BUTTON']);
  assert.deepEqual(made.stops, ['31', '32', '31']);
}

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

  // After that press, Return as Firefox clicks it: the key, then a click that
  // says it is a press's.
  await link.evaluate(node => {
    node.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter' }));
    node.dispatchEvent(new MouseEvent('click', { detail: 1, bubbles: true, cancelable: true }));
  });
  await reads('followed 2, covered 0, hovered');

  // The pointer leaves the window from the link.
  await page.mouse.move(-10, -10);
  await reads('followed 2, covered 0');
  await page.mouse.move(...at);
  await reads('followed 2, covered 0, hovered');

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
  await reads('followed 2, covered 0, hovered');

  // A right click leaves the browser its menu, on the link.
  await page.evaluate(() => window.addEventListener('contextmenu', e => {
    window.menu = [e.target.getAttribute('href'), e.defaultPrevented];
  }));
  await page.mouse.click(...at, { button: 'right' });
  assert.deepEqual(await page.evaluate(() => window.menu), ['?run=7', false]);
  await page.keyboard.press('Escape');
  await reads('followed 2, covered 0, hovered');

  // The keyboard, and a screen reader, which clicks without a press.
  await link.focus();
  await frames();
  await page.keyboard.press('Enter');
  await reads('followed 3, covered 0, hovered');
  await page.keyboard.press('Space');
  await reads('followed 4, covered 0, hovered');
  await tab(() => page.keyboard.press('Control+Enter'), 'Ctrl+Return');
  await link.evaluate(node => node.click());
  await reads('followed 5, covered 0, hovered');
  assert.equal(page.url(), url + '/link-probe.html');

  // A tap.
  await page.mouse.move(at[0], 300);
  await reads('followed 5, covered 0');
  await page.touchscreen.tap(...at);
  await page.waitForFunction(node => node.textContent.startsWith('followed 6,'), said, { timeout: 5000 });
  await frames();
  assert.ok((await said.textContent()).startsWith('followed 6,'), 'one tap, one activation');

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
  await page.waitForFunction(node => node.textContent.startsWith('followed 6, covered 1'), said, { timeout: 5000 });
  await checkItems(page);
  await context.close();
}
