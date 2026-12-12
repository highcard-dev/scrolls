# Registry updates

CI builds the Scroll UI, validates the catalog, logs into the registry and runs
`scripts/push.sh`. That shared script is the explicit catalog used by both CI
and local seeding. Release runs update the existing repositories and tags,
with category metadata pushed before Scroll artifacts.

Catalog publication uses the existing Harbor registry account to update the
registered OCI repositories. The hosted Steam installer uses a separate Druid
build account.

## Configuration

Catalog publication uses two GitHub Actions secrets:

- `SCROLL_REGISTRY_USER`
- `SCROLL_REGISTRY_PASSWORD`

Optional repository variables override the existing defaults:

| Variable | Default |
| --- | --- |
| `SCROLL_REGISTRY_HOST` | `artifacts.druid.gg` |
| `SCROLL_REGISTRY_NAMESPACE` | `druid-team` |
| `SCROLL_PREVIEW_NAMESPACE` | `druid-team-experimental` |
| `SCROLL_REGISTRY_RUNTIME_NAMESPACE` | Release namespace |
| `DRUID_CLI_VERSION` | `v0.1.257` |

`DRUID_CLI_VERSION` selects the released CLI and default runtime image tag.
`DRUID_SCROLL_RUNTIME_IMAGE` and `DRUID_SCROLL_STEAMCMD_IMAGE` can override the
runtime image references independently. CI downloads the CLI release binary;
it does not check out or build CLI source.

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
Registry updates themselves do not depend on Core publication APIs or a Druid
account.

## Build installed Steam Scrolls on Druid Cloud

In GitHub Actions, open **Prebuild Steam Scrolls**, choose **Run workflow**,
and enter a target such as `cs2server`. To start the same build from a terminal,
run:

```sh
gh workflow run prebuild-lsm.yml --repo highcard-dev/scrolls --ref master -f targets=cs2server
```

Use a comma-separated list to select several games. The scheduled run uses
`all-steam`. The build uses an idle Druid deployment to run the Scroll's
`install` command. The game server stays stopped. The publisher runs
`druid push` with the installed files and returns an immutable OCI digest.

A second idle deployment opens that digest and verifies the installation.
After verification succeeds, the workflow updates the existing prebuild tag.
For CS2 this is `artifacts.druid.gg/druid-team/scroll-lgsm:cs2server-prebuild`.
The Actions job summary records the digest for that run. A failed install or
verification leaves the previous release tag available.

Configure the repository variables `DRUID_PLATFORM_URL` and `DRUID_OPERATOR_URL`
for the hosted platform. Set `DRUID_PREBUILD_API_KEY` as an Actions secret for
the build owner. The owner needs capacity for the installer and permission to
push to `druid-team`. Set `PREBUILD_PLAN` to select a specific eligible plan,
or let the workflow select the least expensive eligible plan.

A platform administrator issues the build key for the owner account. The
provisioning procedure also covers rotation and revocation. [Issue a Druid
Cloud build key](https://github.com/highcard-dev/monorepo/blob/master/apps/services/core/README.md#issue-a-druid-cloud-build-key)
