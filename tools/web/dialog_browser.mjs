// Focus moves, pop-ups and a modal dialog in the browser, on `dialog_probe.zig`.
import assert from 'node:assert/strict';

export async function checkDialog(browser, url, errors) {
  const context = await browser.newContext({ viewport: { width: 420, height: 400 }, hasTouch: true });
  const page = await context.newPage();
  page.on('pageerror', e => errors.push(e.message));
  await page.goto(url + '/dialog-probe.html');
  await page.waitForFunction(() => window.nanoui?.exports.nanoui_web_frames() > 0);
  const layer = page.locator('[data-nanoui-semantics]');
  const button = name => layer.getByRole('button', { name, exact: true });
  const frames = () => page.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))));
  const focused = () => page.evaluate(() => document.activeElement.getAttribute('aria-label'));
  const becomes = name => page.waitForFunction(n => document.activeElement.getAttribute('aria-label') === n, name, { timeout: 5000 })
    .catch(async () => assert.fail(`focus is on ${await focused()}, not ${name}`));

  // The view moves the focus: the DOM goes along, so Return presses the new one.
  await button('Ask').focus();
  await page.keyboard.press('Enter');
  const dialog = layer.getByRole('dialog', { name: 'Discard changes' });
  await dialog.waitFor();
  await becomes('Cancel');
  await page.keyboard.press('Enter');
  await dialog.waitFor({ state: 'detached', timeout: 5000 });
  await becomes('Ask');
  await page.keyboard.press('Enter');
  await dialog.waitFor();

  // Nothing behind a modal dialog is there, and Tab goes round inside it.
  assert.equal(await dialog.getAttribute('aria-modal'), 'true');
  assert.equal(await button('Ask').count(), 0);
  await becomes('Cancel');
  for (const name of ['Kind', 'Query', 'Cancel', 'Kind']) {
    await page.keyboard.press('Tab');
    await frames();
    assert.equal(await focused(), name);
  }
  await page.keyboard.press('Shift+Tab');
  await frames();
  assert.equal(await focused(), 'Cancel');

  const choice = dialog.getByRole('combobox', { name: 'Kind' });
  assert.equal(await choice.textContent(), 'Alpha');
  assert.equal(await choice.getAttribute('aria-expanded'), 'false');
  assert.equal(await dialog.getByRole('searchbox', { name: 'Query' }).count(), 1);

  // The list hangs below the dialog; its rows have elements, and Return picks.
  await choice.focus();
  await page.keyboard.press('Enter');
  const beta = layer.getByRole('menuitem', { name: 'Beta' });
  await beta.waitFor({ timeout: 5000 });
  await becomes('Alpha');
  await page.keyboard.press('Tab');
  await becomes('Beta');
  await page.keyboard.press('Enter');
  await beta.waitFor({ state: 'detached', timeout: 5000 });
  await becomes('Kind');
  assert.equal(await choice.textContent(), 'Beta');

  // Return and Space sent with the arrow, before the DOM's focus has moved:
  // they take the row the arrow went to.
  for (const [key, name] of [['Enter', 'Alpha'], ['Space', 'Beta']]) {
    const chosen = await choice.textContent();
    await choice.focus();
    await page.keyboard.press('Enter');
    await becomes(chosen);
    await frames();
    await Promise.all([page.keyboard.press('ArrowDown'), page.keyboard.press(key)]);
    await beta.waitFor({ state: 'detached', timeout: 5000 });
    await becomes('Kind');
    assert.equal(await choice.textContent(), name, `${key} after ArrowDown`);
  }

  const query = dialog.getByRole('searchbox', { name: 'Query' });
  // The list lies over the search field and over a file button: the pointer on
  // it is the list's, for a mouse and for a finger.
  const attach = layer.getByRole('button', { name: 'Attach' });
  const shared = async (a, b) => {
    const [p, q] = [await a.boundingBox(), await b.boundingBox()];
    const [left, right] = [Math.max(p.x, q.x), Math.min(p.x + p.width, q.x + q.width)];
    const [top, bottom] = [Math.max(p.y, q.y), Math.min(p.y + p.height, q.y + q.height)];
    assert.ok(right > left && bottom > top, 'they overlap');
    return [(left + right) / 2, (top + bottom) / 2];
  };
  const open = async () => {
    await choice.focus();
    await page.keyboard.press('Enter');
    await beta.waitFor({ timeout: 5000 });
    await frames();
  };
  const chooses = async name => {
    await beta.waitFor({ state: 'detached', timeout: 5000 });
    await becomes('Kind');
    assert.equal(await choice.textContent(), name);
  };
  let pickers = 0;
  page.on('filechooser', () => pickers++);
  const alpha = layer.getByRole('menuitem', { name: 'Alpha' });
  for (const press of [(x, y) => page.mouse.click(x, y), (x, y) => page.touchscreen.tap(x, y)]) {
    await open();
    const over = await shared(alpha, query);
    await page.mouse.move(...over);
    await frames();
    assert.notEqual(await page.evaluate(() => window.nanoui.canvas.style.cursor), 'text');
    // What has the DOM's focus as the press ends, before any frame.
    await page.evaluate(() => window.addEventListener('pointerup', () => {
      window.focusAtRelease = document.activeElement.getAttribute('aria-label');
    }, { once: true }));
    await press(...over);
    assert.notEqual(await page.evaluate(() => window.focusAtRelease), 'Query');
    await chooses('Alpha');

    await open();
    await press(...await shared(beta, attach));
    await chooses('Beta');
  }
  assert.equal(pickers, 0, 'the file dialog of a covered button');
  // With nothing over it, the field takes the press.
  await query.click({ force: true });
  await becomes('Query');

  // Text typed before the frame that hands the field the keyboard.
  await query.evaluate(node => {
    node.focus();
    for (const data of ['a', 'b']) node.dispatchEvent(new InputEvent('input', { inputType: 'insertText', data }));
  });
  const said = await dialog.getByRole('status').elementHandle();
  const reads = text => page.waitForFunction(([node, t]) => node.textContent === t, [said, text], { timeout: 5000 })
    .catch(async () => assert.fail(`the field reads "${await said.textContent()}", not "${text}"`));
  await reads('ab');

  // A paste is its own step to undo, apart from the typing before it.
  await page.keyboard.type('c');
  await query.evaluate(node => {
    const data = new DataTransfer();
    data.setData('text/plain', 'de');
    node.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, cancelable: true }));
  });
  await reads('abcde');
  // The demo shell keeps Ctrl+Z for the browser, so it goes to Zig directly.
  await page.evaluate(() => window.nanoui.exports.nanoui_web_key(0, 122, 2, 0));
  await reads('abc');

  // Saving and a new workflow are offered to the view from a field, for
  // either modifier's key: Ctrl (2) and Cmd (8).
  for (const mods of [2, 8]) {
    for (const [key, said] of [['s', 'saved abc'], ['n', 'new abc']]) {
      await page.evaluate(([key, mods]) => window.nanoui.exports.nanoui_web_key(0, key, mods, 0), [key.charCodeAt(0), mods]);
      await reads(said);
    }
  }

  const off = await button('Delete').evaluate(node => node.getBoundingClientRect().toJSON());
  await page.mouse.move(off.x + off.width / 2, off.y + off.height / 2);
  await frames();
  assert.equal(await page.evaluate(() => window.nanoui.canvas.style.cursor), 'not-allowed');
  await context.close();
}
