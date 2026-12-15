#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

check_artifact() {
  test -s "$1"
  wasm-tools validate "$1"
  test "$(wasm-tools objdump "$1" | grep -Ec '^  custom "druid:openui/v1"[[:space:]]')" -eq 1
}

check_artifact ui/dist/app.wasm
check_artifact ui-minecraft/dist/app.wasm
check_artifact ui-minecraft/public/dist/app.wasm
check_artifact scrolls/spacedruids/1.0.0/data/data/private/dist/app.wasm
check_artifact scrolls/spacedruids/1.0.0/data/data/public/dist/app.wasm
cmp scrolls/spacedruids/1.0.0/data/data/private/dist/app.wasm scrolls/spacedruids/1.0.0/data/data/public/dist/app.wasm
for scope in private public; do
  check_artifact "scrolls/spacedruids-multiplayer/1.0.0/data/data/$scope/dist/app.wasm"
done
go test ./scripts/stage-scroll-ui

echo "Scroll UI bundle and all released family mappings are valid."
