import { test, expect } from 'bun:test';
import { Client, StreamableHTTPClientTransport } from '@modelcontextprotocol/client';
import { start } from './server.mjs';
import { assets, sources } from './catalog.mjs';

test('catalog has distinct IDs, publisher links and previews', () => {
  expect(new Set(assets.map((a) => a.id)).size).toBe(assets.length);
  expect(sources).toHaveLength(5);
  for (const asset of assets) {
    expect(new URL(asset.url).protocol).toBe('https:');
    expect(new URL(asset.image || asset.audio).protocol).toBe('https:');
  }
});
test('private ports isolate UI and MCP and return the same results', async () => {
  const { ui, tools } = start(0, 0, '127.0.0.1');
  const client = new Client({ name: 'test', version: '1' }, { versionNegotiation: { mode: 'auto' } });
  try {
    const get = (path) => fetch(new URL(path, ui.url));
    expect((await get('/')).status).toBe(200);
    expect((await get('/mcp')).status).toBe(404);
    expect((await get('/assets?limit=999')).status).toBe(400);
    expect((await get('/assets?offset=48').then((r) => r.json())).items).toHaveLength(
      assets.length - 48,
    );
    expect((await fetch(new URL('/assets', tools.url))).status).toBe(404);
    await client.connect(new StreamableHTTPClientTransport(new URL('/mcp', tools.url)));
    const args = { query: 'SPACE', source: 'Kenney', type: 'Sprites' };
    const result = await get('/assets?' + new URLSearchParams(args)).then((r) => r.json());
    const call = (name, params) => client.callTool({ name, arguments: params });
    expect(result.items[0].id).toBe('space-shooter-redux');
    expect((await call('search_assets', args)).structuredContent.items).toEqual(result.items);
    expect((await call('get_asset', { id: result.items[0].id })).structuredContent).toEqual(
      result.items[0],
    );
    expect((await call('get_asset', { id: 'missing' })).isError).toBe(true);
    expect((await call('search_assets', { limit: -1 })).isError).toBe(true);
  } finally {
    await client.close();
    tools.stop(true);
    ui.stop(true);
  }
});
