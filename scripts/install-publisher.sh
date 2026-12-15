#!/usr/bin/env bash
set -euo pipefail

image="${SCROLL_WASM_RUNTIME_IMAGE:?Set the digest-pinned Druid runtime image}"
if [[ ! "$image" =~ @sha256:[0-9a-f]{64}$ ]]; then
  echo 'SCROLL_WASM_RUNTIME_IMAGE must use a sha256 digest' >&2
  exit 1
fi

publisher="$(docker create "$image")"
trap 'docker rm "$publisher" >/dev/null' EXIT
directory="$(mktemp -d "$RUNNER_TEMP/scroll-publisher.XXXXXX")"
docker cp "$publisher:/usr/bin/druid" "$directory/druid"
module=github.com/highcard-dev/scroll
required="$(go list -m -f '{{.Version}}' "$module")"
actual="$(go version -m "$directory/druid" | awk -v module="$module" '$1 == "dep" && $2 == module {print $3}')"
if [[ -z "$required" || "$actual" != "$required" ]]; then
  echo "Publisher requires $module $required, found ${actual:-no version}" >&2
  exit 1
fi
chmod +x "$directory/druid"
echo "$directory"
