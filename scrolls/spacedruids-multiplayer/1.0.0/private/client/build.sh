#!/bin/sh
set -eu
cd -- "$(dirname -- "$0")"
document=src/view.openui
url=${DRUID_PORT_HTTP_URL:-}
if [ -n "$url" ]; then
  # Substitute the runtime endpoint before packaging the document into WASM.
  url=$(printf '%s' "$url" | sed 's/^http/ws/')
  staging=$(mktemp -d "$PWD/.build-view-XXXXXX")
  trap 'rm -rf -- "$staging"' EXIT
  trap 'exit 1' HUP INT TERM
  # Escape sed replacement characters in the runtime URL.
  replacement=$(printf '%s' "$url/ws" | sed 's/[\&|]/\\&/g')
  sed "s|^\$serverUrl = \"\"|\$serverUrl = \"$replacement\"|" src/view.openui > "$staging/view.openui"
  document="$staging/view.openui"
fi
sh ./compile.sh Cargo.toml ../dist --document="$document"
mkdir -p ../../public/dist
cp ../dist/app.wasm ../../public/dist/
