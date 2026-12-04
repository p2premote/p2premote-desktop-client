const { chromium } = require('playwright');
const assert = require('node:assert/strict');
const path = require('node:path');

(async () => {
  const browser = await chromium.launch({
    executablePath: process.env.CHROME_PATH,
    headless: true,
  });
  const context = await browser.newContext({ viewport: { width: 1280, height: 900 }, acceptDownloads: true,
    extraHTTPHeaders: { Origin: process.env.WEB_ADMIN_URL || 'http://127.0.0.1:48083' } });
  const page = await context.newPage();
  const errors = [];
  let eventReady;
  const eventStatus = new Promise(resolve => { eventReady = resolve; });
  page.on('websocket', socket => socket.on('framereceived', frame => {
    try {
      const event = JSON.parse(frame.payload);
      if (event.event === 'service-status-changed') eventReady(event.payload);
    } catch (_) {}
  }));
  page.on('pageerror', error => errors.push(error.stack || error.message));
  const origin = process.env.WEB_ADMIN_URL || 'http://127.0.0.1:48083';
  const code = process.env.WEB_ADMIN_TEST_CODE;
  let activeTestCode;
  assert.ok(code, 'WEB_ADMIN_TEST_CODE is required');
  async function enableSemantics() {
    await page.locator('flt-glass-pane').waitFor({ state: 'attached' });
    await page.evaluate(() => document.querySelector('flt-semantics-placeholder')?.click());
  }
  async function invoke(type, content) {
    const response = await context.request.post(`${origin}/api/invoke/flutter_command`, {
      data: { t: type, ...(content ? { c: content } : {}) },
    });
    const result = await response.json();
    assert.equal(response.status(), 200, `${type} HTTP status`);
    assert.equal(result.ok, true, `${type} succeeds`);
    return result.value.c.data ?? result.value.c.status ?? result.value.c;
  }
  async function enterCode(value) {
    await page.getByRole('dialog').waitFor({ state: 'hidden' });
    const field = page.getByRole('textbox', { name: /安全码/ });
    await field.click({ force: true });
    await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
    await page.keyboard.press('Control+A');
    await page.keyboard.type(value, { delay: 10 });
    await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
  }
  async function fillField(name, value) {
    const field = page.getByRole('textbox', { name, exact: true });
    await field.click({ force: true });
    await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
    await page.keyboard.press('Control+A');
    await page.keyboard.type(value, { delay: 10 });
    await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
  }
  async function openSettings() {
    await page.getByRole('button', { name: '更多设备信息', exact: true }).waitFor();
    await page.getByRole('button', { name: '设置', exact: true }).click({ force: true });
    await page.getByRole('dialog').waitFor();
  }
  try {
    const denied = await context.request.post(`${origin}/api/invoke/flutter_command`, { data: { t: 'Status' } });
    assert.equal(denied.status(), 401, 'command requires browser authentication');
    await page.goto(origin);
    await enableSemantics();
    await page.getByRole('textbox', { name: /安全码/ }).waitFor();
    await enterCode('incorrect-code');
    await page.getByRole('button', { name: '解锁', exact: true }).click({ force: true });
    await page.locator('[aria-label*="安全码错误"]').waitFor();
    await enterCode(code);
    await page.getByRole('button', { name: '解锁', exact: true }).click({ force: true });
    await page.getByRole('button', { name: '设置', exact: true }).waitFor();
    const status = await invoke('Status');
    assert.equal(typeof status.logged_in, 'boolean');
    assert.equal(status.logged_in, true, 'existing account remains signed in');
    const deviceResult = await invoke('GetDeviceList');
    const devices = Array.isArray(deviceResult) ? deviceResult : deviceResult.data;
    assert.ok(Array.isArray(devices));
    assert.ok(devices.length > 0);
    await page.getByRole('button', { name: '更多设备信息', exact: true }).waitFor();
    const preferences = await invoke('GetConnectionPreferences');
    await invoke('SaveConnectionPreferences', preferences);
    assert.deepEqual(await invoke('GetConnectionPreferences'), preferences);
    await invoke('GetServiceAccessPolicy');
    await invoke('GetAutoKeepStatuses');
    const prohibited = await context.request.post(`${origin}/api/invoke/flutter_command`, { data: { t: 'ShutdownGracefully' } });
    assert.equal(prohibited.status(), 500, 'browser cannot stop the service');
    const crossOrigin = await context.request.post(`${origin}/api/invoke/flutter_command`, {
      headers: { Origin: 'http://untrusted.invalid' }, data: { t: 'Status' },
    });
    assert.equal(crossOrigin.status(), 403);
    const event = await Promise.race([eventStatus, new Promise((_, reject) => setTimeout(() => reject(new Error('No realtime status event')), 10000))]);
    assert.equal(typeof event.logged_in, 'boolean');
    await page.screenshot({ path: path.resolve('web-admin-main.png') });
    await page.getByRole('button', { name: '远程协助', exact: true }).click({ force: true });
    await page.getByRole('button', { name: '建立远程连接', exact: true }).waitFor();
    await page.getByRole('button', { name: '隧道状态', exact: true }).click({ force: true });
    await page.getByRole('button', { name: '我的设备', exact: true }).click({ force: true });
    await openSettings();
    await page.getByRole('button', { name: /跟随系统/ }).click({ force: true });
    await page.getByLabel('深色', { exact: true }).click({ force: true });
    await page.waitForFunction(() => JSON.parse(localStorage.getItem('p2premote-ui') || '{}').theme === 'dark');
    await page.getByRole('button', { name: '关闭', exact: true }).click({ force: true });
    await page.reload();
    await openSettings();
    assert.equal(await page.evaluate(() => JSON.parse(localStorage.getItem('p2premote-ui')).theme), 'dark');
    await page.getByRole('button', { name: '关于与支持', exact: true }).click({ force: true });
    const downloadPromise = page.waitForEvent('download');
    await page.getByLabel('打包并导出日志', { exact: true }).click({ force: true });
    const download = await downloadPromise;
    const logPath = await download.path();
    assert.equal(require('node:fs').readFileSync(logPath).subarray(0, 2).toString(), 'PK');
    await page.getByRole('button', { name: '安全', exact: true }).click({ force: true });
    await page.getByRole('button', { name: 'Web 管理', exact: true }).click({ force: true });
    await page.getByRole('button', { name: '修改安全码', exact: true }).waitFor();
    await page.screenshot({ path: path.resolve('web-admin-settings.png') });
    await fillField('当前安全码', code);
    await fillField('新安全码', `${code}-changed`);
    await fillField('确认安全码', `${code}-changed`);
    await page.mouse.move(850, 550);
    await page.mouse.wheel(0, 500);
    await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
    await page.screenshot({ path: path.resolve('web-admin-code-form.png') });
    const [changeRequest, changeResponse] = await Promise.all([
      page.waitForRequest(request => request.url().endsWith('/api/web-auth/change-security-code')),
      page.waitForResponse(response => response.url().endsWith('/api/web-auth/change-security-code')),
      page.getByRole('button', { name: '修改安全码', exact: true }).click({ force: true }),
    ]);
    const changeBody = changeRequest.postDataJSON();
    assert.equal(changeResponse.status(), 200);
    activeTestCode = changeBody.new_security_code;
    assert.ok(changeBody.new_security_code === `${code}-changed`, 'new security code input matches submitted value');
    await page.getByRole('button', { name: '解锁', exact: true }).waitFor();
    await enterCode(`${code}-changed`);
    const changedUnlockRequest = page.waitForRequest(request => request.url().endsWith('/api/web-auth/unlock'));
    await page.getByRole('button', { name: '解锁', exact: true }).click({ force: true });
    assert.equal((await changedUnlockRequest).postDataJSON().security_code, `${code}-changed`, 'unlock input matches the new security code');
    await openSettings();
    await page.getByRole('button', { name: '安全', exact: true }).click({ force: true });
    await page.getByRole('button', { name: 'Web 管理', exact: true }).click({ force: true });
    await page.getByRole('button', { name: '锁定 Web 界面', exact: true }).click({ force: true });
    await page.getByRole('button', { name: '解锁', exact: true }).waitFor();
    const locked = await context.request.post(`${origin}/api/invoke/flutter_command`, { data: { t: 'Status' } });
    assert.equal(locked.status(), 401);
    const unlock = await context.request.post(`${origin}/api/web-auth/unlock`, { data: { security_code: `${code}-changed` } });
    assert.equal(unlock.status(), 200);
    const restore = await context.request.post(`${origin}/api/web-auth/change-security-code`, {
      data: { current_security_code: `${code}-changed`, new_security_code: code },
    });
    assert.equal(restore.status(), 200);
    activeTestCode = null;
    console.log(JSON.stringify({ authentication: true, deviceCount: devices.length, settings: true,
      commandGuard: true, originGuard: true, realtimeEvents: true, navigation: true,
      preferences: true, themePersistence: true, logDownload: true, securityCodeChange: true,
      locking: true, pageErrors: errors }));
    assert.deepEqual(errors, []);
  } catch (error) {
    await page.screenshot({ path: path.resolve('web-admin-failure.png') }).catch(() => {});
    console.error(await page.locator('body').ariaSnapshot().catch(() => 'No accessibility tree'));
    throw error;
  } finally {
    if (activeTestCode) {
      const unlock = await context.request.post(`${origin}/api/web-auth/unlock`, { data: { security_code: activeTestCode } });
      assert.equal(unlock.status(), 200, 'test security code can be restored');
      const restore = await context.request.post(`${origin}/api/web-auth/change-security-code`, {
        data: { current_security_code: activeTestCode, new_security_code: code },
      });
      assert.equal(restore.status(), 200, 'temporary security code restored');
    }
    await browser.close();
  }
})().catch(error => { console.error(error); process.exit(1); });
