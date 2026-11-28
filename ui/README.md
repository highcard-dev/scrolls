# Scroll configuration admin UI

Non-Minecraft game-server Scrolls receive this sandboxed configuration editor during publication. Minecraft uses the Rust dashboard in `../ui-minecraft`. Staging generates a family manifest, copies the self-contained `dist/app.wasm` into `private/dist/`, and adds the private UI entry to the staged `scroll.yaml`.

Minecraft variants share one typed `server.properties` schema. Other families expose their native configuration files and always retain a lossless Raw view, so newly introduced or uncommon options remain editable even before a typed control is added.

The editor behavior and its tests live in `src/config-editor`. Druid UI 4 builds `src/app.ts` into a WASM guest; `src/view.openui` composes the interface from the SPA's restricted Druid/shadcn component library. The guest prepares schema-driven field data and owns parsing, validation, secret masking, lossless edits and save verification. The SPA only renders reusable controls and provides scoped file-service tools; it has no Minecraft-specific editor implementation.

Components accept content and actions, plus optional `padding` and `margin` tokens (`none`, `xs`, `sm`, `md`, `lg`). Druid controls all other appearance. Change actions retain their contextual parameters and receive the changed `value` (a string for text/numeric/select inputs, a boolean for switches and checkboxes).

Use Node.js 24 or newer. The lockfile pins the published Druid UI SDK to `4.0.0-rc.3`.

Rebuild the UI after changing its source:

```bash
cd ui
npm ci
npm test
npm run type-check
npm run build
```

Then run `go test ./scripts/stage-scroll-ui` and `./scripts/validate_ui_coverage.sh` before publishing.

The pinned SDK embeds the OpenUI source in the `druid:openui/v1` section of the component. Commit the rebuilt `dist/app.wasm` when the editor changes.
