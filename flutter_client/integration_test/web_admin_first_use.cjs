const { chromium } = require('playwright');
const assert = require('node:assert/strict');

(async () => {
  const origin = process.env.WEB_ADMIN_URL || 'http://127.0.0.1:48083';
  const code = process.env.WEB_ADMIN_TEST_CODE;
  const firstTrust = process.argv.includes('--first-trust');
  const denySource = process.argv.includes('--deny-source');
  assert.ok(code);
  const browser = await chromium.launch({ executablePath: process.env.CHROME_PATH, headless: true });
  const context = await browser.newContext({ viewport: { width: 1280, height: 900 } });
  const page = await context.newPage();
  const errors = [];
  let completeRequests = 0;
  if (firstTrust) {
    let configured = false;
    await page.route('**/api/web-auth/status', route => configured ? route.continue() : route.fulfill({
      json: { authenticated: false, security_code_required: false, first_trust_pending: true, source_ip: '10.10.100.170' },
    }));
    await page.route('**/api/web-auth/claim-first-trust', route => route.fulfill({ json: { ok: true } }));
    await page.route('**/api/web-auth/complete-first-trust', route => {
      const body = route.request().postDataJSON();
      assert.equal(body.new_security_code, code);
      assert.equal(body.allowed_cidr, '10.10.100.170/32');
      completeRequests++;
      configured = true;
      return route.fulfill({ json: { ok: true, source_allowed: !denySource, allowed_cidr: body.allowed_cidr } });
    });
  }
  page.on('pageerror', error => errors.push(error.stack || error.message));
  async function fill(name, value) {
    await page.getByRole('textbox', { name, exact: true }).click({ force: true });
    await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
    await page.keyboard.press('Control+A');
    await page.keyboard.type(value, { delay: 10 });
    await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
  }
  try {
    await page.goto(origin);
    await page.getByRole('button', { name: '保存安全码', exact: true }).waitFor();
    assert.equal(await page.getByRole('button', { name: '设置', exact: true }).count(), 0);
    await fill('安全码', '1234');
    await fill('确认安全码', '5678');
    await page.getByRole('button', { name: '保存安全码', exact: true }).click({ force: true });
    await page.locator('[aria-label*="两次输入的安全码不一致"]').waitFor();
    if (!firstTrust) {
      await fill('安全码', '0000');
      await fill('确认安全码', '0000');
      await page.getByRole('button', { name: '保存安全码', exact: true }).click({ force: true });
      await page.locator('[aria-label*="新安全码至少需要 4 个字符"]').waitFor();
    }
    await fill('安全码', code);
    await fill('确认安全码', code);
    await page.getByRole('button', { name: '保存安全码', exact: true }).click({ force: true });
    if (firstTrust) {
      await page.getByRole('button', { name: '确认保存', exact: true }).waitFor();
      assert.equal(completeRequests, 0, 'first-trust settings wait for confirmation');
      await page.getByRole('button', { name: '确认保存', exact: true }).click({ force: true });
      await page.getByRole('dialog').waitFor({ state: 'hidden' });
      if (denySource) {
        await page.locator('[aria-label*="当前浏览器已不在允许范围内"]').waitFor();
        assert.equal(completeRequests, 1);
        assert.deepEqual(errors, []);
        console.log(JSON.stringify({ firstTrustProtocol: true, excludedSourceMessage: true, pageErrors: errors }));
        return;
      }
    }
    await page.getByRole('button', { name: '解锁', exact: true }).waitFor();
    await fill('安全码', code);
    await page.getByRole('button', { name: '解锁', exact: true }).click({ force: true });
    await page.getByRole('button', { name: '更多设备信息', exact: true }).waitFor();
    assert.deepEqual(errors, []);
    console.log(JSON.stringify({ firstUse: !firstTrust, firstTrustProtocol: firstTrust,
      mismatchValidation: true, securityCodePolicy: !firstTrust, unlockAfterSetup: true, pageErrors: errors }));
  } catch (error) {
    console.error(await page.locator('body').ariaSnapshot());
    throw error;
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exit(1); });
