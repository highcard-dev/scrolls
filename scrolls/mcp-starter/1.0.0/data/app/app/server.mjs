import { McpServer, createMcpHandler } from '@modelcontextprotocol/server';
import { z } from 'zod';

const handler = createMcpHandler(() => {
  const server = new McpServer({ name: 'calculator', version: '1.0.0' });
  server.registerTool('add', {
    description: 'Add two integers.',
    inputSchema: z.object({ a: z.int32(), b: z.int32() }),
    outputSchema: z.object({ sum: z.number().int() }),
    annotations: { readOnlyHint: true },
  }, ({ a, b }) => ({
    content: [{ type: 'text', text: String(a + b) }],
    structuredContent: { sum: a + b },
  }));
  return server;
}, { responseMode: 'auto' });

export function start(port = 8000) {
  return Bun.serve({ port, fetch(request) {
    const path = new URL(request.url).pathname;
    if (path === '/health' && request.method === 'GET') return new Response('ok');
    if (path === '/mcp') return handler.fetch(request);
    return new Response(null, { status: 404 });
  } });
}
if (import.meta.main) start();
