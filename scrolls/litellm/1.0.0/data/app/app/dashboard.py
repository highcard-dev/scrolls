"""Owner-only actions invoked through the Druid runtime, inside the gateway."""
import fcntl
import json
import os
import re
import sys
import time
from pathlib import Path

import httpx
from litellm.llms.chatgpt import authenticator

STATE = Path(os.environ["CHATGPT_TOKEN_DIR"])
PENDING = STATE / "pending.json"
AUTH = STATE / "auth.json"
NAME = re.compile(r"[a-zA-Z0-9][a-zA-Z0-9_.-]{0,63}")
DEVICE_TTL = 900


class DashboardError(Exception):
    pass


def load(path):
    try:
        return json.loads(path.read_text())
    except FileNotFoundError:
        return {}


def save_pending(data):
    path = PENDING.with_suffix(".tmp")
    path.write_text(json.dumps(data))
    path.replace(PENDING)


def pending():
    data = load(PENDING)
    if data and data["expires"] <= time.time():
        PENDING.unlink(missing_ok=True)
        return {}
    return data


def connection():
    data = pending()
    if data:
        return {"connection": "pending", "code": data["user_code"]}
    return {"connection": "connected" if load(AUTH).get("refresh_token") else "disconnected"}


def connect():
    if pending():
        return connection()
    if AUTH.exists():
        raise DashboardError("Disconnect the current ChatGPT subscription before connecting another.")
    auth = authenticator.Authenticator()
    device = auth._request_device_code()
    save_pending({**device, "expires": time.time() + DEVICE_TTL, "next_poll": 0})
    return connection()


def confirm():
    data = pending()
    if not data:
        return connection()
    if data["next_poll"] > time.time():
        return connection()
    data["next_poll"] = time.time() + max(int(data["interval"]), 5)
    save_pending(data)
    response = httpx.post(
        authenticator.CHATGPT_DEVICE_TOKEN_URL,
        json={"device_auth_id": data["device_auth_id"], "user_code": data["user_code"]},
        timeout=8,
    )
    if response.status_code in (403, 404):
        return connection()
    response.raise_for_status()
    auth = authenticator.Authenticator()
    tokens = auth._exchange_code_for_tokens(response.json())
    auth._write_auth_file(auth._build_auth_record(tokens))
    PENDING.unlink(missing_ok=True)
    return connection()


def gateway(method, path, body=None):
    response = httpx.request(
        method, "http://127.0.0.1:4000" + path, json=body,
        headers={"Authorization": "Bearer " + os.environ["LITELLM_MASTER_KEY"]},
        timeout=8,
    )
    response.raise_for_status()
    return response.json()


def models():
    return [
        {"id": item["model_info"]["id"], "name": item["model_name"], "model": model}
        for item in gateway("GET", "/model/info")["data"]
        if (model := item.get("litellm_params", {}).get("model", "")).startswith(("chatgpt/", "openai/", "anthropic/"))
    ]


def dispatch(request):
    operation = request.get("operation")
    if operation == "connect":
        return connect()
    if operation == "confirm":
        return confirm()
    if operation == "cancel":
        PENDING.unlink(missing_ok=True)
        return connection()
    if operation == "disconnect":
        PENDING.unlink(missing_ok=True)
        AUTH.unlink(missing_ok=True)
        return connection()
    if operation == "status":
        return {**connection(), "models": models()}
    if operation == "add-model":
        name = request.get("name", "")
        provider = request.get("provider", "")
        model = request.get("model", "")
        if provider not in ("chatgpt", "openai", "anthropic"):
            raise DashboardError("Select a model provider.")
        model = model.removeprefix(provider + "/")
        if not NAME.fullmatch(name) or not NAME.fullmatch(model):
            raise DashboardError("Enter a model and an alias using letters, numbers, dots, dashes, or underscores.")
        params = {"model": provider + "/" + model}
        if provider == "chatgpt":
            if connection()["connection"] != "connected":
                raise DashboardError("Connect your ChatGPT subscription first.")
        else:
            api_key = request.get("apiKey", "")
            if not isinstance(api_key, str) or not api_key or len(api_key) > 1024:
                raise DashboardError("Enter the API key for the selected provider.")
            params["api_key"] = api_key
        if any(current["name"] == name for current in models()):
            raise DashboardError("This model alias already exists.")
        gateway("POST", "/model/new", {"model_name": name, "litellm_params": params})
    elif operation == "remove-model":
        model_id = request.get("id")
        if not any(model["id"] == model_id for model in models()):
            raise DashboardError("This model route no longer exists.")
        gateway("POST", "/model/delete", {"id": model_id})
    else:
        raise DashboardError("Unknown LiteLLM dashboard action.")
    return {**connection(), "models": models()}


def main():
    os.umask(0o077)
    try:
        request = json.loads(sys.stdin.read(4096))
        with (STATE / "dashboard.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            result = dispatch(request)
    except BlockingIOError:
        result = {"error": "Another LiteLLM action is in progress. Try again shortly."}
    except DashboardError as error:
        result = {"error": str(error)}
    except Exception:
        result = {"error": "LiteLLM or ChatGPT could not complete the request. Try again."}
    print(json.dumps(result))


if __name__ == "__main__":
    main()
