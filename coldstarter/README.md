# Game coldstarters

Each Rust binary in `src/bin` builds one WASI 0.2 command component and one OCI image. Minecraft distributions share the Minecraft binary. Rust Vanilla and Oxide share the Rust binary. Each LinuxGSM game has a separate image. The library handles TCP and UDP sockets and the exit delay. The binaries select compiled game protocols and ship without scripts or game data.

A Scroll declares the image on its `id: coldstart` procedure with `runtime: wasmtime` and `command: [/coldstart.wasm]`. Its existing `expectedPorts` identify the listeners. Druid supplies their resolved numbers and protocols. Display names, map names, and discovery keywords remain Scroll environment settings. The guest exits successfully when the game should start, and the next procedure serves the existing endpoints.

CI builds the components and publishes the OCI images for Linux amd64 and arm64. The publisher for these Scrolls comes from the digest-pinned `SCROLL_WASM_RUNTIME_IMAGE` so it uses the same named-volume schema as the deployed runtime. The release script substitutes the published image digest into each staged copy of the Scroll. The source tag `scroll-build` is a build marker. For a development publication, run `bash coldstarter/publish.sh REGISTRY/NAMESPACE TAG REFDIR` and set `SCROLL_COLDSTARTER_REFERENCES=REFDIR`, `SCROLL_COLDSTARTER_STAGE=all`, and `SCROLL_WASM_DRUID_BIN` to a matching runtime CLI before running `scripts/push.sh`.

## Rollout

1. Deploy Druid runtime support and configure `runtime.wasmtimeRuntimeClass` on a runwasi node pool. Qualify native and Wasm containers, environment propagation, network routing, artifact pulls, and stop/start behavior. Set `SCROLL_WASM_RUNTIME_IMAGE` to that runtime image by digest. Record the current Scroll digests, snapshot the canary data, and benchmark memory, idle CPU, and wake-to-ready time.
2. Set `SCROLL_COLDSTARTER_STAGE=canary` in the catalog release workflow to publish Minecraft Vanilla 26.3, Rust Vanilla, and ARK. Upgrade by digest after the installed Scroll already has an adopted volume in the new runtime. The worker reuses the bound claim and preserves its existing game directory. Verify the save, discovery, join, and game traffic on each canary, and compare the measurements with Go.
3. Set `SCROLL_COLDSTARTER_STAGE=all` after canary acceptance. Upgrade the remaining installed Scrolls in waves. If a family fails qualification, restore the canary snapshot and saved runtime state. Restore the prior catalog tag through CI. Legacy catalog artifacts use the prior runtime schema.
4. Retire the Go/Lua coldstarter only after the installed legacy inventory has migrated. Keep the prior images and Scroll digests for rollback through the rollout.

The production workflow defaults to `off` and preserves the existing affected catalog tags. Preview releases publish the changed Scrolls to the preview namespace when the runtime publisher is configured. The named-volume package retains the private and public UI files and declares the private package through the runtime’s single UI slot. Existing separately published public apps retain their release lifecycle.
