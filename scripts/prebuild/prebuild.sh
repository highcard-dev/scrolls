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
deployments=()
cleanup() {
  status=$?
  for deployment in "${deployments[@]}"; do
    druid platform delete "$deployment" --purge || status=1
  done
  rm -r -- "$stage"
  exit "$status"
}
trap cleanup EXIT

summon() {
  local ref=$1 plan=${PREBUILD_PLAN:-}
  if [[ -z $plan ]]; then
    plan=$(curl -fsSG --max-time 40 "${DRUID_PLATFORM_URL:?}/scrolls/v1/plans" --data-urlencode "artifact=$ref" |
      jq -er 'min_by(.price).slug | strings | select(length > 0)')
  fi
  deployment=$(druid platform summon "$ref" --plan "$plan" --idle)
  [[ $deployment =~ ^[a-zA-Z0-9-]+$ ]] || return 1
  deployments+=("$deployment")
  for ((i=0; i<120; i++)); do
    if druid health "$deployment" >/dev/null 2>&1; then return 0; fi
    sleep 5
  done
  echo "Deployment $deployment did not become ready" >&2
  return 1
}

druid pull "$artifact" "$stage/source"
ruby "$scripts/stage.rb" "$stage/source" "$target" "$candidate" "${PREBUILD_CLI_IMAGE:?}"
installer=$(druid push "$artifact-install-${GITHUB_RUN_ID:?}-${GITHUB_RUN_ATTEMPT:?}" "$stage/source")
summon "$installer"
druid run "$deployment" install
# A Steam install can outlast an individual HTTP request. Wait for its final
# procedure and surface an earlier failed procedure immediately.
while true; do
  queue=$(druid queue "$deployment")
  if jq -e 'any(.install[]?; .status == "error")' <<< "$queue" >/dev/null; then
    echo "Install failed on $deployment" >&2
    exit 1
  fi
  if jq -e '.install.verify_installed.status == "done"' <<< "$queue" >/dev/null; then break; fi
  sleep 10
done
release=$(python3 "$scripts/publish.py" "$deployment" "$candidate" "${PREBUILD_FILE_IMAGE:?}")
summon "$release"
druid run "$deployment" install --wait
python3 "$scripts/promote.py" "$release" "$destination"
printf 'Verified %s from a fresh deployment of %s\n' "$destination" "$release"
if [[ -n ${GITHUB_STEP_SUMMARY:-} ]]; then
  printf '* `%s` → `%s`\n' "$destination" "$release" >> "$GITHUB_STEP_SUMMARY"
fi
