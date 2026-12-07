#!/usr/bin/env bash
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export PATH="$tmp:$PATH" PREBUILD_PLAN=plan-5 GITHUB_RUN_ID=42 GITHUB_RUN_ATTEMPT=1
export EVENTS="$tmp/events" SRC_DIGEST="sha256:$(printf '%064d' 1)" CAND_DIGEST="sha256:$(printf '%064d' 2)"
export REPO=artifacts.druid.gg/druid-team/scroll-lgsm
cat > "$tmp/druid" <<'FAKE'
#!/usr/bin/env bash
set -eu
echo "$*" >> "$EVENTS"
case "$1 $2" in
  pull*) ;;
  push*) echo "$REPO@$SRC_DIGEST" ;;
  'platform summon')
    [[ "$4 $5 $6" == '--plan plan-5 --idle' ]]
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
  publish.py) [[ "$2" == installer ]]; echo "publish $3" >> "$EVENTS"; echo "$REPO@$CAND_DIGEST" ;;
  promote.py) echo "promote $2 $3" >> "$EVENTS" ;;
  *) exit 2 ;;
esac
FAKE
printf '#!/bin/sh\nexit 0\n' > "$tmp/ruby"
cp "$tmp/ruby" "$tmp/sleep"
chmod +x "$tmp/druid" "$tmp/python3" "$tmp/ruby" "$tmp/sleep"
for SCENARIO in success install-error verify-error; do
  export SCENARIO
  : > "$EVENTS"
  status=0
  bash "$root/scripts/prebuild/prebuild.sh" cs2server >/dev/null 2>&1 || status=$?
  grep -qx 'platform delete installer --purge' "$EVENTS"
  if [[ "$SCENARIO" == install-error ]]; then
    [[ $status -ne 0 ]] && ! grep -E '^(publish|promote|release verifier)' "$EVENTS" || exit 1
    continue
  fi
  grep -qx "publish $REPO:cs2server-prebuild-42-1" "$EVENTS"
  delete_line=$(grep -n '^platform delete installer' "$EVENTS" | cut -d: -f1)
  summon_line=$(grep -n "^platform summon $REPO@$CAND_DIGEST " "$EVENTS" | cut -d: -f1)
  [[ $delete_line -lt $summon_line ]]
  [[ $(grep -c '^release verifier$' "$EVENTS") -eq 2 ]]
  grep -qx 'platform delete verifier --purge' "$EVENTS"
  if [[ "$SCENARIO" == success ]]; then
    [[ $status -eq 0 ]]
    grep -qx "promote $REPO@$CAND_DIGEST $REPO:cs2server-prebuild" "$EVENTS"
  else
    [[ $status -ne 0 ]] && ! grep -q '^promote' "$EVENTS" || exit 1
  fi
done
echo "Verified idle summon, digest readiness, cleanup, and release promotion"
