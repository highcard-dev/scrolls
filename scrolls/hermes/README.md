# Hermes Agent

Create the Scroll and open the deployment's private dashboard. Druid automatically uses the first registered compatible private gateway in Settings → AI gateways. CLIProxyAPI selects the model automatically. Keep subscription credentials on the gateway. Conversations, memory, persona, profile, tool preferences and schedules live on the home volume. The adapter generates the provider configuration on startup. Schedules use UTC.

The platform must support persistent commands with `ai:inference` and enforce private ingress for the reserved `hermes` port. Expose only that port through Druid. Keep the Hermes API and model relay on loopback. The management adapter relies on verified Envoy headers and the operator's network policy.

## Offline smoke test

Run from this directory after pulling the pinned image. The test uses a temporary home, a rotating test credential and a synthetic model.

```sh
image=$(awk '/- image:/ {print $3; exit}' 1.0.0/scroll.yaml)
docker run --network none --user hermes --rm -v "$PWD:/fixture:ro" \
  --entrypoint /opt/hermes/.venv/bin/python "$image" -B /fixture/smoke.py
```
