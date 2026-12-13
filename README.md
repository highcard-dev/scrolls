# Scrolls Registry

## keepAliveTraffic

On Kubernetes runtimes, `keepAliveTraffic` is an enforcement rule for job procedures. If the configured pod RX-byte window elapses below the expected traffic threshold, druid stops that procedure cleanly and lets the command run mode decide what runs next.

The game server handles connection and query traffic directly. Traffic to a stopped server does not start it. Use the deployment's Start action to bring it back online.

Minecraft scrolls should use `6mb/30m` on the real runtime `main` port. Server-list pings are small and should not keep a runtime warm; active clients generate recurring keep-alive/play traffic and should keep the runtime alive.
