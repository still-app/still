#[path = "../../../crates/wallpaper-platform/tests/common/mod.rs"]
mod common;
use common::{Fixture, ID};
use serde_json::{Value, json};
use std::{fs, process::Command};

fn cli(fixture: &Fixture, args: &[&str]) -> std::process::Output {
    Command::new(env!("CARGO_BIN_EXE_wallpaper-cli"))
        .arg("--portable-root")
        .arg(&fixture.paths.root)
        .args(args)
        .env("SHOULD_NOT_LEAK_TOKEN", "fixture-only-secret")
        .output()
        .unwrap()
}
#[test]
fn cli_uses_gui_trust_target_and_placement_and_records_only_real_success() {
    let fixture = Fixture::new();
    fixture.enable();
    let image = fixture.image();
    let image = image.to_str().unwrap();
    let output = cli(
        &fixture,
        &["set", image, "--display", "1", "--placement", "fit"],
    );
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let argv: Value =
        serde_json::from_slice(&fs::read(fixture.data().join("last-set.json")).unwrap()).unwrap();
    assert_eq!(argv[2], "fit");
    assert_eq!(argv[3], "screen-2");
    let history = cli(&fixture, &["history"]);
    let text = String::from_utf8(history.stdout).unwrap();
    assert!(text.contains("screen-2\tok"), "{text}");
    fixture.mode("fail_set");
    let output = cli(&fixture, &["set", image, "--placement", "stretch"]);
    assert!(!output.status.success());
    let history = cli(&fixture, &["history"]);
    let text = String::from_utf8(history.stdout).unwrap();
    assert_eq!(
        text.lines().filter(|line| line.ends_with("\tok")).count(),
        1
    );
    assert_eq!(
        text.lines()
            .filter(|line| line.ends_with("\tfailed"))
            .count(),
        1
    );
    let env: Value =
        serde_json::from_slice(&fs::read(fixture.data().join("environment.json")).unwrap())
            .unwrap();
    assert_eq!(env["SHOULD_NOT_LEAK_TOKEN"], Value::Null);
}

#[test]
fn cli_requires_review_and_uses_the_shared_selection_files() {
    let fixture = Fixture::new();
    let output = cli(
        &fixture,
        &["driver", "install", fixture.source.to_str().unwrap()],
    );
    assert!(output.status.success());
    let output = cli(&fixture, &["driver", "list"]);
    let entries: Value = serde_json::from_slice(&output.stdout).unwrap();
    let hash = entries[0]["fingerprint"].as_str().unwrap();
    assert_eq!(entries[0]["authorized"], false);
    assert!(!cli(&fixture, &["driver", "select", ID]).status.success());
    assert!(
        cli(
            &fixture,
            &["driver", "authorize", ID, "--fingerprint", hash]
        )
        .status
        .success()
    );
    assert!(cli(&fixture, &["driver", "select", ID]).status.success());
    let selection: Value = serde_json::from_slice(
        &fs::read(
            fixture
                .paths
                .root
                .join("permissions/active-platform-driver.json"),
        )
        .unwrap(),
    )
    .unwrap();
    assert_eq!(
        selection,
        json!({"schemaVersion":2,"mode":"manual","activeDriverId":ID})
    );
    let display = cli(&fixture, &["displays"]);
    assert!(
        display.status.success(),
        "{}",
        String::from_utf8_lossy(&display.stderr)
    );
    assert!(String::from_utf8_lossy(&display.stdout).contains("screen-2"));
    assert!(cli(&fixture, &["driver", "disable"]).status.success());
    assert!(!cli(&fixture, &["displays"]).status.success());
}

#[test]
fn no_driver_never_silently_uses_an_os_adapter_or_records_success() {
    let fixture = Fixture::new();
    let image = fixture.image();
    let output = cli(&fixture, &["set", image.to_str().unwrap()]);
    assert!(!output.status.success());
    assert!(String::from_utf8_lossy(&output.stderr).contains("driver"));
    let history = cli(&fixture, &["history"]);
    let text = String::from_utf8(history.stdout).unwrap();
    assert!(text.contains("failed"), "{text}");
    assert!(!text.lines().any(|line| line.ends_with("\tok")));
}
