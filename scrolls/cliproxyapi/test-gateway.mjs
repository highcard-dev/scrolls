import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { once } from 'node:events'
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { createServer } from 'node:http'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { setTimeout as sleep } from 'node:timers/promises'

const app = new URL('./1.0.0/data/gateway/app/', import.meta.url)
const listen = async server => {
  server.listen(0, '127.0.0.1')
  await once(server, 'listening')
  return server.address().port
}

for (const configured of [false, true]) {
  test(configured ? 'provider discovery and inference' : 'empty gateway', async t => {
    const binary = process.env.CLIPROXYAPI_BIN
    assert.ok(binary, 'Set CLIPROXYAPI_BIN to the absolute path of CLIProxyAPI v8.1.29')
    const dir = await mkdtemp(join(tmpdir(), 'gateway-'))
    t.after(() => rm(dir, { recursive: true, force: true }))
    const requests = []
    const provider = createServer(async (req, res) => {
      let body = ''
      for await (const chunk of req) body += chunk
      requests.push({ auth: req.headers.authorization, ...JSON.parse(body) })
      const completion = { id: 'chatcmpl-test', object: 'chat.completion', model: 'fixture',
        choices: [{ index: 0, message: { role: 'assistant', content: 'hello' }, finish_reason: 'stop' }] }
      if (requests.at(-1).stream) {
        res.setHeader('content-type', 'text/event-stream')
        const call = { index: 0, id: 'call_1', type: 'function', function: { name: 'lookup', arguments: '{}' } }
        const chunk = { ...completion, object: 'chat.completion.chunk',
          choices: [{ index: 0, delta: { role: 'assistant', tool_calls: [call] }, finish_reason: 'tool_calls' }] }
        return res.end('data: ' + JSON.stringify(chunk) + '\n\ndata: [DONE]\n\n')
      }
      res.setHeader('content-type', 'application/json')
      res.end(JSON.stringify(completion))
    })
    const upstream = await listen(provider)
    t.after(() => provider.close())
    const reservation = createServer()
    const port = await listen(reservation)
    reservation.close()
    await mkdir(join(dir, 'app'))
    const config = (await readFile(new URL('config.yaml', app), 'utf8'))
      .replace('port: 8317', 'host: 127.0.0.1\n  port: ' + port).replace('/data/auth', dir + '/auth')
    await writeFile(join(dir, 'app/config.yaml'), config)
    const script = (await readFile(new URL('start.sh', app), 'utf8'))
      .replaceAll('/tmp/gateway.yaml', '"$HOME/gateway.yaml"')
      .replace('/data/app', '"$HOME/app"').replace('/CLIProxyAPI/CLIProxyAPI', '"$BIN"')
    const keys = { 'openai-compatibility': [{ name: 'test', 'base-url': 'http://127.0.0.1:' + upstream + '/v1',
      keys: [{ 'api-key': 'fixture-key' }], models: [{ name: 'fixture', alias: 'demo' }] }] }
    const child = spawn('sh', ['-c', script], { cwd: dir,
      env: { HOME: dir, BIN: binary, PATH: process.env.PATH, PROVIDER_KEYS: JSON.stringify(configured ? keys : {}) } })
    t.after(async () => {
      if (child.kill()) await once(child, 'exit')
    })
    let logs = ''
    for (const stream of [child.stdout, child.stderr]) stream.on('data', data => { logs += data })
    const get = (path, opts) => fetch('http://127.0.0.1:' + port + path, { signal: AbortSignal.timeout(5000), ...opts })
    for (let i = 0; i < 100; i++) {
      if ((await get('/healthz').catch(() => null))?.ok) break
      assert.ok(i < 99 && child.exitCode === null, logs)
      await sleep(50)
    }
    for (const path of ['/v0/management/config', '/v8/management/config', '/management.html']) assert.equal((await get(path)).status, 404, path)
    const models = await get('/v1/models')
    assert.equal(models.status, 200, logs)
    assert.deepEqual((await models.json()).data.map(model => model.id), configured ? ['demo'] : [])
    if (!configured) return
    for (const [path, content] of [['chat/completions', { messages: [{ role: 'user', content: 'hi' }] }], ['responses', { input: 'hi' }]]) {
      const result = await get('/v1/' + path, { method: 'POST', headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ model: 'demo', ...content }) })
      const body = await result.text()
      assert.equal(result.status, 200, body)
      assert.match(body, /hello/)
      assert.equal(requests.at(-1).auth, 'Bearer fixture-key')
      assert.equal(requests.at(-1).model, 'fixture')
    }
    const stream = await get('/v1/chat/completions', { method: 'POST', headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ model: 'demo', stream: true, messages: [{ role: 'user', content: 'hi' }],
        tools: [{ type: 'function', function: { name: 'lookup', parameters: { type: 'object' } } }] }) })
    assert.match(stream.headers.get('content-type'), /text\/event-stream/)
    const events = await stream.text()
    assert.match(events, /tool_calls.*lookup/)
    assert.match(events, /data: \[DONE\]/)
    assert.equal(requests.at(-1).tools[0].function.name, 'lookup')
    assert.doesNotMatch(logs, /fixture-key/)
  })
}
