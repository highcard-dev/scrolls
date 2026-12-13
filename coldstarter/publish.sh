#!/usr/bin/env bash
set -euo pipefail

[[ $# == 3 ]] || { echo "Usage: $0 registry/namespace tag digest-directory" >&2; exit 2; }
registry=$1
tag=$2
references=$3
source_dir=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$references"

for source in "$source_dir"/src/bin/*.rs; do
  game=$(basename "$source" .rs)
  image="$registry/coldstarter-$game"
  docker buildx build --platform linux/amd64,linux/arm64 --build-arg "GAME=$game" \
    --tag "$image:$tag" --push --metadata-file "$references/$game.json" "$source_dir"
  digest=$(jq -er '."containerimage.digest" | select(test("^sha256:[a-f0-9]{64}$"))' "$references/$game.json")
  printf '%s@%s\n' "$image" "$digest" > "$references/$game"
done
