// What a browser reads of text fields, typing into them, and copying text
// selected on the canvas, on `text_probe.zig`.
import assert from 'node:assert/strict';

export async function checkText(browser, url, errors) {
  const context = await browser.newContext({ viewport: { width: 420, height: 420 } });
  if (browser.browserType().name() === 'chromium')
    await context.grantPermissions(['clipboard-read', 'clipboard-write'], { origin: url });
  const page = await context.newPage();
  page.on('pageerror', e => errors.push(e.message));
  // As an embedder that forwards Ctrl+C to the view.
  await page.route('**/text-probe.html', async route => {
    const response = await route.fetch();
    await route.fulfill({ response, body: (await response.text()).replace("key === 'k' ||", "key === 'c' || key === 'k' ||") });
  });
  // All that Zig hands to the page, where no secret may be.
  await page.addInitScript(() => {
    const parse = JSON.parse;
    window.handed = [];
    JSON.parse = (text, ...rest) => (window.handed.push(text), parse(text, ...rest));
  });
  await page.goto(url + '/text-probe.html');
  await page.waitForFunction(() => window.nanoui?.exports.nanoui_web_frames() > 0);
  const layer = page.locator('[data-nanoui-semantics]');
  const field = name => layer.getByRole('textbox', { name, exact: true });
  const frames = () => page.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))));
  const status = layer.getByRole('status').filter({ hasText: '[' });
  // Input goes to Zig one event a frame: wait for what is wanted, then compare.
  const becomes = async (read, want, message) => {
    let got;
    for (const end = Date.now() + 5000; Date.now() < end; await frames()) {
      got = await read();
      if (JSON.stringify(got) === JSON.stringify(want)) break;
    }
    assert.deepEqual(got, want, message);
  };
  const reads = async (name, value, start = value.length, end = start, direction) => {
    const want = [value, start, end, ...(direction ? [direction] : [])];
    await becomes(() => field(name).evaluate((n, count) =>
      [n.value, n.selectionStart, n.selectionEnd, n.selectionDirection].slice(0, count), want.length), want, name);
  };
  // As Zig holds it.
  const holds = value => becomes(() => status.textContent(), `[${value}]`, 'what Zig holds');

  // Text no one typed here, in a field without the keyboard.
  assert.equal(await field('Preset').inputValue(), 'kept');
  assert.match(await layer.ariaSnapshot(), /textbox "Preset": kept/);

  assert.equal(await layer.getByLabel('PIN', { exact: true }).inputValue(), '');

  await field('Name').focus();
  await frames();
  // The value and the view's state agree from the same frame on.
  await page.evaluate(() => {
    const layer = document.querySelector('[data-nanoui-semantics]');
    const value = layer.querySelector('[aria-label="Name"]');
    const said = [...layer.querySelectorAll('[role="status"]')].find(n => n.textContent.startsWith('['));
    window.disagreed = [];
    window.watching = new MutationObserver(() => {
      if (said.textContent !== `[${value.value}]`) window.disagreed.push([said.textContent, value.value]);
    });
    window.watching.observe(said, { childList: true, characterData: true, subtree: true });
  });
  await page.keyboard.type('hello');
  await reads('Name', 'hello');
  await holds('hello');
  assert.deepEqual(await page.evaluate(() => (window.watching.disconnect(), window.disagreed)), []);
  await page.keyboard.press('ArrowLeft');
  await reads('Name', 'hello', 4);
  await page.keyboard.press('Shift+ArrowLeft');
  await reads('Name', 'hello', 3, 4, 'backward');
  await page.keyboard.type('p');
  await reads('Name', 'helpo', 4);
  // Offsets are the DOM's, in UTF-16.
  await page.keyboard.insertText('😀');
  await reads('Name', 'help😀o', 6);
  await holds('help😀o');
  await page.keyboard.press('Backspace');
  await reads('Name', 'helpo', 4);

  // However long, the text is on one line, so the caret stays in the box.
  assert.ok(await field('Name').evaluate(n => n.scrollHeight < 40));

  // A soft keyboard's delete and a spelling correction come without keys.
  const edit = (inputType, value) => field('Name').evaluate((node, [inputType, value]) => {
    node.value = value;
    node.dispatchEvent(new InputEvent('input', { inputType }));
  }, [inputType, value]);
  await edit('deleteContentBackward', 'hel');
  await edit('historyUndo', 'helpoZZ');
  await reads('Name', 'helpo', 4);
  await holds('helpo');
  await edit('insertReplacementText', 'helpXYo');
  await reads('Name', 'helpXYo', 6);
  await holds('helpXYo');

  // An input method composes beside the text, which stays as it was.
  const client = browser.browserType().name() === 'chromium' ? await context.newCDPSession(page) : null;
  if (client) {
    for (const text of ['に', 'にほん']) {
      await client.send('Input.imeSetComposition', { text, selectionStart: text.length, selectionEnd: text.length });
      await frames();
    }
    const preedit = layer.locator('[data-nanoui-preedit]');
    assert.equal(await preedit.textContent(), 'にほん');
    assert.equal(await preedit.isVisible(), true);
    assert.equal(await preedit.evaluate(n => n.style.left), await field('Name').evaluate(n => n.style.left));
    assert.equal(await field('Name').evaluate(n => n.style.opacity), '0');
    // A frame that redraws the fields leaves the composition alone.
    await page.setViewportSize({ width: 460, height: 420 });
    await layer.getByText('width 460').waitFor({ state: 'attached' });
    assert.match(await field('Name').inputValue(), /にほん/);
    await holds('helpXYo');
    await client.send('Input.insertText', { text: '日本' });
    await reads('Name', 'helpXY日本o', 8);
    await holds('helpXY日本o');
    assert.equal(await preedit.isVisible(), false);
  }

  // A composition given up, or cut off by the focus leaving the page,
  // leaves nothing behind.
  const written = await field('Name').inputValue();
  for (const end of ['compositionend', 'blur']) {
    const left = await field('Name').evaluate((node, end) => {
      node.focus();
      node.dispatchEvent(new CompositionEvent('compositionstart'));
      node.value = 'left over';
      if (end === 'blur') node.blur(); else node.dispatchEvent(new CompositionEvent(end, { data: '' }));
      return node.value;
    }, end);
    assert.equal(left, written, `after ${end}`);
  }
  await field('Name').focus();

  await field('Name').evaluate(node => {
    const data = new DataTransfer();
    data.setData('text/plain', 'PASTE');
    node.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, cancelable: true }));
  });
  const pasted = async () => (await field('Name').inputValue()).includes('PASTE');
  await becomes(pasted, true, 'pasted');
  // The demo shell keeps Ctrl+Z for the browser, so it goes to Zig directly.
  await page.evaluate(() => window.nanoui.exports.nanoui_web_key(0, 122, 2, 0));
  await becomes(pasted, false, 'undone');

  await field('Notes').focus();
  await frames();
  await page.keyboard.type('one');
  await page.keyboard.press('Shift+Enter');
  await page.keyboard.type('two');
  await reads('Notes', 'one\ntwo');

  // Another line break takes one place here, not two.
  await field('Broken').focus();
  await reads('Broken', 'a\nbc', 4);
  await page.keyboard.press('ArrowLeft');
  await reads('Broken', 'a\nbc', 3);

  const secret = layer.getByLabel('Secret', { exact: true });
  await secret.focus();
  await frames();
  await page.keyboard.type('s3cret');
  await frames();
  await frames();
  assert.equal(await secret.inputValue(), '');
  assert.ok(!(await page.evaluate(() => document.documentElement.outerHTML +
    [...document.querySelectorAll('input, textarea')].map(n => n.value).join())).includes('s3cret'));
  assert.ok(!(await layer.ariaSnapshot()).includes('s3cret'));
  const handed = await page.evaluate(() => window.handed.join());
  assert.ok(handed.includes('kept'), 'the values are watched');
  assert.ok(!handed.includes('s3cret') && !handed.includes('hunter2'), 'a password was handed to the page');
  assert.equal(await secret.evaluate(node => {
    node.dispatchEvent(new CompositionEvent('compositionstart'));
    node.dispatchEvent(new CompositionEvent('compositionupdate', { data: 'ô' }));
    const shown = document.querySelector('[data-nanoui-preedit]').checkVisibility();
    node.dispatchEvent(new CompositionEvent('compositionend', { data: '' }));
    return shown;
  }), false, "a password's composition is not shown");

  // Selected on the canvas, scrolled out of view, then copied by the browser's own key.
  await page.evaluate(() => {
    document.addEventListener('copy', e => { window.copied = e.clipboardData.getData('text/plain'); });
  });
  const copied = async () => {
    await page.evaluate(() => { window.copied = undefined; });
    await page.keyboard.press('ControlOrMeta+c');
    await frames();
    return page.evaluate(() => window.copied);
  };
  // The list starts under the password field, at the page's padding.
  const [left, top] = [20, 304];
  await page.mouse.move(left + 1, top + 6);
  await page.mouse.down();
  await frames();
  await page.mouse.move(left + 46, top + 26, { steps: 4 });
  await frames();
  await page.mouse.up();
  await frames();
  assert.equal(await copied(), 'first\nsecond');
  await page.mouse.wheel(0, 2000);
  await page.mouse.move(400, 400);
  await frames();
  await frames();
  assert.equal(await copied(), 'first\nsecond', 'lines scrolled out of view');
  // A field's own selection wins over the page's.
  await field('Preset').focus();
  await page.keyboard.press('ControlOrMeta+a');
  await reads('Preset', 'kept', 0, 4);
  assert.equal(await copied(), 'kept');

  await context.close();
}
