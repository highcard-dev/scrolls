# Druid Asset Library

The Scroll serves a private web catalog on the library port (8000) and a separate
private Streamable HTTP MCP endpoint on the tools port (8001, path `/mcp`).
Use Druid's assigned routes. Publication to Druid MCP is a separate owner action.
The web UI loads image and audio previews from external hosts. Opening a source
page takes the visitor to the publisher for download. No downloads are mirrored.

## Local development

From `1.0.0/data/app/app`, run `bun install --ignore-scripts --frozen-lockfile`,
then `bun test`. For a loopback preview use
`bun -e "import {start} from './server.mjs'; start(18480,18481,'127.0.0.1')"`.
Open http://127.0.0.1:18480/ and connect an MCP client to
http://127.0.0.1:18481/mcp. Call `search_assets` with
`{"query":"space","type":"Sprites"}`, then `get_asset` with
`{"id":"space-shooter-redux"}`. The catalog is read-only. Search defaults to
12 entries per page and accepts a limit up to 24 and a zero-based offset.

## Curation

The catalog is a reviewed snapshot, refreshed by editing `catalog.json`.
Check each original listing for CC0 before inclusion, including the license field
on itch.io and OpenGameArt. Kenney entries use the artist's OpenGameArt pages.
For Poly Haven use the diffuse texture itself, not example renders.
The CC0 label describes the listed assets and does not grant rights to the
publishers' web pages, branding or preview images. Use unique IDs, HTTPS links,
one preview field (image or audio), and the existing categories where possible.
Check preview hosts against the browser content security policy in server.mjs.
Test in a clean checkout before packaging to keep node_modules out of the volume.
