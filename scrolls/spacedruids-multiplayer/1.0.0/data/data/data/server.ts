import { Arena, MAX_PLAYERS } from './game';
import { openScores } from './scores';
import type { ServerWebSocket } from 'bun';

export function startServer({ port = 8080, database = 'highscores.sqlite' } = {}) {
  const scores = openScores(database);
  const arena = new Arena((p, wave) => scores.record(p, wave));
  const sockets = new Set<ServerWebSocket<{ id: number }>>();
  const server = Bun.serve<{ id: number }>({
    port, hostname: '0.0.0.0',
    fetch(req, server) {
      const url = new URL(req.url);
      if (url.pathname === '/health') return Response.json({ status: 'ok', players: sockets.size, wave: arena.wave });
      if (url.pathname === '/highscores') return Response.json(scores.top(), { headers: { 'Access-Control-Allow-Origin': '*' } });
      if (url.pathname !== '/ws') return new Response('SpaceDruids multiplayer backend. /ws /health /highscores', { status: 200 });
      if (arena.players.size >= MAX_PLAYERS) return new Response('Arena full (8 pilots)', { status: 503 });
      const player = arena.join(url.searchParams.get('name') ?? '');
      if (server.upgrade(req, { data: { id: player.id } })) return;
      arena.leave(player.id);
      return new Response('WebSocket upgrade required', { status: 426 });
    },
    websocket: {
      maxPayloadLength: 32,
      backpressureLimit: 64 * 1024,
      closeOnBackpressureLimit: true,
      idleTimeout: 60,
      open(ws) {
        sockets.add(ws);
        const p = arena.players.get(ws.data.id)!;
        ws.send(JSON.stringify({ type: 'welcome', id: p.id, name: p.name }));
        ws.send(JSON.stringify({ type: 'scores', scores: scores.top() }));
        ws.sendBinary(arena.snapshot(p.id));
      },
      message(ws, data) {
        if (typeof data === 'string' || data.length !== 1 || data[0] > 15) { ws.close(1008, 'Expected one control byte (0..15)'); return; }
        arena.input(ws.data.id, data[0]);
      },
      close(ws) { sockets.delete(ws); arena.leave(ws.data.id); },
    },
  });
  const tick = setInterval(() => {
    arena.step();
    for (const ws of sockets) ws.sendBinary(arena.snapshot(ws.data.id));
  }, 1000 / 30);
  let previousScores = '';
  const leaderboard = setInterval(() => {
    const next = JSON.stringify({ type: 'scores', scores: scores.top() });
    if (next !== previousScores) { previousScores = next; for (const ws of sockets) ws.send(next); }
  }, 1000);
  return { server, arena, stop() { clearInterval(tick); clearInterval(leaderboard); for (const ws of sockets) { arena.leave(ws.data.id); ws.close(1001, 'Server stopping'); } server.stop(true); scores.close(); } };
}

// Rebuild with the deployment endpoint before uploading the self-contained UI.
// No Core listing is created or updated here. The shared build writes both scopes.
if (import.meta.main) {
  const app = startServer({ port: Number(process.env.DRUID_PORT_HTTP ?? 8080), database: process.env.SCORES_DB ?? 'highscores.sqlite' });
  console.log(`Multiplayer arena listening on ${app.server.port}; SQLite high scores enabled.`);
  for (const signal of ['SIGTERM', 'SIGINT'] as const) process.on(signal, () => { app.stop(); process.exit(0); });
}
