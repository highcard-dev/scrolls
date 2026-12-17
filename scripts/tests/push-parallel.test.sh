#!/usr/bin/env bash

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
push_script="$repo_root/scripts/push.sh"
fake_druid_source="$repo_root/scripts/tests/fixtures/fake-druid.sh"
tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT
fake_druid="$tmp_dir/fake-druid"
cp "$fake_druid_source" "$fake_druid"
chmod +x "$fake_druid"
mkdir -p "$tmp_dir/bin"
cp "$repo_root/scripts/tests/fixtures/fake-stage-go.sh" "$tmp_dir/bin/go"
chmod +x "$tmp_dir/bin/go"
export PATH="$tmp_dir/bin:$PATH"
export DRUID_CLI_VERSION="${DRUID_CLI_VERSION:-test-runtime}"
unset DRUID_SCROLL_RUNTIME_IMAGE DRUID_SCROLL_STEAMCMD_IMAGE
export SCROLL_COLDSTARTER_STAGE=all
export SCROLL_COLDSTARTER_REFERENCES="$tmp_dir/coldstarter-references"
mkdir -p "$SCROLL_COLDSTARTER_REFERENCES"
for source in "$repo_root"/coldstarter/src/bin/*.rs; do
  game=$(basename "$source" .rs)
  printf 'artifacts.druid.gg/druid-team/coldstarter-%s@sha256:%064d\n' "$game" 1 > "$SCROLL_COLDSTARTER_REFERENCES/$game"
done


fail() {
  echo "FAIL: $*" >&2
  exit 1
}

assert_equals() {
  local expected="$1"
  local actual="$2"
  local message="$3"
  [[ "$actual" = "$expected" ]] || fail "$message (expected $expected, got $actual)"
}

reset_state() {
  rm -rf "$tmp_dir/state"
  mkdir -p "$tmp_dir/state"
}

peak_concurrency() {
  awk '
    $1 == "start" { active++; if (active > peak) peak = active }
    $1 == "end"   { active-- }
    END { print peak + 0 }
  ' "$tmp_dir/state/events.log"
}

category_dry_run="$(
  SCROLL_PUSH_DRY_RUN=1 \
  SCROLL_PUSH_CATEGORIES=1 \
  SCROLL_PUSH_ARTIFACTS=0 \
    bash "$push_script"
)"
artifact_dry_run="$(
  SCROLL_PUSH_DRY_RUN=1 \
  SCROLL_PUSH_CATEGORIES=0 \
  SCROLL_PUSH_ARTIFACTS=1 \
    bash "$push_script"
)"
[[ "$artifact_dry_run" == *"scroll-spacedruids:1.0.0 ./scrolls/spacedruids/1.0.0"* ]] || \
  fail "release catalog must include the self-contained SpaceDruids Scroll"
[[ "$artifact_dry_run" == *"scroll-spacedruids-multiplayer:1.0.0 ./scrolls/spacedruids-multiplayer/1.0.0"* ]] || \
  fail "release catalog must include the multiplayer backend Scroll"
[[ "$artifact_dry_run" != *"scroll-gunter3"* ]] || fail "local game must not appear in the release catalog"
[[ "$artifact_dry_run" == *"artifacts.druid.gg/druid-team/scroll-minecraft-spigot:1.17"* ]] || \
  fail "release pushes must update the existing repositories and tags"
[[ "$artifact_dry_run" == *"artifacts.druid.gg/druid-team/scroll-minecraft-forge:26.3 ./scrolls/minecraft/forge/26.3"* ]] || \
  fail "release pushes must include the new Forge 26.3 Scroll"
[[ "$artifact_dry_run" == *"-i artifacts.druid.gg/druid-team/druid:${DRUID_CLI_VERSION}"* ]] || \
  fail "release pushes must preserve runtime image references"
[[ "$category_dry_run" == *"artifacts.druid.gg/druid-team/scroll-minecraft-spigot"* ]] || \
  fail "category metadata must retain the configured registry namespace"
private_demos="$(SCROLL_PUSH_DRY_RUN=1 SCROLL_DEMO_REGISTRY_NAMESPACE=druid-team-private bash "$push_script")"
for game in spacedruids spacedruids-multiplayer; do
  [[ "$private_demos" == *"push category artifacts.druid.gg/druid-team-private/scroll-$game "* ]] ||
    fail "missing private demo category for $game"
  [[ "$private_demos" == *"artifacts.druid.gg/druid-team-private/scroll-$game:1.0.0 "* ]] ||
    fail "missing private demo artifact for $game"
  [[ "$private_demos" != *"artifacts.druid.gg/druid-team/scroll-$game:1.0.0 "* ]] ||
    fail "demo leaked into the team registry namespace"
done
[[ "$private_demos" == *"artifacts.druid.gg/druid-team/scroll-minecraft-spigot:1.17 "* ]] ||
  fail "private demos must not move other releases"
expected_categories="$(printf '%s\n' "$category_dry_run" | grep -Ec '^"?druid"? push category ')"
expected_artifacts="$(printf '%s\n' "$artifact_dry_run" | grep -Ec '^"?druid"? push ')"
filtered_dry_run="$(SCROLL_PUSH_DRY_RUN=1 SCROLL_PUSH_CATEGORIES=0 SCROLL_PUSH_SOURCE_FILTER=/minecraft/ bash "$push_script")"
assert_equals "$(printf '%s\n' "$artifact_dry_run" | grep -c '/minecraft/')" \
  "$(printf '%s\n' "$filtered_dry_run" | grep -c '/minecraft/')" \
  "source filtering must preserve every Minecraft artifact"
if printf '%s\n' "$filtered_dry_run" | grep -qv '/minecraft/'; then
  fail "source filtering must exclude unrelated artifacts"
fi

preview_dry_run="$(
  SCROLL_PUSH_DRY_RUN=1 \
  SCROLL_PUSH_CATEGORIES=0 \
  SCROLL_REGISTRY_NAMESPACE=druid-team-experimental \
  SCROLL_REGISTRY_RUNTIME_NAMESPACE=druid-team \
  SCROLL_TAG_SUFFIX=-pr123 \
    bash "$push_script"
)"
[[ "$preview_dry_run" == *"artifacts.druid.gg/druid-team-experimental/scroll-minecraft-spigot:1.17-pr123"* ]] || \
  fail "preview pushes must use the preview namespace and tag suffix"
[[ "$preview_dry_run" == *"-i artifacts.druid.gg/druid-team/druid:${DRUID_CLI_VERSION}"* ]] || \
  fail "preview pushes must leave runtime images in the release namespace"
[[ "$preview_dry_run" == *"-i artifacts.druid.gg/druid-team/druid:${DRUID_CLI_VERSION}-steamcmd"* ]] || \
  fail "preview pushes must preserve the SteamCMD runtime image"

serial_dry_run="$(SCROLL_PUSH_DRY_RUN=1 SCROLL_PUSH_JOBS=1 bash "$push_script")"
parallel_dry_run="$(SCROLL_PUSH_DRY_RUN=1 SCROLL_PUSH_JOBS=4 bash "$push_script")"
assert_equals "$serial_dry_run" "$parallel_dry_run" \
  "dry-run catalog output must stay deterministic across job counts"

reset_state
if SCROLL_PUSH_JOBS=0 \
  DRUID_BIN="$fake_druid" \
  FAKE_DRUID_STATE_DIR="$tmp_dir/state" \
    bash "$push_script" >"$tmp_dir/invalid.out" 2>"$tmp_dir/invalid.err"; then
  fail "SCROLL_PUSH_JOBS=0 must be rejected"
fi
grep -q 'SCROLL_PUSH_JOBS must be a positive integer' "$tmp_dir/invalid.err" || \
  fail "invalid job count must report a useful validation error"
[[ ! -f "$tmp_dir/state/events.log" ]] || \
  fail "invalid job count must be rejected before invoking druid"

reset_state
(
  unset SCROLL_PUSH_JOBS
  DRUID_BIN="$fake_druid" \
  FAKE_DRUID_STATE_DIR="$tmp_dir/state" \
  FAKE_DRUID_SLEEP=0.05 \
  SCROLL_PUSH_CATEGORIES=1 \
  SCROLL_PUSH_ARTIFACTS=0 \
    bash "$push_script" >"$tmp_dir/default.out"
)
assert_equals "2" "$(peak_concurrency)" \
  "the default must run two pushes at a time"

reset_state
SCROLL_PUSH_JOBS=1 DRUID_BIN="$fake_druid" FAKE_DRUID_STATE_DIR="$tmp_dir/state" \
  SCROLL_PUSH_CATEGORIES=1 SCROLL_PUSH_ARTIFACTS=0 \
  bash "$push_script" >"$tmp_dir/one.out"
assert_equals 1 "$(peak_concurrency)" "a single worker must use the same queue"

reset_state
result=0
DRUID_BIN="$fake_druid" FAKE_DRUID_STATE_DIR="$tmp_dir/state" \
  FAKE_DRUID_FAIL_REF=artifacts.druid.gg/druid-team/scroll-cliproxyapi \
  bash "$push_script" >"$tmp_dir/category-failed.out" 2>&1 || result=$?
assert_equals 23 "$result" "a failed category must preserve the publisher status"
assert_equals "$expected_categories" "$(grep -c '^end category ' "$tmp_dir/state/events.log")" \
  "all category workers must finish on failure"
if grep -q '^start artifact ' "$tmp_dir/state/events.log"; then
  fail "a failed category must prevent artifact publication"
fi

reset_state
DRUID_BIN="$fake_druid" \
FAKE_DRUID_STATE_DIR="$tmp_dir/state" \
FAKE_DRUID_SLEEP=0 \
SCROLL_REGISTRY_USER=test-publisher \
SCROLL_REGISTRY_PASSWORD=test-password \
SCROLL_PUSH_ARTIFACTS=0 \
  bash "$push_script" >"$tmp_dir/login.out"
grep -q '^start artifact login --host artifacts.druid.gg --user test-publisher --password test-password$' "$tmp_dir/state/events.log" || \
  fail "configured registry credentials must be passed to druid login"
assert_equals "start artifact login" "$(head -n 1 "$tmp_dir/state/events.log" | cut -d ' ' -f1-3)" \
  "registry login must happen before any push"

reset_state
if DRUID_BIN="$fake_druid" \
  FAKE_DRUID_STATE_DIR="$tmp_dir/state" \
  FAKE_DRUID_SLEEP=0 \
  FAKE_DRUID_FAIL_REF=--host \
  SCROLL_REGISTRY_USER=test-publisher \
  SCROLL_REGISTRY_PASSWORD=test-password \
  SCROLL_PUSH_ARTIFACTS=0 \
    bash "$push_script" >"$tmp_dir/login-failure.out" 2>"$tmp_dir/login-failure.err"; then
  fail "a failed registry login must make push.sh fail"
fi
if grep -q '^start .* push ' "$tmp_dir/state/events.log"; then
  fail "no artifacts or categories may be pushed after a failed login"
fi

reset_state
DRUID_BIN="$fake_druid" \
FAKE_DRUID_STATE_DIR="$tmp_dir/state" \
FAKE_DRUID_SLEEP=0.02 \
SCROLL_PUSH_JOBS=3 \
  bash "$push_script" >"$tmp_dir/parallel.out"

maximum="$(peak_concurrency)"
((maximum >= 2)) || fail "SCROLL_PUSH_JOBS=3 must actually overlap push jobs"
((maximum <= 3)) || fail "parallel pushes exceeded the configured job bound (max=$maximum)"

actual_categories="$(grep -c '^start category ' "$tmp_dir/state/events.log")"
actual_artifacts="$(grep -c '^start artifact ' "$tmp_dir/state/events.log")"
assert_equals "$expected_categories" "$actual_categories" \
  "parallel mode must invoke every category push exactly once"
assert_equals "$expected_artifacts" "$actual_artifacts" \
  "parallel mode must invoke every artifact push exactly once"
last_category_end="$(grep -n '^end category ' "$tmp_dir/state/events.log" | tail -n 1 | cut -d: -f1)"
first_artifact_start="$(grep -m 1 -n '^start artifact ' "$tmp_dir/state/events.log" | cut -d: -f1)"
((last_category_end < first_artifact_start)) || \
  fail "artifact pushes started before all category pushes completed"

reset_state
if DRUID_BIN="$fake_druid" \
  FAKE_DRUID_STATE_DIR="$tmp_dir/state" \
  FAKE_DRUID_SLEEP=0.05 \
  FAKE_DRUID_FAIL_REF='artifacts.druid.gg/druid-team/scroll-minecraft-spigot:1.17' \
  SCROLL_PUSH_JOBS=4 \
  SCROLL_PUSH_CATEGORIES=0 \
  SCROLL_PUSH_ARTIFACTS=1 \
    bash "$push_script" >"$tmp_dir/failure.out" 2>"$tmp_dir/failure.err"; then
  fail "a failed parallel push must make push.sh fail"
fi

failure_starts="$(grep -c '^start artifact ' "$tmp_dir/state/events.log")"
assert_equals "$expected_artifacts" "$failure_starts" \
  "a job failure must not abandon the remaining queued artifact pushes"
awk '
  $1 == "start" { started[$4]++ }
  $1 == "end"   { ended[$4]++; if (!started[$4] || ended[$4] > 1) exit 1 }
  END { for (ref in started) if (started[ref] != 1 || ended[ref] != 1) exit 1 }
' "$tmp_dir/state/events.log" || fail "each push must finish before push.sh returns a failure"

reset_state
DRUID_BIN="$fake_druid" \
FAKE_DRUID_STATE_DIR="$tmp_dir/state" \
FAKE_DRUID_SLEEP=0 \
SCROLL_PUSH_UI=1 \
SCROLL_PUSH_CATEGORIES=0 \
SCROLL_PUSH_ARTIFACTS=1 \
  bash "$push_script" >"$tmp_dir/ui-selection.out"
grep -q '/ui-minecraft/dist/app.wasm' "$tmp_dir/state/staging.log" || fail "Minecraft Rust UI was not selected"
grep -q '/ui/dist/app.wasm' "$tmp_dir/state/staging.log" || fail "non-Minecraft UI selection changed"
if grep -q "/cliproxyapi/" "$tmp_dir/state/staging.log"; then fail "CLIProxyAPI must ship without a game editor"; fi
for game in spacedruids spacedruids-multiplayer; do
  grep -q "/$game/1.0.0|--preserve-ui" "$tmp_dir/state/staging.log" || fail "$game must preserve its authored UI"
done

reset_state
DRUID_BIN="$fake_druid" \
FAKE_DRUID_STATE_DIR="$tmp_dir/state" \
FAKE_DRUID_SLEEP=0 \
SCROLL_PUSH_UI=0 \
SCROLL_PUSH_SOURCE_FILTER=/spacedruids/ \
SCROLL_PUSH_CATEGORIES=0 \
SCROLL_PUSH_ARTIFACTS=1 \
  bash "$push_script" >"$tmp_dir/authored-staging.out"
grep -q '/spacedruids/1.0.0|--preserve-ui' "$tmp_dir/state/staging.log" || \
  fail "disabling editor injection must not skip authored UI staging"

reset_state
DRUID_BIN="$fake_druid" FAKE_DRUID_STATE_DIR="$tmp_dir/state" FAKE_DRUID_SLEEP=0 \
  SCROLL_COLDSTARTER_STAGE=off SCROLL_PUSH_CATEGORIES=0 SCROLL_PUSH_SOURCE_FILTER=/lgsm/arkserver \
  bash "$push_script" >"$tmp_dir/wasm-off.out"
[[ ! -f "$tmp_dir/state/events.log" ]] || fail "off must leave existing WASM catalog tags untouched"

reset_state
if DRUID_BIN="$fake_druid" FAKE_DRUID_STATE_DIR="$tmp_dir/state" \
  SCROLL_COLDSTARTER_STAGE=canary SCROLL_PUSH_CATEGORIES=0 \
  bash "$push_script" >"$tmp_dir/wasm-invalid.out" 2>"$tmp_dir/wasm-invalid.err"; then
  fail "partial coldstarter publication must be rejected"
fi
[[ ! -f "$tmp_dir/state/events.log" ]] || fail "invalid cutover stage must not publish artifacts"

reset_state
if DRUID_BIN="$fake_druid" FAKE_DRUID_STATE_DIR="$tmp_dir/state" FAKE_DRUID_SLEEP=0 \
  SCROLL_COLDSTARTER_REFERENCES="$tmp_dir/empty" SCROLL_PUSH_CATEGORIES=0 SCROLL_PUSH_SOURCE_FILTER=/lgsm/arkserver \
  bash "$push_script" >"$tmp_dir/wasm-missing.out" 2>"$tmp_dir/wasm-missing.err"; then
  fail "a catalog push must fail if the required Wasm image has no published digest"
fi
[[ ! -f "$tmp_dir/state/events.log" ]] || fail "no Scroll may be pushed with an unresolved Wasm image"

cat > "$tmp_dir/bin/sleep" <<'SH'
#!/usr/bin/env bash
echo "$1" >> "$FAKE_DRUID_STATE_DIR/delays"
SH
cat > "$tmp_dir/bin/denied" <<'SH'
#!/usr/bin/env bash
set -eu
echo "$*" >> "$FAKE_DRUID_STATE_DIR/pushes"
if [[ "$RESPONSE" == recover && -f "$FAKE_DRUID_STATE_DIR/delays" ]]; then exit 0; fi
code=503
reason="quota accounting unavailable; retry later"
case "$RESPONSE" in
  forbidden) code=403 ;;
  other) reason="unrelated error" ;;
esac
echo "Error: PUT \"https://example.test/v2/team/test/manifests/1.0\": response status code $code: denied: requested access to the resource is denied: map[reason:$reason]" >&2
exit 23
SH
chmod +x "$tmp_dir/bin/sleep" "$tmp_dir/bin/denied"
for response in recover persistent forbidden other; do
  reset_state
  result=0
  DRUID_BIN="$tmp_dir/bin/denied" FAKE_DRUID_STATE_DIR="$tmp_dir/state" RESPONSE="$response" \
    SCROLL_PUSH_CATEGORIES=0 SCROLL_PUSH_SOURCE_FILTER=/spacedruids/ \
    bash "$push_script" >"$tmp_dir/denied.out" 2>&1 || result=$?
  case "$response" in
    recover) expected_result=0; attempts=2 ;;
    persistent) expected_result=23; attempts=7 ;;
    *) expected_result=23; attempts=1 ;;
  esac
  assert_equals "$expected_result" "$result" "$response exit status"
  assert_equals "$attempts" "$(grep -c '^push ' "$tmp_dir/state/pushes")" "$response attempts"
  assert_equals 1 "$(sort -u "$tmp_dir/state/pushes" | grep -c '^push ')" "$response preserves staged input"
done

echo "push parallelism tests passed ($expected_categories categories, $expected_artifacts artifacts)"
