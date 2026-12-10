use serde_json::{json, Value};

wit_bindgen::generate!({
    path: env!("DRUID_WIT_PATH"),
    world: "openui-client",
    generate_all,
});

use druid::openui::{host, state};

struct Dashboard;

fn set(name: &str, value: &Value) {
    state::set_value(name, &value.to_string());
}

fn get(name: &str) -> Value {
    state::get_value(name)
        .and_then(|value| serde_json::from_str(&value).ok())
        .unwrap_or(Value::Null)
}

async fn call(operation: &str, mut input: Value) -> Result<Value, String> {
    input["operation"] = json!(operation);
    let response = host::call("litellm_action".into(), input.to_string()).await?;
    let result: Value = serde_json::from_str(&response).map_err(|error| error.to_string())?;
    if let Some(error) = result.get("error").and_then(Value::as_str) {
        return Err(error.to_owned());
    }
    Ok(result)
}

fn update(result: Value) {
    set("$connection", &result["connection"]);
    set("$code", &result["code"]);
    if let Some(models) = result.get("models") {
        set("$models", models);
    }
}

async fn run(operation: &str, input: Value) {
    if get("$busy") == json!(true) {
        return;
    }
    set("$busy", &json!(true));
    set("$error", &Value::Null);
    match call(operation, input).await {
        Ok(result) => update(result),
        Err(error) => set("$error", &json!(error)),
    }
    set("$busy", &json!(false));
}

impl exports::druid::openui::client::Guest for Dashboard {
    async fn init() {
        set("$models", &json!([]));
        set("$name", &json!(""));
        set("$model", &json!(""));
        set("$provider", &json!("chatgpt"));
        set("$apiKey", &json!(""));
        run("status", json!({})).await;
    }

    async fn handle_action(action: String, parameters: String) {
        let params: Value = serde_json::from_str(&parameters).unwrap_or(Value::Null);
        match action.as_str() {
            "Name" => set("$name", &params["value"]),
            "Model" => set("$model", &params["value"]),
            "Provider" => {
                set("$provider", &params["value"]);
                set("$apiKey", &json!(""));
            }
            "ApiKey" => set("$apiKey", &params["value"]),
            "OpenVerification" => {
                let _ = host::call("litellm_open_authorization".into(), "{}".into()).await;
            }
            "Refresh" => run("status", json!({})).await,
            "Connect" => run("connect", json!({})).await,
            "Confirm" => run("confirm", json!({})).await,
            "Cancel" => run("cancel", json!({})).await,
            "Disconnect" => run("disconnect", json!({})).await,
            "AddModel" => {
                let api_key = get("$apiKey");
                set("$apiKey", &json!(""));
                run(
                    "add-model",
                    json!({
                        "name": get("$name"), "model": get("$model"),
                        "provider": get("$provider"), "apiKey": api_key
                    }),
                )
                .await;
            }
            "RemoveModel" => run("remove-model", json!({"id": params["id"]})).await,
            _ => {}
        }
    }
}

export!(Dashboard);
