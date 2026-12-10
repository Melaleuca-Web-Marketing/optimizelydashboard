async function check(base, mode, { request = fetch, now = Date.now() } = {}) {
  const root = new URL(base.endsWith('/') ? base : base + '/');
  async function get(route) {
    const reply = await request(new URL(route, root), {
      redirect: 'error', signal: AbortSignal.timeout(8000)
    });
    if (!reply.ok) throw new Error(`${route}: HTTP ${reply.status}`);
    return reply;
  }
  if (mode === 'http') {
    const reply = await get('');
    const html = await reply.text();
    if (!html.includes('Optimizely') || !html.includes('app.js')) {
      throw new Error('Expected the dashboard HTML at the configured URL.');
    }
  }
  const { projects } = await (await get('api/projects')).json();
  if (!Array.isArray(projects) || !projects.length ||
      projects.some(p => typeof p.id !== 'string' || !/^\d+$/.test(p.id))) {
    throw new Error('Invalid dashboard project list.');
  }
  const statuses = await Promise.all(projects.map(async ({ id }) => {
    const status = await (await get('health?project_id=' + id)).json();
    if (status.ok !== true || status.projectId !== id) throw new Error('Invalid health reply for project ' + id);
    return [id, status];
  }));
  if (mode === 'sync') {
    const unhealthy = statuses.filter(([, status]) => {
      const age = now - Date.parse(status.fetchedAt);
      return Boolean(status.error) || !Number.isFinite(age) ||
        !Number.isFinite(status.cacheMinutes) || status.cacheMinutes < 1 ||
        age > (status.cacheMinutes + 5) * 60000 || age < -60000;
    });
    if (unhealthy.length) throw new Error('Failed, missing, or stale Optimizely sync for project(s): ' +
      unhealthy.map(([id]) => id).join(', '));
  }
}

if (require.main === module) {
  const [, , mode, base] = process.argv;
  if (!['http', 'sync'].includes(mode) || !base) {
    console.error('Usage: node scripts/check-health.js http|sync <dashboard-base-url>');
    process.exitCode = 2;
  } else {
    check(base, mode).catch(error => {
      console.error(`Dashboard ${mode} check: ${error.message}`);
      process.exitCode = 1;
    });
  }
}

module.exports = { check };
