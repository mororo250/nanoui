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
