const { chromium } = require('playwright');
const assert = require('node:assert/strict');

(async () => {
  const origin = process.env.WEB_ADMIN_URL || 'http://127.0.0.1:48083';
  const browser = await chromium.launch({ executablePath: process.env.CHROME_PATH, headless: true });
  const context = await browser.newContext({ viewport: { width: 1280, height: 900 }, extraHTTPHeaders: { Origin: origin } });
  const page = await context.newPage();
  const calls = [], errors = [];
  let loggedIn = false, registered = false, socket;
  let preferences = { remember_me: false, auto_login: false, auto_start: true };
  const device = { device_id: 100, device_name: 'Web contract device', device_type: 'win10', status: 'online' };
  const runtime = () => ({ logged_in: loggedIn, device_id: registered ? 100 : null,
    locale: 'zh-CN', service_session_id: 'web-login-contract', current_device: registered ? device : null,
    active_tunnel_jobs: [], wgvpn_sessions: [], auto_keep_statuses: [], pending_inbound_approvals: [] });
  const publish = () => socket?.send(JSON.stringify({ event: 'service-status-changed', payload: runtime() }));
  page.on('pageerror', error => errors.push(error.stack || error.message));
  await page.routeWebSocket('**/api/events', route => { socket = route; publish(); });
  await page.route('**/api/invoke/flutter_command', route => {
    const request = route.request().postDataJSON();
    calls.push(request);
    let data = null;
    switch (request.t) {
      case 'Status': break;
      case 'GetLoginPreferences': data = preferences; break;
      case 'GetSavedLogin': break;
      case 'Login': loggedIn = true; publish(); break;
      case 'SaveLoginSettings': preferences = { ...preferences, ...request.c }; break;
      case 'RegisterDevice': registered = true; publish(); break;
      case 'GetUserProfile': data = { username: 'web-contract-test', is_pro: true, member_level: 'pro' }; break;
      case 'GetDeviceList': data = registered ? [device] : []; break;
      default: throw new Error('Unexpected UI command: ' + request.t);
    }
    return route.fulfill({ json: { ok: true, value: { t: 'CommandResponse',
      c: { ok: true, data, status: request.t === 'Status' ? runtime() : null } } } });
  });
  async function fill(index, value) {
    await page.getByRole('textbox').nth(index).click({ force: true });
    await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
    await page.keyboard.type(value, { delay: 10 });
  }
  try {
    const unlock = await context.request.post(origin + '/api/web-auth/unlock', { data: { security_code: process.env.WEB_ADMIN_TEST_CODE } });
    assert.equal(unlock.status(), 200);
    await page.goto(origin);
    await page.getByRole('button', { name: '登录', exact: true }).waitFor();
    await fill(0, 'web-contract-test');
    await fill(1, 'example-password');
    await page.getByRole('checkbox', { name: '记住密码', exact: true }).check({ force: true });
    await page.getByRole('checkbox', { name: '自动登录', exact: true }).check({ force: true });
    await page.getByRole('button', { name: '登录', exact: true }).click({ force: true });
    await page.getByRole('button', { name: '更多设备信息', exact: true }).waitFor();
    const login = calls.find(command => command.t === 'Login');
    assert.deepEqual(login.c, { identifier: 'web-contract-test', password: 'example-password' });
    const save = calls.find(command => command.t === 'SaveLoginSettings');
    assert.deepEqual(save.c, { identifier: 'web-contract-test', remember_me: true, auto_login: true });
    assert.equal(calls.filter(command => command.t === 'RegisterDevice').length, 1);
    assert.deepEqual(errors, []);
    console.log(JSON.stringify({ loginRequest: true, loginPreferences: true, registration: true, pageErrors: errors }));
  } catch (error) {
    console.error(await page.locator('body').ariaSnapshot());
    throw error;
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exit(1); });
