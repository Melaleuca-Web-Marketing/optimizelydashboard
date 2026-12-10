const assert = require('node:assert/strict');
const test = require('node:test');
const { check } = require('../scripts/check-health');

const base = 'https://example.test/campaign-monitor/';
const now = Date.parse('2026-12-10T12:30:00Z');
const fresh = '2026-12-10T12:25:00Z';

function request(overrides = {}, httpStatus = 200) {
  return async url => {
    assert.equal(url.origin, 'https://example.test');
    assert.ok(url.pathname.startsWith('/campaign-monitor/'));
    if (url.pathname.endsWith('/api/projects')) return Response.json({ projects: [{ id: '123' }] });
    if (url.pathname.endsWith('/health')) {
      assert.equal(url.searchParams.get('project_id'), '123');
      return Response.json({ ok: true, projectId: '123', fetchedAt: fresh, cacheMinutes: 15, ...overrides });
    }
    return new Response('<title>Optimizely</title><script src="app.js"></script>', { status: httpStatus });
  };
}

test('HTTP and sync checks pass through the deployment subpath', async () => {
  await check(base, 'http', { request: request(), now });
  await check(base, 'sync', { request: request(), now });
});

test('HTTP checks catch proxy errors and wrong project replies', async () => {
  await assert.rejects(check(base, 'http', { request: request({}, 502), now }), /HTTP 502/);
  await assert.rejects(check(base, 'http', { request: request({ projectId: '456' }), now }), /Invalid health/);
});

test('cached HTTP stays healthy when Optimizely sync is stale or failing', async () => {
  for (const status of [{ fetchedAt: null }, { fetchedAt: '2026-12-10T12:00:00Z' }, { error: 'sync failed' }]) {
    await check(base, 'http', { request: request(status), now });
    await assert.rejects(check(base, 'sync', { request: request(status), now }), /Optimizely sync/);
  }
});
