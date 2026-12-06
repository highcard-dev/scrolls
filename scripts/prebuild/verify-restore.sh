#!/usr/bin/env bash
set -euo pipefail

deployment=${1:?expected deployment ID}
artifact=${2:?expected immutable backup reference}
endpoint="${DRUID_BACKUP_API_URL:-${DRUID_PLATFORM_URL:?}/operator}/api/v1/backup"
request() {
  printf 'Authorization: Bearer %s\n' "${DRUID_API_KEY:?}" |
    curl -fsS --max-time 30 --header @- "$@"
}

backup=$(request -G --data-urlencode "deployment_id=$deployment" "$endpoint" |
  jq -er --arg ref "$artifact" --arg id "$deployment" '
    [.[] | select(.artifact == $ref and .deployment_id == $id)] | first | .backup_id | strings | select(length > 0)')
body=$(jq -cn --arg id "$deployment" --arg backup "$backup" '{deployment_id:$id,backup_id:$backup}')
operation=$(request -H 'Content-Type: application/json' --data "$body" "$endpoint/restore" |
  jq -er 'select(.kind == "restore") | .id | strings | select(test("^[a-z0-9-]+$"))')
for ((attempt=0; attempt<360; attempt++)); do
  result=$(request "$endpoint/$operation")
  case $(jq -er '.status' <<< "$result") in
    Done)
      jq -e --arg ref "$artifact" '.kind == "restore" and .artifact == $ref' <<< "$result" >/dev/null
      printf 'Verified restore of %s\n' "$artifact"
      exit 0 ;;
    Initializing|Progressing) sleep 5 ;;
    *) echo "Restore $operation failed or returned an unknown status" >&2; exit 1 ;;
  esac
done
echo "Restore $operation timed out" >&2
exit 1
