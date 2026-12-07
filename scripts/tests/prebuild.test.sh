#!/usr/bin/env bash
set -euo pipefail
source scripts/prebuild/images.env
tmp=$(mktemp -d)
cleanup() {
  docker rm -f prebuild-registry >/dev/null 2>&1 || true
  rm -r -- "$tmp"
}
trap cleanup EXIT
cat > "$tmp/zot.json" <<'JSON'
{"storage":{"rootDirectory":"/var/lib/registry"},"http":{"address":"0.0.0.0","port":"5000","compat":["docker2s2"]}}
JSON
docker run -d --name prebuild-registry -p 127.0.0.1:5500:5000 \
  -v "$tmp/zot.json:/etc/zot/config.json:ro" \
  ghcr.io/project-zot/zot:v2.1.23@sha256:9d3de83ac2099e6f4843045b4c9b65b7e8baf40f92d28f54906dee9d4d390fd7 >/dev/null
if ! curl -fsS --max-time 3 --retry 20 --retry-all-errors --retry-delay 1 http://127.0.0.1:5500/v2/ >/dev/null; then
  docker logs prebuild-registry
  exit 1
fi
container=$(docker create "$PREBUILD_CLI_IMAGE")
docker cp "$container:/usr/local/bin/druid" "$tmp/druid"
docker rm "$container" >/dev/null
registry=localhost:5500/team/game
export DRUID_REGISTRY_PLAIN_HTTP=true
cp -R scrolls/lgsm/cs2server "$tmp/source"
echo '{"gg.druid.scroll.image":"debian:bookworm-slim","gg.druid.scroll.category":"cs2"}' > "$tmp/source/annotations.json"
ruby scripts/prebuild/stage.rb "$tmp/source" cs2server "$registry:cs2server-prebuild-42-1" "$PREBUILD_CLI_IMAGE"
jq -e '."gg.druid.scroll.minDisk" == "190Gi"' "$tmp/source/annotations.json" >/dev/null
jq -e '."gg.druid.scroll.minDisk" == "95Gi"' "$tmp/source/data/publisher/release/annotations.json" >/dev/null
ruby -ryaml -e 'abort unless ARGV.all? { |scroll| YAML.load_file(scroll).dig("volumes", "workspace", "size") == "95Gi" }' \
  "$tmp/source/scroll.yaml" "$tmp/source/data/publisher/release/scroll.yaml"
installer=$("$tmp/druid" push "$registry:installer" "$tmp/source")
"$tmp/druid" pull "$installer" "$tmp/runtime"
workspace="$tmp/runtime/data/workspace"
publisher="$tmp/runtime/data/publisher"
test -f "$workspace/data/install-lgsm.sh"
# Stand in for a completed install and exercise the real packer on its mounted volumes.
mkdir -p "$workspace/data/serverfiles/game/bin"
dd if=/dev/urandom of="$workspace/data/serverfiles/game/bin/install-proof" bs=1M count=2 status=none
echo installed > "$workspace/data/cs2server"
command=$(ruby -ryaml -rjson -e 'puts YAML.load_file(ARGV.first).fetch("commands").fetch("publish_prebuild").fetch("procedures").first.fetch("command").to_json' "$tmp/runtime/scroll.yaml")
mapfile -t args < <(jq -r '.[]' <<< "$command")
grant_path=$(ruby -ryaml -e 'puts YAML.load_file(ARGV.first).dig("commands","publish_prebuild","procedures",0,"env","DRUID_REGISTRY_TOKEN_FILE")' "$tmp/runtime/scroll.yaml")
[[ $grant_path == /run/druid/registry/grant.json ]]
printf '%s' '{"registry":"localhost:5500","token":"fixture"}' > "$tmp/grant.json"
docker run --rm --network host --entrypoint "${args[0]}" -e DRUID_REGISTRY_PLAIN_HTTP=true -e TMPDIR=/work/tmp \
  -e DRUID_REGISTRY_HOST=localhost:5500 -e DRUID_REGISTRY_TOKEN_FILE="$grant_path" -v "$tmp/grant.json:$grant_path:ro" \
  -v "$publisher:/work" -v "$publisher/release:/publish" -v "$workspace:/publish/data/workspace:ro" \
  "$PREBUILD_CLI_IMAGE" "${args[@]:1}" > "$tmp/published"
candidate=$(cat "$tmp/published")
"$tmp/druid" pull "$candidate" "$tmp/verified"
cmp "$workspace/data/cs2server" "$tmp/verified/data/workspace/data/cs2server"
cmp "$tmp/source/.meta/en-US.md" "$tmp/verified/.meta/en-US.md"
test ! -e "$tmp/verified/data/publisher"
jq -e '."gg.druid.scroll.category" == "cs2"' "$tmp/verified/annotations.json" >/dev/null
cmp "$workspace/data/serverfiles/game/bin/install-proof" "$tmp/verified/data/workspace/data/serverfiles/game/bin/install-proof"
test ! -e "$tmp/verified/data/publisher/control/grant.json"
# Run the fresh release's install verification against the extracted candidate.
command=$(ruby -ryaml -rjson -e 'puts YAML.load_file(ARGV.first).dig("commands","install","procedures",0,"command").to_json' "$tmp/verified/scroll.yaml")
mapfile -t args < <(jq -r '.[]' <<< "$command")
docker run --rm --entrypoint "${args[0]}" -v "$tmp/verified/data/workspace/data:/server:ro" "$PREBUILD_CLI_IMAGE" "${args[@]:1}"
# Exercise promotion against Zot. The fixture uses anonymous HTTP on loopback.
manifest_url=http://localhost:5500/v2/team/game/manifests/cs2server-prebuild
[[ $(curl -sS -o /dev/null -w '%{http_code}' "$manifest_url") == 404 ]]
python3 - "$candidate" "$registry:cs2server-prebuild" <<'PROMOTE'
import runpy
import sys
from unittest.mock import patch

sys.path.insert(0, "scripts/prebuild")
import registry

manifest_url = registry.manifest_url
def loopback(repo, reference):
    assert repo == "localhost:5500/team/game"
    return manifest_url(repo, reference).replace("https://", "http://", 1)

with (patch.object(registry, "manifest_url", side_effect=loopback),
      patch.object(registry, "registry_grant", return_value={"token": "fixture"})):
    runpy.run_path("scripts/prebuild/promote.py", run_name="__main__")
PROMOTE
curl -fsSI -H 'Accept: application/vnd.oci.image.manifest.v1+json' \
  "$manifest_url" | tr -d '\r' | grep -iqx "Docker-Content-Digest: ${candidate##*@}"
