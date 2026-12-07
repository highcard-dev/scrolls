#!/usr/bin/env bash
set -euo pipefail
source scripts/prebuild/images.env
tmp=$(mktemp -d)
cleanup() {
  if [[ -n ${jwks_pid:-} ]]; then kill "$jwks_pid" 2>/dev/null || true; fi
  docker rm -f prebuild-files prebuild-registry >/dev/null 2>&1 || true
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
# Serve a test signing key locally so the check is independent of the live platform.
mkdir "$tmp/keys"
openssl genpkey -algorithm Ed25519 -out "$tmp/fixture.key"
b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
pub=$(openssl pkey -in "$tmp/fixture.key" -pubout -outform DER | tail -c 32 | b64url)
jq -nc --arg x "$pub" '{keys:[{kty:"OKP",crv:"Ed25519",alg:"EdDSA",kid:"fixture",x:$x}]}' > "$tmp/keys/jwks.json"
python3 -m http.server 18085 --bind 127.0.0.1 --directory "$tmp/keys" > "$tmp/jwks.log" 2>&1 &
jwks_pid=$!
docker run -d --name prebuild-files --network host --entrypoint druid-dev \
  -v "$publisher/control:/control" "$PREBUILD_FILE_IMAGE" --root /control --listen 127.0.0.1:18084 \
  --runtime-id fixture --owner-id owner --auth-jwks-url http://127.0.0.1:18085/jwks.json >/dev/null
for ((i=0; i<30; i++)); do
  if curl -fsS http://127.0.0.1:18084/health >/dev/null; then break; fi
  sleep 1
done
url=http://127.0.0.1:18084/webdav
code=$(curl -sS -o /dev/null -w '%{http_code}' -X PUT --data fixture "$url/grant.next")
[[ $code == 401 ]]
for subject in other owner; do
  header=$(printf '%s' '{"alg":"EdDSA","kid":"fixture"}' | b64url)
  payload=$(jq -nc --arg sub "$subject" '{sub:$sub,exp:(now+60|floor)}' | b64url)
  printf '%s.%s' "$header" "$payload" > "$tmp/message"
  signature=$(openssl pkeyutl -sign -rawin -inkey "$tmp/fixture.key" -in "$tmp/message" | b64url)
  auth="Authorization: Bearer $header.$payload.$signature"
  code=$(curl -sS -o /dev/null -w '%{http_code}' -H "$auth" -X PUT --data fixture "$url/grant.next")
  if [[ $subject == other ]]; then [[ $code == 403 ]]; else [[ $code == 201 ]]; fi
done
curl -fsS -H "$auth" -X MOVE -H "Destination: $url/grant.json" "$url/grant.next"
[[ $(cat "$publisher/control/grant.json") == fixture ]]
curl -fsS -H "$auth" -X DELETE "$url/grant.json"
