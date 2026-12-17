# CLIProxyAPI

This personal gateway runs CLIProxyAPI v8.1.29. Deploy a fresh instance for each owner. Existing LiteLLM databases, keys and settings cannot be reused.

## Connect a model

1. Deploy the Scroll and start **connect-chatgpt** from the deployment console. Complete the Codex device sign-in with your own eligible account. Keep the one-time code private. Anyone with access to the console or stored logs may see it.
2. In **Settings → AI gateways → Add gateway**, select the deployment's **ai-gateway** port and keep the base path at `/v1`.
3. Test the connection, save and select the gateway and a model in the sidebar. An unconfigured gateway returns an empty model list.

For an API provider, put a CLIProxyAPI v8 `api-keys` mapping in the **PROVIDER_KEYS** deployment secret and restart the gateway. For example, replace the URL, key and model below with your provider's values.

```json
{
  "openai-compatibility": [{
    "name": "my-provider",
    "base-url": "https://provider.example/v1",
    "keys": [{"api-key": "replace-me"}],
    "models": [{"name": "provider-model", "alias": "my-model"}]
  }]
}
```

## Access and storage

Druid's private HTTP gateway checks deployment ownership and strips the session JWT. CLIProxyAPI accepts keyless requests behind that boundary. Require the operator's Envoy-only NetworkPolicy and a network plugin that enforces it. Never expose port 8317 directly or add public routes. The management API and dashboard remain disabled.

OAuth credentials persist in `/data/auth`. Treat volume access and backups as access to the connected account. The startup script renders provider secrets into a private file under `/tmp`. The sidebar keeps history in memory. Upstream providers receive the selected conversation and tool results under their own retention policies.

## Local verification

Run from this directory with Node 20 and the CLIProxyAPI v8.1.29 binary. The test uses an isolated home directory and loopback provider.

```sh
CLIPROXYAPI_BIN=/absolute/path/to/cli-proxy-api node --test test-gateway.mjs
```
