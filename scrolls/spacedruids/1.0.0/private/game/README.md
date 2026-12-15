# SpaceDruids

SpaceDruids is a browser-only Rust WASM arcade game. Its OpenUI document
is embedded in the component.

Install Rust with the `wasm32-unknown-unknown` target and wasm-tools 1.262.0.
For a same-origin preview, start Druid locally and build the watched WASM
straight into its public directory. Run this from `private/game/`:

```sh
sh ./compile.sh Cargo.toml /path/to/monorepo/apps/frontends/spa-app/public/spacedruids --document=src/view.openui --watch
```

Open the Druid App Preview:

```text
http://localhost:3000/app-preview?wasm=http%3A%2F%2Flocalhost%3A3000%2Fspacedruids%2Fapp.wasm&live=1
```

For a separate static server, run `sh private/game/build.sh --watch` from the
App directory, serve `dist/` on localhost, and allow the exact Druid origin
through CORS. See the [Druid app guide](https://druid.gg/llm.txt) for hosted
preview requirements. Edit the guest and verify that the open
preview picks up the rebuilt WASM.

Publish through the **Publish SpaceDruids App** workflow. Configure the
`spacedruids-production` GitHub environment with the existing standalone
App ID as `SPACEDRUIDS_APP_ID` and an approved owner credential as the
`DRUID_API_TOKEN` secret. If necessary, create the standalone App once
without linking a deployment, then keep its ID for subsequent releases.
Verify the published App in the browser before making its first release public.

`wit/` contains the canonical Druid UI client, state, host, Canvas, keyboard, animation and audio contracts used by this example. Browser API support must be enabled in the consuming Druid UI host.

Keyboard: arrows/A/D to move, Space to fire, P to pause, R to restart, M to toggle sound. The buttons also support discrete movement/fire for touch users. Sound starts disabled. High scores last for the current page session.
