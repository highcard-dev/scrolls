# Registry updates

CI builds the Scroll UI, validates the catalog, logs into the registry and runs
`scripts/push.sh`. That shared script is the explicit catalog used by both CI
and local seeding. Release runs update the existing repositories and tags,
with category metadata pushed before Scroll artifacts.

CI updates OCI artifacts for existing repositories without changing visibility or registering new catalog entries.

If a manifest PUT returns HTTP 503 with the registry's explicit quota accounting
retry message, the publisher repeats only that item from the same staged input.
It waits 30, 60, 120, 240, 480 and 600 seconds between attempts. The registry
still checks quota on every request. Persistent failures fail the job. Other
errors, including a quota limit or a permission denial, receive no extra retries.

## Configuration

Set the `DRUID_REGISTRY_CI_API_KEY` secret to a Druid API key scoped to the release, preview and SpaceDruids projects. The workflows use the registry username `druid`. Local callers supply `SCROLL_REGISTRY_USER` and `SCROLL_REGISTRY_PASSWORD`.

Set `SCROLL_WASM_RUNTIME_IMAGE` to a digest-pinned Druid runtime image for preview, release and Steam prebuild publication. The runner must be able to pull it. CI extracts /usr/bin/druid and checks its Scroll module version against go.mod before any pushes. The runtime binary supports registry login and category pushes.

For the Scroll v0.0.3 routing cutover, use the digest from the monorepo
`build-images` job for `druid-team/druid:runtime-<commit>`. Verify it comes
from the deployed routing revision. Set the repository variable to
`artifacts.druid.gg/druid-team/druid@sha256:<digest>` before running preview CI.
The released standalone CLI cannot publish categories. Keep the module check
enabled for previews and releases. Rebuild old bundles with `internal` and
`publicRoutes` before installing them on the new runtime.

Review volume contents before publishing. Omitted `chunks` includes the whole volume, including hidden files. Use `chunks: []` for an empty volume or list the files to include.

Optional repository variables override the existing defaults:

| Variable | Default |
| --- | --- |
| `SCROLL_REGISTRY_HOST` | `artifacts.druid.gg` |
| `SCROLL_REGISTRY_NAMESPACE` | `druid-team` |
| `SCROLL_PREVIEW_NAMESPACE` | `druid-team-experimental` |
| `SCROLL_REGISTRY_RUNTIME_NAMESPACE` | Release namespace |
| `DRUID_CLI_VERSION` | `v0.1.283` |

`DRUID_CLI_VERSION` selects the default game runtime image tag.
`DRUID_SCROLL_RUNTIME_IMAGE` and `DRUID_SCROLL_STEAMCMD_IMAGE` can override the
runtime image references independently.

Same-repository PRs push preview tags suffixed with `-pr<number>` into the
preview namespace without changing release tags or category metadata. Fork
PRs only build and validate. Runtime image references stay in the release
namespace. Both reusable-workflow callers inherit the repository secrets.

## Verification and dependencies

Run `bash scripts/tests/push-parallel.test.sh` and
`bash scripts/validate_all_scrolls.sh` locally. Use `SCROLL_PUSH_DRY_RUN=1 bash
scripts/push.sh` to inspect the catalog without registry writes. The push script
runs up to two pushes concurrently in both previews and releases. Every category
must succeed before any artifact is published. A failed phase waits for its
workers and returns the first failure in launch order. For isolated tests,
set `SCROLL_PUSH_JOBS` to a positive integer. All worker counts use the same queue.

The existing Go tree generator, Scroll validator and UI staging helper remain:
they generate or validate actual artifact content. The CI-only Go API publisher
and workflow parser are removed.

The Scroll UI still needs published Druid UI packages exporting
`ensureFileService`, `addAndRunCommand` and `stopCommand`, and a matching lockfile.
Local unpublished packages do not prove that a clean CI build will pass.
Registry updates themselves do not depend on Core publication APIs or a Druid
account.

## Named volumes

The catalog declares volumes in the source templates. The game server volume is named `data` to preserve its claim and layout. Its on-disk root is `data/data/`. The server mounts the `data` subdirectory of that volume at `/server`, alongside the private and public UI directories in the volume root. Keep the disk size in the template or family variables aligned with the published minimum. Run `make build-tree` and `bash scripts/validate_all_scrolls.sh` after template edits. Publishing does not convert unnamed layouts.
