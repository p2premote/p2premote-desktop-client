const { chromium } = require('playwright');
const assert = require('node:assert/strict');

(async () => {
  const origin = process.env.WEB_ADMIN_URL || 'http://127.0.0.1:48083';
  const code = process.env.WEB_ADMIN_TEST_CODE;
  const peerIp = process.env.WEB_ADMIN_TEST_PEER_IP;
  assert.ok(code && peerIp, 'A test security code and peer IP are required');
  const browser = await chromium.launch({ executablePath: process.env.CHROME_PATH, headless: true });
  const context = await browser.newContext({ viewport: { width: 1280, height: 900 }, extraHTTPHeaders: { Origin: origin } });
  const page = await context.newPage();
  const frames = [];
  const errors = [];
  page.on('pageerror', error => errors.push(error.stack || error.message));
  page.on('websocket', socket => socket.on('framereceived', frame => {
    const event = JSON.parse(frame.payload);
    if (event.event === 'service-status-changed') frames.push(event.payload);
  }));
  async function command(type, content) {
    const response = await context.request.post(origin + '/api/invoke/flutter_command', {
      data: { t: type, ...(content ? { c: content } : {}) },
    });
    const result = await response.json();
    assert.equal(response.status(), 200, type);
    assert.equal(result.ok, true, type);
    return result.value.c.data ?? result.value.c.status ?? result.value.c;
  }
  let peer, started = false;
  const ready = (status) => (status.wgvpn_sessions || []).some(session =>
    session.peer_device_id === peer.device_id && session.is_active &&
    !session.approval_pending && session.health_state !== 'degraded' && session.latency_ms != null);
  try {
    const unlock = await context.request.post(origin + '/api/web-auth/unlock', { data: { security_code: code } });
    assert.equal(unlock.status(), 200);
    const result = await command('GetDeviceList');
    const devices = Array.isArray(result) ? result : result.data;
    peer = devices.find(device => device.lan_ip === peerIp && device.status === 'online');
    assert.ok(peer, 'The selected test peer must be online');
    const initial = await command('Status');
    assert.ok(!(initial.wgvpn_sessions || []).some(session => session.peer_device_id === peer.device_id), 'Test peer has no existing tunnel');
    assert.ok(!(initial.auto_keep_statuses || []).some(entry => entry.target_device_id === peer.device_id && entry.enabled), 'Automatic reconnection is disabled for the test peer');
    await page.goto(origin);
    await page.getByRole('button', { name: '更多设备信息', exact: true }).waitFor();
    const name = peer.device_alias?.trim() || peer.device_name;
    await page.getByLabel(name).first().click({ force: true });
    const connect = page.getByRole('button', { name: '建立隧道', exact: true });
    await connect.waitFor();
    assert.equal(await connect.isEnabled(), true);
    started = true;
    await connect.click({ force: true });
    const deadline = Date.now() + 90000;
    let connected = false;
    while (Date.now() < deadline) {
      const status = await command('Status');
      if (ready(status)) { connected = true; break; }
      const failed = (status.active_tunnel_jobs || []).find(job => job.peer_device_id === peer.device_id && job.state === 'failed');
      if (failed) throw new Error(failed.message || 'Tunnel job failed');
      await new Promise(resolve => setTimeout(resolve, 1000));
    }
    assert.equal(connected, true, 'Tunnel passes its health check');
    await page.getByRole('button', { name: '断开隧道', exact: true }).waitFor();
    assert.ok(frames.some(ready), 'Browser receives the connected status through WebSocket');
    await page.getByRole('button', { name: '断开隧道', exact: true }).click({ force: true });
    await page.getByRole('dialog').getByRole('button', { name: '断开隧道', exact: true }).click({ force: true });
    await page.getByRole('dialog').waitFor({ state: 'hidden' });
    const final = await command('Status');
    assert.ok(!(final.wgvpn_sessions || []).some(session => session.peer_device_id === peer.device_id));
    started = false;
    assert.deepEqual(errors, []);
    console.log(JSON.stringify({ browserConnect: true, tunnelHealth: true, realtimeConnectedState: true, browserDisconnect: true, pageErrors: errors }));
  } catch (error) {
    console.error(await page.locator('body').ariaSnapshot());
    throw error;
  } finally {
    if (started) {
      const status = await command('Status');
      const job = (status.active_tunnel_jobs || []).find(job => job.peer_device_id === peer.device_id);
      if (job && ['running', 'waiting'].includes(job.state)) {
        await command('StopActiveTunnelJob', { peer_device_id: peer.device_id });
      }
      if ((status.wgvpn_sessions || []).some(session => session.peer_device_id === peer.device_id)) {
        await command('StopActiveTunnel', { peer_device_id: peer.device_id });
      }
    }
    await browser.close();
  }
})().catch(error => { console.error(error); process.exit(1); });
