// Run with node --test test-inference.mjs and nginx, curl and envsubst on PATH.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { createServer, request } from 'node:http';
import { tmpdir } from 'node:os';
import { test } from 'node:test';
import { setTimeout as sleep } from 'node:timers/promises';

test('only owner inference reaches LiteLLM with the scoped key', async (t) => {
  const dir = mkdtempSync(tmpdir() + '/sidebar-');
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const read = (name) => readFileSync(new URL('./1.0.0/data/app/app/' + name, import.meta.url), 'utf8');
  const requests = [];
  let finishStream;
  let registered = false;
  const upstream = createServer(async (req, res) => {
    let body = '';
    for await (const chunk of req) body += chunk;
    if (req.url === '/key/generate') {
      assert.equal(req.headers.authorization, 'Bearer admin');
      assert.deepEqual(JSON.parse(body).allowed_routes, ['/v1/models', '/v1/chat/completions', '/v1/responses']);
      registered = true;
    } else if (req.url !== '/health/readiness') {
      assert.equal(req.headers.authorization, 'Bearer scoped');
      assert.equal(req.headers['x-druid-subject'], undefined);
      assert.equal(req.headers.cookie, undefined);
      if (!registered) res.statusCode = 401;
      requests.push([req.url, body]);
    }
    if (req.url === '/v1/responses') {
      res.setHeader('content-type', 'text/event-stream');
      res.write('data: first\n\n');
      finishStream = () => res.end('data: [DONE]\n\n');
    } else res.end('ok');
  });
  upstream.listen(0, '127.0.0.1');
  await once(upstream, 'listening');
  t.after(() => upstream.close());
  const socket = dir + '/nginx.sock';
  writeFileSync(dir + '/SIDEBAR_KEY', 'scoped');
  writeFileSync(dir + '/LITELLM_MASTER_KEY', 'admin');
  writeFileSync(dir + '/nginx.conf', read('nginx.conf').replace('listen 4001', 'listen unix:' + socket));
  const script = read('sidebar.sh')
    .replaceAll('/tmp/nginx.conf', dir + '/rendered.conf')
    .replaceAll('/scroll/', dir + '/')
    .replaceAll('/credentials/', dir + '/')
    .replace('daemon off;', 'daemon off; pid ' + dir + '/pid;');
  const child = spawn('sh', ['-ec', script], {
    env: {
      ...process.env,
      DRUID_PORT_GATEWAY_INTERNAL_HOST: '127.0.0.1',
      DRUID_PORT_GATEWAY: String(upstream.address().port),
    },
    stdio: 'inherit',
  });
  t.after(async () => {
    if (child.exitCode === null) {
      child.kill();
      await once(child, 'exit');
    }
  });
  const call = (path, method = 'GET', owner = true) =>
    new Promise((resolve, reject) => {
      const req = request(
        {
          socketPath: socket,
          path,
          method,
          headers: owner
            ? {
                'X-Druid-Subject': 'owner',
                'X-Druid-Deployment-Id': 'deployment',
                Authorization: 'Bearer browser',
                Cookie: 'test',
              }
            : {},
        },
        (res) => {
          if (path === '/v1/responses') {
            res.once('data', (chunk) => {
              assert.equal(chunk.toString(), 'data: first\n\n');
              finishStream();
            });
          }
          res.resume();
          res.on('end', () => resolve(res.statusCode));
        },
      );
      req.setTimeout(3000, () => req.destroy(new Error('stream stalled')));
      req.on('error', reject);
      req.end(method === 'POST' ? '{}' : undefined);
    });
  for (let i = 0; i < 100 && !existsSync(socket) && child.exitCode === null; i++) await sleep(50);
  assert.equal(await call('/v1/models', 'GET', false), 403);
  assert.equal(await call('/key/generate', 'POST'), 404);
  assert.equal(await call('/v1/models?override=1'), 404);
  assert.equal(await call('/v1/models', 'POST'), 404);
  assert.equal(await call('/v1/models'), 200);
  assert.equal(await call('/v1/chat/completions', 'POST'), 200);
  assert.equal(await call('/v1/responses', 'POST'), 200);
  assert.deepEqual(requests.slice(-3), [
    ['/v1/models', ''],
    ['/v1/chat/completions', '{}'],
    ['/v1/responses', '{}'],
  ]);
});
