#!/usr/bin/env bash
set -euo pipefail

target=${1:?expected one prebuild target}
case "$target" in
  rust-oxide|rust-vanilla) source="scroll-$target:latest" ;;
  pwserver|arkserver|untserver|sdtdserver|gmodserver|cs2server|pzserver|csgoserver)
    source="scroll-lgsm:$target" ;;
  *) echo "Unknown prebuild target: $target" >&2; exit 1 ;;
esac
artifact="artifacts.druid.gg/druid-team/$source"
destination="$artifact-prebuild"
candidate="$destination-${GITHUB_RUN_ID:?}-${GITHUB_RUN_ATTEMPT:?}"
scripts=$(cd "$(dirname "$0")" && pwd)
source "$scripts/images.env"
stage=$(mktemp -d)
export DRUID_TOKEN_FILE="$stage/operator.jwt"
operator() {
  python3 "$scripts/registry.py" || return 1
  druid "$@"
}
deployment=
remove_deployment() {
  [[ -n "$deployment" ]] || return 0
  local id=$deployment code deadline=$((SECONDS + 300)) attempt
  druid platform delete "$id" --purge || return 1
  deployment=
  # Engine accepts deletion before the Operator finishes its finalizer.
  for ((attempt=0; attempt<30 && SECONDS<deadline; attempt++)); do
    code=$(curl -sS --max-time 5 -o /dev/null -w '%{http_code}' -H @- \
      "${DRUID_PLATFORM_URL%/}/engine/api/v1/deployment/$id" <<<"Authorization: Bearer ${DRUID_API_KEY:?}") || code=000
    case "$code" in
      404) return 0 ;;
      429)
        (( SECONDS + 61 < deadline )) || break
        sleep 61 ;;
      200|5??|000) sleep 5 ;;
      *) echo "Cannot confirm deletion of $id (HTTP $code)" >&2; return 1 ;;
    esac
  done
  echo "Timed out waiting for deployment $id to be deleted" >&2
  return 1
}
cleanup() {
  status=$?
  remove_deployment || status=1
  rm -r -- "$stage"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

summon() {
  local ref=$1 plan minimum digest=${1##*@} id
  if [[ "${ref%@*}" != "${artifact%:*}" || ! "$digest" =~ ^sha256:[0-9a-f]{64}$ ]]; then
    echo "Expected the immutable digest of the published Scroll" >&2
    return 1
  fi
  minimum=$(curl -fsSG --max-time 40 "${DRUID_PLATFORM_URL:?}/scrolls/v1/plans" --data-urlencode "artifact=$ref" |
    jq -er 'min_by(.price).slug | strings | select(length > 0)')
  plan=${PREBUILD_PLAN:-$minimum}
  # Druid plans are ordered by their number of CPU, memory and storage units.
  if ! jq -en --arg plan "$plan" --arg minimum "$minimum" '
    def units: capture("^plan-(?<n>[1-9][0-9]*)$").n | tonumber;
    ($plan | units) >= ($minimum | units)' >/dev/null; then
    echo "Plan $plan cannot run $ref. This Scroll needs $minimum or larger." >&2
    return 1
  fi
  id=$(druid platform summon "$ref" --plan "$plan" --idle)
  [[ $id =~ ^[a-zA-Z0-9-]+$ ]] || return 1
  deployment=$id
  # Large Steam bundles can take time to materialize on a fresh volume.
  for ((i=0; i<360; i++)); do
    if operator release "$deployment" 2>/dev/null | jq -e --arg digest "$digest" '.digest == $digest' >/dev/null; then
      return 0
    fi
    sleep 10
  done
  echo "Deployment $deployment did not install $ref" >&2
  return 1
}

druid pull "$artifact" "$stage/source"
ruby "$scripts/stage.rb" "$stage/source" "$target" "$candidate" "${PREBUILD_CLI_IMAGE:?}"
installer=$(druid push "$artifact-install-${GITHUB_RUN_ID:?}-${GITHUB_RUN_ATTEMPT:?}" "$stage/source")
summon "$installer"
operator run "$deployment" install
# A Steam install can outlast an individual HTTP request. Wait for its final
# procedure and surface an earlier failed procedure immediately.
while true; do
  queue=$(operator queue "$deployment")
  if jq -e 'any(.install[]?; .status == "error")' <<< "$queue" >/dev/null; then
    echo "Install failed on $deployment" >&2
    exit 1
  fi
  if jq -e '.install.verify_installed.status == "done"' <<< "$queue" >/dev/null; then break; fi
  sleep 10
done
release=$(python3 "$scripts/publish.py" "$deployment" "$candidate")
remove_deployment
summon "$release"
operator run "$deployment" install --wait
python3 "$scripts/promote.py" "$release" "$destination"
printf 'Verified %s from a fresh deployment of %s\n' "$destination" "$release"
if [[ -n ${GITHUB_STEP_SUMMARY:-} ]]; then
  printf '* `%s` → `%s`\n' "$destination" "$release" >> "$GITHUB_STEP_SUMMARY"
fi
