# Game coldstarters

Each Rust binary in `src/bin` builds one WASI 0.2 command component and one OCI image. Minecraft distributions share the Minecraft binary. Rust Vanilla and Oxide share the Rust binary. Each LinuxGSM game has a separate image. The library handles TCP and UDP sockets and the exit delay. The binaries select compiled game protocols and ship without scripts or game data.

A Scroll declares the image on its `id: coldstart` procedure with `runtime: wasmtime` and `command: [/coldstart.wasm]`. Its existing `expectedPorts` identify the listeners. Druid supplies their resolved numbers and protocols. Display names, map names, and discovery keywords remain Scroll environment settings. The guest exits successfully when the game should start, and the next procedure serves the existing endpoints.

CI builds the components and publishes the OCI images for Linux amd64 and arm64. The release script substitutes the published image digest into each staged copy of the Scroll. The source tag `scroll-build` is a build marker. To publish manually in a development registry, run `bash coldstarter/publish.sh REGISTRY/NAMESPACE TAG REFDIR` and provide `SCROLL_COLDSTARTER_REFERENCES=REFDIR SCROLL_COLDSTARTER_STAGE=all` to `scripts/push.sh`.

## Rollout

1. Deploy Druid runtime support and configure `runtime.wasmtimeRuntimeClass` on a runwasi node pool. Qualify native and Wasm containers, environment propagation, network routing, artifact pulls, and stop/start behavior. Record the current Scroll digests and benchmark memory, idle CPU, and wake-to-ready time.
2. Set `SCROLL_COLDSTARTER_STAGE=canary` in the catalog release workflow to publish Minecraft Vanilla 26.3, Rust Vanilla, and ARK. Upgrade the canary installations by digest. Verify discovery, join, and game traffic, and compare the measurements with Go.
3. Set `SCROLL_COLDSTARTER_STAGE=all` after canary acceptance. Upgrade the remaining installed Scrolls in waves. If a family fails qualification, reapply its prior Scroll digest and restore its prior tag through CI. Stop and start the affected game to apply the selected revision.
4. Retire the Go/Lua coldstarter only after the installed legacy inventory has migrated. Keep the prior images and Scroll digests for rollback through the rollout.

The production workflow defaults to `off` and preserves the existing affected catalog tags. Preview releases publish the changed Scrolls to the preview namespace. Rollback uses the prior catalog revision, game data and services.
