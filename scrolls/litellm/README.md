# LiteLLM Scroll

Summon LiteLLM and configure models through its private dashboard. First start generates
the PostgreSQL password, salt, admin key and a dedicated inference key in the
credentials volume. Preserve that volume with the database. To reuse an existing
database, supply its original POSTGRES_PASSWORD, LITELLM_SALT_KEY and
LITELLM_MASTER_KEY before the first start with that volume.

In Settings → AI gateways choose this deployment's private `litellm-api` port
and keep `/v1`. Druid authenticates the owner. The stock LiteLLM proxy runs on the internal
gateway port. The `privateRoutes` rules in `scroll.yaml` restrict the owner to
model discovery, Chat Completions and Responses at the Druid HTTP gateway.
nginx strips browser credentials and query parameters, supplies a scoped
virtual key and streams replies.
Provider credentials and model selection stay with the deployment. There is no
platform billing callback. Upgrade the CRD, operator, runtime and catalog publisher to support
`privateRoutes` before publishing this Scroll.

The gateway and database use private ports. With access to the workload namespace, forward the gateway StatefulSet locally.

```sh
kubectl -n "$namespace" port-forward "statefulset/$gateway_statefulset" 4000:4000
```

Find the StatefulSet using the labels `druid.gg/scroll-id=druid-$deployment_id-data` and `druid.gg/command=gateway`. Open `http://localhost:4000/ui` and sign in as `admin` with the master key from the private credentials volume. Model and virtual-key configuration is stored in the dedicated PostgreSQL volume.

A fresh deployment has an empty model catalog. Configure providers and models in the Admin UI when ready to use the gateway.

## Configure LiteLLM in Druid

Open the deployment's private dashboard in Druid. Select **Connect ChatGPT**, open OpenAI sign-in, and enter the displayed device code there. Return to Druid and select **I entered the code**. The account must have Codex access and device-code authorization enabled. OAuth credentials stay in the deployment's dedicated volume and are never sent to the browser. Disconnect clears the local credentials for this gateway.

Use **Model routes** to add or remove a ChatGPT, OpenAI, or Anthropic model alias. OpenAI and Anthropic API keys are stored by LiteLLM. Adding a route does not send an inference request.

The dashboard is served only to the deployment owner by the Druid runtime. Build it before packaging a local artifact.

```bash
(cd ui && npm ci)
bash scrolls/litellm/ui/build.sh
```
