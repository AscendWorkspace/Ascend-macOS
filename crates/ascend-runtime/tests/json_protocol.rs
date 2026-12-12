use ascend_runtime::{Engine, execute_json};
use serde_json::Value;
use std::path::PathBuf;

fn fixture_path(name: &str) -> PathBuf {
    std::env::temp_dir().join(format!("ascend-runtime-json-{name}-{}", std::process::id()))
}

fn send(engine: &mut Engine, command: &str) -> Value {
    execute_json(engine, command.as_bytes())
}

#[test]
fn current_json_commands_keep_one_response_shape() {
    let directory = fixture_path("shape");
    let mut engine = Engine::open(directory.clone()).unwrap();

    let load = send(
        &mut engine,
        r#"{"command":"load"}
"#,
    );
    assert_eq!(load["ok"], true);
    assert!(load["state"].is_object());
    assert!(load["summary"].is_object());

    let onboard = send(
        &mut engine,
        r#"{"command":"onboard","name":"JSON test","minutes":45,"starter":false}
"#,
    );
    assert_eq!(onboard["ok"], true);
    assert_eq!(onboard["state"]["settings"]["name"], "JSON test");

    let compact = send(
        &mut engine,
        r#"{"command":"tick","compact":true}
"#,
    );
    assert_eq!(compact["ok"], true);
    assert!(compact["timer"].is_object());
    assert!(compact.get("state").is_none());

    drop(engine);
    std::fs::remove_dir_all(directory).unwrap();
}

#[test]
fn malformed_and_unknown_json_are_protocol_errors() {
    let directory = fixture_path("errors");
    let mut engine = Engine::open(directory.clone()).unwrap();

    let malformed = send(&mut engine, r#"{"command":"load""#);
    assert_eq!(malformed["ok"], false);
    assert!(malformed["error"].is_string());

    let unknown = send(&mut engine, r#"{"command":"does_not_exist"}"#);
    assert_eq!(unknown["ok"], false);
    assert!(!unknown["error"].as_str().unwrap().is_empty());

    drop(engine);
    std::fs::remove_dir_all(directory).unwrap();
}
