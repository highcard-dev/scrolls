#!/usr/bin/env bash
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export PATH="$tmp:$PATH" DRUID_API_KEY=fixture DRUID_PLATFORM_URL=https://platform.example GITHUB_RUN_ID=42 GITHUB_RUN_ATTEMPT=1
export EVENTS="$tmp/events" SRC_DIGEST="sha256:$(printf '%064d' 1)" CAND_DIGEST="sha256:$(printf '%064d' 2)"
export REPO=artifacts.druid.gg/druid-team/scroll-lgsm
cat > "$tmp/druid" <<'FAKE'
#!/usr/bin/env bash
set -eu
echo "$*" >> "$EVENTS"
case "$1" in
  release|run|queue) [[ $(cat "$DRUID_TOKEN_FILE") == operator-test ]] ;;
esac
case "$1 $2" in
  pull*) ;;
  push*) echo "$REPO@$SRC_DIGEST" ;;
  'platform summon')
    [[ "$4" == --plan && "$6" == --idle ]]
    if [[ "$3" == "$REPO@$SRC_DIGEST" ]]; then echo installer; else [[ "$3" == "$REPO@$CAND_DIGEST" ]]; echo verifier; fi ;;
  'release installer') echo "{\"digest\":\"$SRC_DIGEST\"}" ;;
  'release verifier')
    # The runtime can be reachable before the candidate materializes.
    if [[ $(grep -c '^release verifier$' "$EVENTS") -eq 1 ]]; then
      echo "{\"digest\":\"$SRC_DIGEST\"}"
    else
      echo "{\"digest\":\"$CAND_DIGEST\"}"
    fi ;;
  'run installer') [[ "$3" == install ]] ;;
  'queue installer')
    if [[ "$SCENARIO" == install-error ]]; then echo '{"install":{"steam":{"status":"error"}}}'
    else echo '{"install":{"verify_installed":{"status":"done"}}}'; fi ;;
  'run verifier') [[ "$3 $4" == 'install --wait' && "$SCENARIO" != verify-error ]] ;;
  'platform delete') [[ "$4" == --purge ]] ;;
  *) exit 2 ;;
esac
FAKE
cat > "$tmp/python3" <<'FAKE'
#!/usr/bin/env bash
set -eu
case "${1##*/}" in
  registry.py) printf 'operator-test' > "$DRUID_TOKEN_FILE" ;;
  publish.py) [[ "$2" == installer ]]; echo "publish $3" >> "$EVENTS"; echo "$REPO@$CAND_DIGEST" ;;
  promote.py) echo "promote $2 $3" >> "$EVENTS" ;;
  *) exit 2 ;;
esac
FAKE
cat > "$tmp/curl" <<'FAKE'
#!/usr/bin/env bash
set -eu
if [[ "${*: -1}" == "$DRUID_PLATFORM_URL/engine/api/v1/deployment/"* ]]; then
  read -r header
  [[ "$header" == "Authorization: Bearer fixture" ]]
  id=${!#}; id=${id##*/}
  echo "check delete $id" >> "$EVENTS"
  if [[ "$SCENARIO" == rate-limited && $(grep -c "^check delete $id$" "$EVENTS") -eq 1 ]]; then
    echo 429
  elif [[ "$SCENARIO" == stuck-finalizer || $(grep -c "^check delete $id$" "$EVENTS") -eq 1 ]]; then
    echo 200
  else
    echo 404
  fi
  exit 0
fi
[[ "$*" == *"$DRUID_PLATFORM_URL/scrolls/v1/plans"* ]]
case "${*: -1}" in
  "artifact=$REPO@$SRC_DIGEST") echo '[{"slug":"plan-10","price":25000}]' ;;
  "artifact=$REPO@$CAND_DIGEST") echo '[{"slug":"plan-6","price":15000},{"slug":"plan-5","price":12500}]' ;;
  *) exit 2 ;;
esac
FAKE
printf '#!/bin/sh\nexit 0\n' > "$tmp/ruby"
printf '#!/bin/sh\necho "sleep $1" >> "$EVENTS"\n' > "$tmp/sleep"
chmod +x "$tmp/druid" "$tmp/python3" "$tmp/ruby" "$tmp/sleep" "$tmp/curl"
for SCENARIO in success rate-limited larger-plan small-plan stuck-finalizer install-error verify-error; do
  export SCENARIO
  : > "$EVENTS"
  unset PREBUILD_PLAN
  case "$SCENARIO" in larger-plan) export PREBUILD_PLAN=plan-10 ;; small-plan) export PREBUILD_PLAN=plan-5 ;; esac
  status=0
  bash "$root/scripts/prebuild/prebuild.sh" cs2server >/dev/null 2>&1 || status=$?
  if [[ "$SCENARIO" == small-plan ]]; then
    [[ $status -ne 0 ]] && ! grep -q '^platform summon' "$EVENTS" || exit 1
    continue
  fi
  grep -qx "platform summon $REPO@$SRC_DIGEST --plan plan-10 --idle" "$EVENTS"
  grep -qx 'platform delete installer --purge' "$EVENTS"
  if [[ "$SCENARIO" == stuck-finalizer ]]; then
    [[ $status -ne 0 && $(grep -c '^check delete installer$' "$EVENTS") -eq 30 ]]
    ! grep -q "^platform summon $REPO@$CAND_DIGEST " "$EVENTS" || exit 1
    ! grep -q '^promote' "$EVENTS" || exit 1
    continue
  fi
  [[ $(grep -c '^check delete installer$' "$EVENTS") -eq 2 ]]
  if [[ "$SCENARIO" == install-error ]]; then
    [[ $status -ne 0 ]] && ! grep -E '^(publish|promote|release verifier)' "$EVENTS" || exit 1
    continue
  fi
  grep -qx "publish $REPO:cs2server-prebuild-42-1" "$EVENTS"
  delete_line=$(grep -n '^check delete installer$' "$EVENTS" | tail -1 | cut -d: -f1)
  summon_line=$(grep -n "^platform summon $REPO@$CAND_DIGEST " "$EVENTS" | cut -d: -f1)
  [[ $delete_line -lt $summon_line ]]
  [[ $(grep -c '^release verifier$' "$EVENTS") -eq 2 ]]
  grep -qx 'platform delete verifier --purge' "$EVENTS"
  [[ $(grep -c '^check delete verifier$' "$EVENTS") -eq 2 ]]
  grep -qx "platform summon $REPO@$CAND_DIGEST --plan ${PREBUILD_PLAN:-plan-5} --idle" "$EVENTS"
  if [[ "$SCENARIO" == rate-limited ]]; then
    [[ $(grep -c '^sleep 61$' "$EVENTS") -eq 2 ]]
  fi
  if [[ "$SCENARIO" == success || "$SCENARIO" == larger-plan || "$SCENARIO" == rate-limited ]]; then
    [[ $status -eq 0 ]]
    grep -qx "promote $REPO@$CAND_DIGEST $REPO:cs2server-prebuild" "$EVENTS"
  else
    [[ $status -ne 0 ]] && ! grep -q '^promote' "$EVENTS" || exit 1
  fi
done
echo "Verified idle summon, digest readiness, cleanup, and release promotion"
