import { McpServer, createMcpHandler } from '@modelcontextprotocol/server';
import { z } from 'zod';
import { assets, search, sources, types } from './catalog.mjs';

const filters = z.strictObject({
  query: z.string().max(120).optional(),
  type: z.enum(types).optional(),
  source: z.enum(sources).optional(),
  offset: z.number().int().min(0).optional(),
  limit: z.number().int().min(1).max(24).optional(),
});
const reply = (data) => ({
  content: [{ type: 'text', text: JSON.stringify(data) }],
  structuredContent: data,
});
const annotations = { readOnlyHint: true, openWorldHint: false };
const handler = createMcpHandler(
  () => {
    const server = new McpServer({ name: 'druid-assets', version: '1.0.0' });
    server.registerTool(
      'search_assets',
      {
        description:
          'Search curated CC0 game packs by title, tags, type or source. Returns 12 by default. URLs lead to publisher pages, images and audio are previews.',
        inputSchema: filters,
        annotations,
      },
      (args) => reply(search(args)),
    );
    server.registerTool(
      'get_asset',
      {
        description:
          'Get the license, original source page and preview for a game asset ID from search_assets.',
        inputSchema: z.strictObject({ id: z.string().max(100) }),
        annotations,
      },
      ({ id }) => {
        const asset = assets.find((a) => a.id === id);
        return asset
          ? reply(asset)
          : { isError: true, content: [{ type: 'text', text: 'Unknown asset ID' }] };
      },
    );
    return server;
  },
  { responseMode: 'auto' },
);

const files = new Map(
  ['index.html', 'style.css', 'browser.mjs'].map((file) => [
    file === 'index.html' ? '/' : '/' + file,
    Bun.file(import.meta.dir + '/' + file),
  ]),
);
function browser(request) {
  const { pathname, searchParams } = new URL(request.url);
  if (request.method !== 'GET') return new Response(null, { status: 405 });
  if (pathname === '/health') return new Response('ok');
  if (pathname === '/assets') {
    const args = Object.fromEntries(searchParams);
    for (const key of ['offset', 'limit']) if (key in args) args[key] = Number(args[key]);
    const result = filters.safeParse(args);
    if (!result.success) return Response.json({ error: 'Invalid filters' }, { status: 400 });
    return Response.json({ ...search(result.data), sources, types });
  }
  if (!files.has(pathname)) return new Response(null, { status: 404 });
  return new Response(files.get(pathname), {
    headers: {
      'Referrer-Policy': 'no-referrer',
      'Content-Security-Policy':
        "default-src 'self'; img-src https://opengameart.org https://img.itch.zone https://dl.polyhaven.org https://quaternius.com; media-src https://opengameart.org; base-uri 'none'; object-src 'none'",
    },
  });
}
export function start(port = 8000, toolPort = 8001, hostname = '0.0.0.0') {
  const ui = Bun.serve({ hostname, port, fetch: browser });
  const tools = Bun.serve({
    hostname,
    port: toolPort,
    fetch(request) {
      const path = new URL(request.url).pathname;
      if (path === '/health') return new Response('ok');
      return path === '/mcp' ? handler.fetch(request) : new Response(null, { status: 404 });
    },
  });
  return { ui, tools };
}
if (import.meta.main) start();
