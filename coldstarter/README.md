# Game coldstarters

Each Rust binary in `src/bin` builds one WASI 0.2 command component and one OCI image. Minecraft distributions share the Minecraft binary. Rust Vanilla and Oxide share the Rust binary. Each LinuxGSM game has a separate image. The library handles TCP and UDP sockets and the exit delay. The binaries select compiled game protocols and ship without scripts or game data.

A Scroll declares the image on its `id: coldstart` procedure with `runtime: wasmtime` and `command: [/coldstart.wasm]`. Its existing `expectedPorts` identify the listeners. Druid supplies their resolved numbers and protocols. Display names, map names, and discovery keywords remain Scroll environment settings. The guest exits successfully when the game should start, and the next procedure serves the existing endpoints.

CI builds the components and publishes the OCI images for Linux amd64 and arm64. The publisher for these Scrolls comes from the digest-pinned `SCROLL_WASM_RUNTIME_IMAGE` so it uses the same named-volume schema as the deployed runtime. The release script substitutes the published image digest into each staged copy of the Scroll. The source tag `scroll-build` is a build marker. For a development publication, run `bash coldstarter/publish.sh REGISTRY/NAMESPACE TAG REFDIR` and set `SCROLL_COLDSTARTER_REFERENCES=REFDIR`, `SCROLL_COLDSTARTER_STAGE=all`, and `SCROLL_WASM_DRUID_BIN` to a matching runtime CLI before running `scripts/push.sh`.

## Production cutover

1. Qualify the Wasmtime shim on every worker eligible to run a game. Check TCP and UDP discovery, native environment propagation, scheduled volume attachment, and the same-address handoff. Deploy the production runtime with `DRUID_WASM_COLDSTARTER_RUNTIME_CLASS` set to the qualified RuntimeClass.
2. Pause game starts for the maintenance window, preserve the installed game data, and set `SCROLL_WASM_RUNTIME_IMAGE` to the deployed runtime by digest. Set `SCROLL_COLDSTARTER_STAGE=all` and publish the entire Wasm catalog in one release. Update existing games by digest. Druid reuses the bound claim for an adopted installation and preserves its save directory.
3. Reopen game starts after checking discovery, join, and existing saves. Keep errored installations with missing Scroll definitions disabled pending recovery. If verification fails, keep affected starts paused and fix forward.

Before the cutover, `SCROLL_COLDSTARTER_STAGE=off` leaves the existing catalog tags in place. The named-volume package retains the private and public UI files and declares the private package through Druid's single UI slot.
