// The cursor on the canvas and the roles and states in the semantic DOM, from
// Zig to the page, on `a11y_probe.zig`.
import assert from 'node:assert/strict';

export async function checkRolesAndCursor(browser, url, errors) {
  const context = await browser.newContext({ viewport: { width: 420, height: 400 } });
  const page = await context.newPage();
  page.on('pageerror', e => errors.push(e.message));
  await page.goto(url + '/a11y-probe.html');
  await page.waitForFunction(() => window.nanoui?.exports.nanoui_web_frames() > 0);
  const layer = page.locator('[data-nanoui-semantics]');
  const opener = layer.getByRole('button', { name: 'File', exact: true });
  const field = layer.getByRole('textbox', { name: 'Name' });
  // The second status is the view's; the first is where announcements go.
  const status = layer.getByRole('status').nth(1);
  await field.waitFor();

  assert.equal(await opener.getAttribute('aria-expanded'), 'false');
  assert.equal(await field.getAttribute('aria-invalid'), 'true');
  const description = await field.evaluate(node => document.getElementById(node.getAttribute('aria-describedby'))?.textContent);
  assert.equal(description, 'A name is needed');
  const dialog = layer.getByRole('dialog', { name: 'Discard changes' });
  assert.equal(await dialog.getByRole('button', { name: 'Discard' }).count(), 1);
  assert.equal(await layer.getByRole('status').count(), 2);
  assert.equal(await status.textContent(), '');
  const region = await status.elementHandle();

  // The cursor over what the pointer is on.
  const cursorAt = async locator => {
    const box = await locator.evaluate(node => node.getBoundingClientRect().toJSON());
    await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2);
    await page.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))));
    return page.evaluate(() => window.nanoui.canvas.style.cursor);
  };
  assert.equal(await cursorAt(field), 'text');
  assert.equal(await cursorAt(opener), 'pointer');
  // The splitter has no element of its own: it is between the opener and the field.
  const [above, below] = await Promise.all([opener, field].map(l => l.evaluate(n => n.getBoundingClientRect().toJSON())));
  await page.mouse.move(100, (above.bottom + below.top) / 2);
  await page.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))));
  assert.equal(await page.evaluate(() => window.nanoui.canvas.style.cursor), 'col-resize');
  await page.mouse.move(400, 380);
  await page.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))));
  assert.equal(await page.evaluate(() => window.nanoui.canvas.style.cursor), 'default');

  await opener.press('Enter');
  const menu = layer.getByRole('menu', { name: 'File' });
  await menu.waitFor();
  assert.equal(await opener.getAttribute('aria-expanded'), 'true');
  const wrap = menu.getByRole('menuitemcheckbox', { name: 'Wrap' });
  assert.equal(await wrap.getAttribute('aria-checked'), 'false');
  assert.equal(await menu.getByRole('menuitemradio', { name: 'Sans' }).getAttribute('aria-checked'), 'true');
  await wrap.press('Enter');
  await page.waitForFunction(node => node.getAttribute('aria-checked') === 'true', await wrap.elementHandle());
  await menu.getByRole('menuitem', { name: 'Save' }).press('Enter');
  await menu.waitFor({ state: 'detached' });
  await page.waitForFunction(node => node.textContent === 'Saved', region);
  assert.equal(await region.evaluate(node => node.isConnected), true, 'the status keeps its node');

  await field.focus();
  // Text is taken once a frame has given the field the keyboard.
  await page.waitForFunction(node => node.getAttribute('aria-current') === 'true', await field.elementHandle());
  await page.keyboard.type('Ada');
  await page.waitForFunction(node => !node.hasAttribute('aria-invalid'), await field.elementHandle());
  assert.equal(await field.getAttribute('aria-describedby'), null);
  await context.close();
}
