# LiteLLM Scroll

Summon the LiteLLM Scroll from the Druid catalog. The namespace operator supplies deployment inputs in the deployment input Secret. For a UUID deployment, compute the Kubernetes Secret name using the runtime naming rule below. Set `LITELLM_MASTER_KEY` and `LITELLM_SALT_KEY` to separately generated values using `printf 'sk-%s\n' "$(openssl rand -hex 32)"`. Set `POSTGRES_PASSWORD` using `openssl rand -hex 32`. Keep the salt and database password stable across restarts. Restart the deployment after the Secret is in place if its first start was attempted without it.

```bash
inputs="druid-$deployment_id-data-secrets"
secret="${inputs:0:40}-$(printf '%s' "$inputs" | sha1sum | cut -c1-10)"
```

The gateway and database use private ports. With access to the workload namespace, forward the gateway StatefulSet locally.

```sh
kubectl -n "$namespace" port-forward "statefulset/$gateway_statefulset" 4000:4000
```

Find the StatefulSet using the labels `druid.gg/scroll-id=druid-$deployment_id-data` and `druid.gg/command=gateway`. Open `http://localhost:4000/ui` and sign in as `admin` with the master key. Model and virtual-key configuration is stored in the dedicated PostgreSQL volume.

A fresh deployment has an empty model catalog. Configure providers and models in the Admin UI when ready to use the gateway.

## Configure LiteLLM in Druid

Open the deployment's private dashboard in Druid. Select **Connect ChatGPT**, open OpenAI sign-in, and enter the displayed device code there. Return to Druid and select **I entered the code**. The account must have Codex access and device-code authorization enabled. OAuth credentials stay in the deployment's dedicated volume and are never sent to the browser. Disconnect clears the local credentials for this gateway.

Use **Model routes** to add or remove a ChatGPT, OpenAI, or Anthropic model alias. OpenAI and Anthropic API keys are stored by LiteLLM. Adding a route does not send an inference request.

The dashboard is served only to the deployment owner by the Druid runtime. Build it before packaging a local artifact.

```bash
(cd ui && npm ci)
bash scrolls/litellm/ui/build.sh
```
