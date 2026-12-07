# Registry updates

CI builds the Scroll UI, validates the catalog, logs into the registry and runs
`scripts/push.sh`. That shared script is the explicit catalog used by both CI
and local seeding. Release runs update the existing repositories and tags,
with category metadata pushed before Scroll artifacts.

CI signs in with a Druid API key. Auth issues a short-lived grant for each
repository that the CLI pushes. The existing public repositories and their
visibility stay under platform management.

## Configuration

Set `DRUID_PLATFORM_URL` to the Druid API gateway. Configure two GitHub Actions
secrets with separate registry grants:

- `DRUID_PREVIEW_API_KEY` needs `registry:push` on the preview namespace.
- `DRUID_RELEASE_API_KEY` needs `registry:push` on the release namespace and
  access to the private demo namespace in `SPACEDRUIDS_REGISTRY_NAMESPACE`.

Optional repository variables override the existing defaults:

| Variable | Default |
| --- | --- |
| `SCROLL_REGISTRY_HOST` | `artifacts.druid.gg` |
| `SCROLL_REGISTRY_NAMESPACE` | `druid-team` |
| `SCROLL_PREVIEW_NAMESPACE` | `druid-team-experimental` |
| `SCROLL_REGISTRY_RUNTIME_NAMESPACE` | Release namespace |
| `DRUID_RUNTIME_VERSION` | `v0.1.283` |

CI downloads Druid CLI v1.2.0 and verifies the release checksum.
`DRUID_RUNTIME_VERSION` selects the default workload image tag. Existing
installations can keep their `DRUID_CLI_VERSION` value for that tag.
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
retains its serial default, bounded parallel option and category barrier.

The existing Go tree generator, Scroll validator and UI staging helper remain:
they generate or validate actual artifact content. The CI-only Go API publisher
and workflow parser are removed.

The Scroll UI still needs published Druid UI packages exporting
`ensureFileService`, `addAndRunCommand` and `stopCommand`, and a matching lockfile.
Local unpublished packages do not prove that a clean CI build will pass.
