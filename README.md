# Scrolls Registry

## keepAliveTraffic

On Kubernetes runtimes, `keepAliveTraffic` is an enforcement rule for job procedures. If the configured pod RX-byte window elapses below the expected traffic threshold, druid stops that procedure cleanly and lets the command run mode decide what runs next.

For Minecraft coldstarter scrolls, attach `keepAliveTraffic` to the real runtime procedure's `main` expected port. Do not attach it to the coldstarter procedure; the standby listener must remain available while idle.

Minecraft scrolls should use `6mb/30m` on the real runtime `main` port. Server-list pings are small and should not keep a runtime warm; active clients generate recurring keep-alive/play traffic and should keep the runtime alive.

## MCP starter

Copy `scrolls/mcp-starter/1.0.0/data/app/app` to a temporary directory.
With Bun 1.3.8 run `bun install --frozen-lockfile`, `bun test` and `bun start`.
The SDK serves a typed integer addition tool on POST /mcp and GET /health
checks readiness. Local access has no gateway authentication. The Scroll
uses a protected HTTP route by default and installs pinned dependencies
at startup, requiring registry egress. Customize the schemas and handler
together, then validate the catalog and package without node_modules.

For deliberate anonymous access add this field to the tools port
(using a block mapping instead of the inline mapping).

```yaml
publicRoutes:
  - method: POST
    path: {type: Exact, value: /mcp}
```

This opens the entire server, even tools excluded from Druid search.
Publish the selected tools separately through My MCPs. Public listing
requires explicit browser confirmation. GET /health alone grants no MCP access.

Before releasing, update the digest-pinned runtime publisher to one embedding
the exact Scroll version in go.mod. The installer checks the binary's Go
build information. Coordinate a matching release and runtime image first.
