#!/usr/bin/env bash

set -u

state_dir="${FAKE_DRUID_STATE_DIR:?FAKE_DRUID_STATE_DIR is required}"
sleep_seconds="${FAKE_DRUID_SLEEP:-0.02}"

if [[ "${1:-}" = validate ]]; then
  grep -q '^volumes:' "$3/scroll.yaml" && [[ -d "$3/data/data/data" ]]
  exit $?
fi

kind="artifact"
ref="${2:-}"
if [[ "${1:-}" = "push" && "${2:-}" = "category" ]]; then
  kind="category"
  ref="${3:-}"
fi

if [[ "${1:-}" = "push" && "$kind" = "artifact" && -f "${3:-}/scroll.yaml" ]]; then
  grep 'coldstarter-.*@sha256:' "$3/scroll.yaml" >> "$state_dir/published-coldstarters.log" || true
fi

printf 'start %s %s\n' "$kind" "$*" >> "$state_dir/events.log"

sleep "$sleep_seconds"

status=0
if [[ -n "${FAKE_DRUID_FAIL_REF:-}" && "$ref" = "$FAKE_DRUID_FAIL_REF" ]]; then
  status=23
fi

printf 'end %s %s status=%s\n' "$kind" "$*" "$status" >> "$state_dir/events.log"

exit "$status"
