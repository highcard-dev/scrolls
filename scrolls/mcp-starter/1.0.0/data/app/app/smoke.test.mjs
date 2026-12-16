import { test, expect } from 'bun:test';
import { Client, StreamableHTTPClientTransport } from '@modelcontextprotocol/client';
import { start } from './server.mjs';

test('health and typed tool over Streamable HTTP', async () => {
  const app = start(0);
  const client = new Client({ name: 'smoke', version: '1' }, { versionNegotiation: { mode: 'auto' } });
  try {
    expect((await fetch(new URL('/health', app.url))).status).toBe(200);
    await client.connect(new StreamableHTTPClientTransport(new URL('/mcp', app.url)));
    expect((await client.listTools()).tools[0].outputSchema.properties.sum).toBeDefined();
    const call = (a) => client.callTool({ name: 'add', arguments: { a, b: 3 } });
    expect((await call(4)).structuredContent).toEqual({ sum: 7 });
    expect((await call('4')).isError).toBe(true);
  } finally {
    await client.close();
    app.stop(true);
  }
});
