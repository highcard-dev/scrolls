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
plan=${PREBUILD_PLAN:-}
if [[ -z $plan ]]; then
  plan=$(curl -fsSG --max-time 30 "${DRUID_PLATFORM_URL:?}/scrolls/v1/plans" --data-urlencode "artifact=$artifact" |
    jq -er 'min_by(.price).slug | select(type == "string" and length > 0)')
fi
owner=$(printf 'Authorization: Bearer %s\n' "${DRUID_API_KEY:?}" |
  curl -fsS --max-time 30 --header @- "${DRUID_PLATFORM_URL:?}/auth/v2/get-session" |
  jq -er '.user.id | strings | select(test("^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$"))')
candidate="artifacts.druid.gg/$owner/backup:$target-${GITHUB_RUN_ID:?}-${GITHUB_RUN_ATTEMPT:?}"
deployment=$(druid platform summon "$artifact" --plan "$plan" --idle)
[[ -n $deployment ]] || exit 1
cleanup() {
  status=$?
  druid platform delete "$deployment" --purge || exit 1
  exit "$status"
}
trap cleanup EXIT
for ((attempt=1; attempt<=60; attempt++)); do
  if druid health "$deployment" >/dev/null; then break; fi
  if ((attempt == 60)); then echo "Deployment $deployment did not become ready" >&2; exit 1; fi
  sleep 5
done
druid run "$deployment" install --wait
artifact=$(druid backup "$deployment" "$candidate")
if [[ ${PREBUILD_VERIFY_RESTORE:-false} == true ]]; then
  bash "$(dirname "$0")/verify-restore.sh" "$deployment" "$artifact"
fi
printf 'Prebuilt %s as %s\n' "$target" "$artifact"
if [[ -n ${GITHUB_STEP_SUMMARY:-} ]]; then
  printf '* `%s` → `%s`\n' "$target" "$artifact" >> "$GITHUB_STEP_SUMMARY"
fi
