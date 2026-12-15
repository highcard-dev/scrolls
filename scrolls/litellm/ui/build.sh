#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
ui="$root/scrolls/litellm/ui"
export DRUID_WIT_PATH="$root/ui/node_modules/@druid-ui/client/wit"
sh "$root/scrolls/spacedruids-multiplayer/1.0.0/data/data/private/client/compile.sh" \
  "$ui/Cargo.toml" "$ui/../1.0.0/data/app/app" --name=dashboard --document="$ui/view.openui"
