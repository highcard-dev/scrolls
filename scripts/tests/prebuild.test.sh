#!/usr/bin/env bash
set -euo pipefail
source scripts/prebuild/images.env
tmp=$(mktemp -d)
cleanup() {
  docker rm -f prebuild-files prebuild-registry >/dev/null 2>&1 || true
  rm -r -- "$tmp"
}
trap cleanup EXIT
docker run -d --name prebuild-registry -p 127.0.0.1:5500:5000 registry:2 >/dev/null
container=$(docker create "$PREBUILD_CLI_IMAGE")
docker cp "$container:/usr/local/bin/druid" "$tmp/druid"
docker rm "$container" >/dev/null
registry=localhost:5500/team/game
export DRUID_REGISTRY_PLAIN_HTTP=true
cp -R scrolls/lgsm/cs2server "$tmp/source"
echo '{"gg.druid.scroll.image":"debian:bookworm-slim","gg.druid.scroll.category":"cs2"}' > "$tmp/source/annotations.json"
ruby scripts/prebuild/stage.rb "$tmp/source" cs2server "$registry:cs2server-prebuild" "$PREBUILD_CLI_IMAGE"
installer=$("$tmp/druid" push "$registry:installer" "$tmp/source")
"$tmp/druid" pull "$installer" "$tmp/runtime"
workspace="$tmp/runtime/data/workspace"
publisher="$tmp/runtime/data/publisher"
test -f "$workspace/data/install-lgsm.sh"
# Stand in for a completed install and exercise the real packer on its mounted volumes.
echo installed > "$workspace/data/cs2server"
command=$(ruby -ryaml -rjson -e 'puts YAML.load_file(ARGV.first).fetch("commands").fetch("publish_prebuild").fetch("procedures").first.fetch("command").to_json' "$tmp/runtime/scroll.yaml")
mapfile -t args < <(jq -r '.[]' <<< "$command")
docker run --rm --network host --entrypoint "${args[0]}" -e DRUID_REGISTRY_PLAIN_HTTP=true -e TMPDIR=/work/control/tmp \
  -v "$publisher:/work" -v "$publisher/release:/publish" -v "$workspace:/publish/data/workspace:ro" \
  "$PREBUILD_CLI_IMAGE" "${args[@]:1}"
"$tmp/druid" pull "$(cat "$publisher/control/result")" "$tmp/verified"
cmp "$workspace/data/cs2server" "$tmp/verified/data/workspace/data/cs2server"
cmp "$tmp/source/.meta/en-US.md" "$tmp/verified/.meta/en-US.md"
test ! -e "$tmp/verified/data/publisher"
jq -e '."gg.druid.scroll.category" == "cs2"' "$tmp/verified/annotations.json" >/dev/null
docker run -d --name prebuild-files -p 127.0.0.1:18084:8084 --entrypoint druid-dev \
  -v "$publisher/control:/control" "$PREBUILD_FILE_IMAGE" --root /control --listen :8084 \
  --runtime-id fixture --owner-id owner --auth-jwks-url https://api-selfhosted.druid.gg/auth/v2/jwks >/dev/null
for ((i=0; i<30; i++)); do
  if curl -fsS http://127.0.0.1:18084/health >/dev/null; then break; fi
  sleep 1
done
status=$(curl -sS -o /dev/null -w '%{http_code}' -X PUT --data 'fixture' http://127.0.0.1:18084/webdav/grant.next)
[[ $status == 401 ]]
