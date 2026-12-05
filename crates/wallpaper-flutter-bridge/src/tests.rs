use std::fs;
use wallpaper_core::automation::LegacyRotationPreferences;

use tempfile::tempdir;

use super::*;

fn call(value: Value) -> Value {
    serde_json::from_str(&response_json(&value.to_string())).unwrap()
}

fn scheduler_rule(trigger: RuleTrigger) -> RotationRule {
    RotationRule {
        id: Uuid::new_v4(),
        name: "Scheduler rule".into(),
        enabled: true,
        priority: 0,
        target_display_ids: Vec::new(),
        triggers: vec![trigger],
        sources: vec![CandidateSource::LocalLibrary],
        selection_mode: Default::default(),
        avoid_recent_count: 0,
        favorite_weight: 1,
        placement: Placement::Fill,
        updated_at: Utc::now(),
        deleted_at: None,
    }
}

fn scheduler_history(applied_at: &str) -> HistoryEvent {
    HistoryEvent {
        id: Uuid::new_v4(),
        asset_id: Uuid::new_v4(),
        display_id: None,
        rule_id: None,
        applied_at: DateTime::parse_from_rfc3339(applied_at)
            .unwrap()
            .with_timezone(&Utc),
        succeeded: true,
        error_code: None,
    }
}

#[test]
fn scheduler_matches_lifecycle_events_only_to_their_trigger() {
    let now = DateTime::parse_from_rfc3339("2026-08-05T09:00:00+08:00").unwrap();
    let wake = scheduler_rule(RuleTrigger::OnWake);
    let display = scheduler_rule(RuleTrigger::OnDisplayConnected);
    let startup = scheduler_rule(RuleTrigger::OnStartup);

    assert!(rule_due(&wake, RuleEvent::Wake, now, None).0);
    assert!(!rule_due(&wake, RuleEvent::Startup, now, None).0);
    assert!(rule_due(&display, RuleEvent::DisplayConnected, now, None).0);
    assert!(rule_due(&startup, RuleEvent::Startup, now, None).0);
    assert!(!rule_due(&startup, RuleEvent::Timer, now, None).0);
}

#[test]
fn daily_scheduler_uses_local_time_and_runs_at_most_once_per_day() {
    let rule = scheduler_rule(RuleTrigger::DailyTime("09:00".into()));
    let before = DateTime::parse_from_rfc3339("2026-08-05T08:59:00+08:00").unwrap();
    let due = DateTime::parse_from_rfc3339("2026-08-05T09:00:00+08:00").unwrap();
    let today = scheduler_history("2026-08-05T00:30:00Z");
    let yesterday = scheduler_history("2026-08-04T00:30:00Z");

    assert_eq!(rule_due(&rule, RuleEvent::Timer, before, None), (false, 60));
    assert_eq!(rule_due(&rule, RuleEvent::Timer, due, None), (true, 86_400));
    assert!(!rule_due(&rule, RuleEvent::Timer, due, Some(&today)).0);
    assert!(rule_due(&rule, RuleEvent::Timer, due, Some(&yesterday)).0);
}

#[test]
fn rejects_relative_roots_and_unknown_setting_keys() {
    let relative = call(serde_json::json!({
        "operation": "ping",
        "root": "relative/data"
    }));
    assert_eq!(relative["ok"], false);

    let directory = tempdir().unwrap();
    let invalid = call(serde_json::json!({
        "operation": "set_setting",
        "root": directory.path(),
        "key": "bad key",
        "value": "x"
    }));
    assert_eq!(invalid["ok"], false);
}

#[test]
fn lists_only_plugins_from_the_portable_root() {
    let directory = tempdir().unwrap();
    let listed = call(serde_json::json!({
        "operation": "list_source_plugins",
        "root": directory.path()
    }));
    assert_eq!(listed["ok"], true);
    assert_eq!(
        listed["value"],
        serde_json::json!({"plugins": [], "issues": []})
    );
    assert!(directory.path().join("plugins").is_dir());

    let broken = directory.path().join("plugins/broken");
    fs::create_dir(&broken).unwrap();
    fs::write(broken.join("plugin.toml"), "invalid manifest").unwrap();
    let listed = call(serde_json::json!({
        "operation": "list_source_plugins",
        "root": directory.path()
    }));
    assert_eq!(listed["ok"], true);
    assert_eq!(listed["value"]["plugins"], serde_json::json!([]));
    assert_eq!(listed["value"]["issues"][0]["package"], "broken");
}

#[test]
fn scans_and_mutates_one_portable_database() {
    let directory = tempdir().unwrap();
    let source = directory.path().join("sample.png");
    fs::write(
        &source,
        include_bytes!("../../../apps/wallpaper-flutter/test/fixtures/images/iceland-coast.png"),
    )
    .unwrap();

    let scanned = call(serde_json::json!({
        "operation": "scan_path",
        "root": directory.path(),
        "path": source
    }));
    assert_eq!(scanned["ok"], true);
    assert_eq!(scanned["value"]["discovered"], 1);
    let asset_id = scanned["value"]["assetIds"][0].as_str().unwrap();

    let favorited = call(serde_json::json!({
        "operation": "set_favorite",
        "root": directory.path(),
        "asset_id": asset_id,
        "favorite": true
    }));
    assert_eq!(favorited["ok"], true);

    let snapshot = call(serde_json::json!({
        "operation": "snapshot",
        "root": directory.path(),
        "history_limit": 50
    }));
    assert_eq!(snapshot["ok"], true);
    assert_eq!(snapshot["value"]["assets"].as_array().unwrap().len(), 1);
    assert_eq!(snapshot["value"]["favorites"][0]["asset_id"], asset_id);
    assert!(directory.path().join("wallpaper.db").is_file());
}

#[test]
fn persists_and_soft_deletes_complete_rotation_rules() {
    let directory = tempdir().unwrap();
    let id = Uuid::new_v4();
    let saved = call(serde_json::json!({
        "operation": "upsert_rule",
        "root": directory.path(),
        "rule": {
            "id": id,
            "name": "Morning",
            "enabled": true,
            "priority": 4,
            "target_display_ids": ["display-1"],
            "triggers": [{"type": "on_wake"}],
            "sources": [{"type": "favorites"}],
            "selection_mode": "sequential",
            "avoid_recent_count": 12,
            "placement": "fit",
            "updated_at": "2026-08-05T09:30:00Z",
            "deleted_at": null
        }
    }));
    assert_eq!(saved["ok"], true);

    let listed = call(serde_json::json!({
        "operation": "list_rules",
        "root": directory.path()
    }));
    assert_eq!(listed["value"][0]["id"], id.to_string());
    assert_eq!(listed["value"][0]["sources"][0]["type"], "favorites");

    let removed = call(serde_json::json!({
        "operation": "remove_rule",
        "root": directory.path(),
        "rule_id": id
    }));
    assert_eq!(removed["value"], true);
    let empty = call(serde_json::json!({
        "operation": "list_rules",
        "root": directory.path()
    }));
    assert!(empty["value"].as_array().unwrap().is_empty());
}

#[test]
fn plans_due_rules_per_display_and_accepts_execution_results() {
    let directory = tempdir().unwrap();
    let source = directory.path().join("scheduled.png");
    fs::write(
        &source,
        include_bytes!("../../../apps/wallpaper-flutter/test/fixtures/images/iceland-coast.png"),
    )
    .unwrap();
    let scanned = call(serde_json::json!({
        "operation": "scan_path",
        "root": directory.path(),
        "path": source
    }));
    let asset_id = scanned["value"]["assetIds"][0].as_str().unwrap();
    let rule_id = Uuid::new_v4();
    let saved = call(serde_json::json!({
        "operation": "upsert_rule",
        "root": directory.path(),
        "rule": {
            "id": rule_id,
            "name": "At startup",
            "enabled": true,
            "priority": 10,
            "target_display_ids": [],
            "triggers": [{"type": "on_startup"}],
            "sources": [{"type": "local_library"}],
            "selection_mode": "random",
            "avoid_recent_count": 4,
            "placement": "fill",
            "updated_at": "2026-08-05T09:30:00Z",
            "deleted_at": null
        }
    }));
    assert_eq!(saved["ok"], true);

    let plan = call(serde_json::json!({
        "operation": "plan_rules",
        "root": directory.path(),
        "event": "startup",
        "now": "2026-08-05T18:00:00+08:00",
        "display_ids": ["left", "right"]
    }));
    assert_eq!(plan["ok"], true);
    assert_eq!(plan["value"]["actions"][0]["assetId"], asset_id);
    assert_eq!(
        plan["value"]["actions"][0]["displayIds"],
        serde_json::json!(["left", "right"])
    );

    let recorded = call(serde_json::json!({
        "operation": "record_rule_result",
        "root": directory.path(),
        "rule_id": rule_id,
        "asset_id": asset_id,
        "display_id": "left",
        "applied_at": "2026-08-05T10:00:01Z",
        "succeeded": true,
        "error_code": null
    }));
    assert_eq!(recorded["ok"], true);
    let snapshot = call(serde_json::json!({
        "operation": "snapshot",
        "root": directory.path(),
        "history_limit": 10
    }));
    assert_eq!(
        snapshot["value"]["history"][0]["rule_id"],
        rule_id.to_string()
    );
}

#[test]
fn automation_uses_one_document_for_default_rotation_rules_pause_and_manual_planning() {
    let directory = tempdir().unwrap();
    let source = directory.path().join("scheduled.png");
    fs::write(
        &source,
        include_bytes!("../../../apps/wallpaper-flutter/test/fixtures/images/iceland-coast.png"),
    )
    .unwrap();
    assert_eq!(
        call(
            serde_json::json!({"operation":"scan_path", "root": directory.path(), "path": source})
        )["ok"],
        true
    );
    let opened = call(
        serde_json::json!({"operation":"get_automation", "root": directory.path(),
        "legacy":{"enabled":true,"intervalSeconds":17,"favoritesOnly":false,"shuffle":false}}),
    );
    assert_eq!(opened["ok"], true, "{opened}");
    let mut config = opened["value"]["config"].clone();
    let default_id = config["defaultPolicyId"].clone();
    let mut explicit = config["rules"][0].clone();
    let explicit_id = Uuid::new_v4().to_string();
    explicit["id"] = Value::String(explicit_id.clone());
    explicit["name"] = Value::String("Explicit rule".into());
    // Even at the lowest numeric priority, an explicit due rule takes
    // precedence over the default fallback, regardless of edit recency.
    explicit["updated_at"] = Value::String("2020-01-01T00:00:00Z".into());
    config["rules"].as_array_mut().unwrap().push(explicit);
    config["pluginOptions"] = serde_json::json!({"org.example.selection":{"weight":4}});
    config["rules"][0]["futureMetadata"] = serde_json::json!({"note":"preserve"});
    let saved = call(
        serde_json::json!({"operation":"save_automation", "root":directory.path(),
        "config":config,"expected_revision":opened["value"]["revision"]}),
    );
    assert_eq!(saved["ok"], true, "{saved}");
    let plan = call(
        serde_json::json!({"operation":"plan_rules", "root":directory.path(),
        "event":"timer","now":"2030-01-01T00:00:00+08:00","display_ids":["left","right"]}),
    );
    assert_eq!(plan["ok"], true, "{plan}");
    assert_eq!(plan["value"]["actions"].as_array().unwrap().len(), 1);
    assert_eq!(plan["value"]["actions"][0]["ruleId"], explicit_id);
    assert_eq!(
        plan["value"]["actions"][0]["displayIds"],
        serde_json::json!(["left", "right"])
    );

    config["enabled"] = Value::Bool(false);
    config["rules"][0]["enabled"] = Value::Bool(false);
    let paused = call(
        serde_json::json!({"operation":"save_automation","root":directory.path(),
        "config":config,"expected_revision":saved["value"]["revision"]}),
    );
    assert_eq!(paused["ok"], true, "{paused}");
    let automatic = call(
        serde_json::json!({"operation":"plan_rules","root":directory.path(),
        "event":"timer","now":"2030-01-01T00:00:00+08:00","display_ids":["left"]}),
    );
    assert!(automatic["value"]["actions"].as_array().unwrap().is_empty());
    let manual = call(
        serde_json::json!({"operation":"plan_rules","root":directory.path(),
        "event":"manual","force_rule_id":default_id,"now":"2030-01-01T00:00:00+08:00","display_ids":["left"]}),
    );
    assert_eq!(manual["ok"], true, "{manual}");
    assert_eq!(manual["value"]["actions"][0]["ruleId"], default_id);
    assert_eq!(
        manual["value"]["actions"][0]["adaptation"]["type"],
        "display_default"
    );

    let mut edited = config["rules"][0].clone();
    edited["name"] = Value::String("Basic edit".into());
    assert_eq!(
        call(serde_json::json!({"operation":"upsert_rule","root":directory.path(),"rule":edited}))
            ["ok"],
        true
    );
    let reopened = call(serde_json::json!({"operation":"get_automation","root":directory.path()}));
    assert_eq!(reopened["value"]["config"]["enabled"], false);
    assert_eq!(
        reopened["value"]["config"]["pluginOptions"],
        config["pluginOptions"]
    );
    assert_eq!(
        reopened["value"]["config"]["rules"][0]["futureMetadata"],
        config["rules"][0]["futureMetadata"]
    );
    assert_eq!(
        reopened["value"]["config"]["rules"][0]["adaptation"]["type"],
        "display_default"
    );
}

#[test]
fn invalid_external_automation_is_reported_without_reactivating_database_rules() {
    let directory = tempdir().unwrap();
    let opened = call(
        serde_json::json!({"operation":"get_automation","root":directory.path(),"legacy":{"enabled":true}}),
    );
    let path = directory.path().join("automation.json");
    fs::write(&path, b"invalid JSON").unwrap();
    let plan = call(
        serde_json::json!({"operation":"plan_rules","root":directory.path(),
        "event":"timer","now":"2030-01-01T00:00:00+08:00","display_ids":["left"]}),
    );
    assert_eq!(plan["ok"], false);
    assert!(
        plan["error"]
            .as_str()
            .unwrap()
            .contains("automation configuration")
    );
    let restore =
        call(serde_json::json!({"operation":"restore_automation","root":directory.path()}));
    assert_eq!(restore["ok"], true, "{restore}");
    assert_eq!(restore["value"]["config"], opened["value"]["config"]);
    let stale = call(
        serde_json::json!({"operation":"save_automation","root":directory.path(),
        "config":opened["value"]["config"],"expected_revision":"stale-editor"}),
    );
    assert_eq!(stale["ok"], false);
    assert!(stale["error"].as_str().unwrap().contains("changed since"));
}

#[test]
fn unsaved_preview_uses_the_same_plan_without_importing_or_overwriting_configuration() {
    let directory = tempdir().unwrap();
    let source = directory.path().join("preview.png");
    fs::write(
        &source,
        include_bytes!("../../../apps/wallpaper-flutter/test/fixtures/images/iceland-coast.png"),
    )
    .unwrap();
    assert_eq!(
        call(serde_json::json!({"operation":"scan_path", "root":directory.path(), "path":source}))
            ["ok"],
        true
    );
    let opened = call(
        serde_json::json!({"operation":"get_automation", "root":directory.path(), "legacy":{"enabled":true}}),
    );
    assert_eq!(opened["ok"], true, "{opened}");
    let config = opened["value"]["config"].clone();
    let now = "2030-01-01T00:00:00+08:00";
    let live = call(
        serde_json::json!({"operation":"plan_rules", "root":directory.path(), "event":"timer", "now":now, "display_ids":["left","right"]}),
    );
    assert_eq!(live["ok"], true, "{live}");
    let database = open_database(directory.path().to_owned()).unwrap();
    let snapshot = database.setting(AUTOMATION_SNAPSHOT_KEY).unwrap();
    let rules = database.rules().unwrap();
    let history = database.recent_asset_ids(1000).unwrap();
    let path = directory.path().join("automation.json");
    let bytes = fs::read(&path).unwrap();

    let preview = call(
        serde_json::json!({"operation":"preview_automation", "root":directory.path(), "config":config, "event":"timer", "now":now, "display_ids":["left","right"]}),
    );
    assert_eq!(preview["value"], live["value"], "{preview}");
    assert_eq!(fs::read(&path).unwrap(), bytes);
    assert_eq!(database.setting(AUTOMATION_SNAPSHOT_KEY).unwrap(), snapshot);
    assert_eq!(database.rules().unwrap(), rules);
    assert_eq!(database.recent_asset_ids(1000).unwrap(), history);
    assert!(!path.with_extension("json.bak").exists());

    // A repaired but unsaved document can be previewed while the on-disk
    // document is broken. Neither invalid JSON nor its projection is read.
    fs::write(&path, b"invalid JSON from external editor").unwrap();
    let mut unsaved = config.clone();
    unsaved["rules"][0]["name"] = Value::String("Unsaved edit".into());
    let preview = call(
        serde_json::json!({"operation":"preview_automation", "root":directory.path(), "config":unsaved, "event":"timer", "now":now, "display_ids":["left"]}),
    );
    assert_eq!(preview["ok"], true, "{preview}");
    assert_eq!(preview["value"]["actions"][0]["ruleName"], "Unsaved edit");
    assert_eq!(
        fs::read(&path).unwrap(),
        b"invalid JSON from external editor"
    );
    assert_eq!(database.setting(AUTOMATION_SNAPSHOT_KEY).unwrap(), snapshot);
    assert_eq!(database.rules().unwrap(), rules);
    assert_eq!(database.recent_asset_ids(1000).unwrap(), history);
}

#[test]
fn preview_does_not_initialize_a_portable_directory_and_validates_before_planning() {
    let directory = tempdir().unwrap();
    let root = directory.path().join("not-created");
    let config = AutomationConfig::migrate(
        vec![],
        LegacyRotationPreferences {
            enabled: true,
            ..Default::default()
        },
    );
    let preview = call(
        serde_json::json!({"operation":"preview_automation", "root":root, "config":config, "event":"timer", "now":"2030-01-01T00:00:00+08:00"}),
    );
    assert_eq!(preview["ok"], true, "{preview}");
    assert_eq!(preview["value"]["decisions"][0]["reason"], "no_candidate");
    assert!(!root.exists());
    let mut invalid = serde_json::to_value(config).unwrap();
    invalid["schemaVersion"] = Value::from(99);
    let preview = call(
        serde_json::json!({"operation":"preview_automation", "root":root, "config":invalid, "event":"timer", "now":"2030-01-01T00:00:00+08:00"}),
    );
    assert_eq!(preview["ok"], false);
    assert!(preview["error"].as_str().unwrap().contains("schemaVersion"));
    assert!(!root.exists());
}

#[test]
fn default_interval_waits_from_migration_but_legacy_explicit_interval_keeps_its_behavior() {
    let mut rule = scheduler_rule(RuleTrigger::IntervalSeconds(30));
    rule.updated_at = DateTime::parse_from_rfc3339("2026-01-01T00:00:00Z")
        .unwrap()
        .with_timezone(&Utc);
    let early = DateTime::parse_from_rfc3339("2026-01-01T00:00:03Z").unwrap();
    assert_eq!(
        rule_due_with_anchor(&rule, RuleEvent::Timer, early, None, Some(rule.updated_at)),
        (false, 27)
    );
    assert_eq!(rule_due(&rule, RuleEvent::Timer, early, None), (true, 30));
    let due = DateTime::parse_from_rfc3339("2026-01-01T00:00:30Z").unwrap();
    assert_eq!(
        rule_due_with_anchor(&rule, RuleEvent::Timer, due, None, Some(rule.updated_at)),
        (true, 30)
    );
}

#[test]
fn persisted_resume_grace_defers_automatic_events_but_not_explicit_manual_steps() {
    let directory = tempdir().unwrap();
    let source = directory.path().join("grace.png");
    fs::write(
        &source,
        include_bytes!("../../../apps/wallpaper-flutter/test/fixtures/images/iceland-coast.png"),
    )
    .unwrap();
    assert_eq!(
        call(serde_json::json!({"operation":"scan_path","root":directory.path(),"path":source}))["ok"],
        true
    );
    let opened = call(
        serde_json::json!({"operation":"get_automation","root":directory.path(),"legacy":{"enabled":true}}),
    );
    let mut config = opened["value"]["config"].clone();
    config["resumeAfter"] = Value::String("2030-01-01T00:00:30.200Z".into());
    let saved = call(
        serde_json::json!({"operation":"save_automation","root":directory.path(),"config":config,"expected_revision":opened["value"]["revision"]}),
    );
    assert_eq!(saved["ok"], true, "{saved}");
    let reopened = call(serde_json::json!({"operation":"get_automation","root":directory.path()}));
    assert_eq!(
        reopened["value"]["config"]["resumeAfter"],
        config["resumeAfter"]
    );
    let deferred = call(
        serde_json::json!({"operation":"plan_rules","root":directory.path(),"event":"timer","now":"2030-01-01T08:00:00+08:00","display_ids":["screen"]}),
    );
    assert_eq!(deferred["value"]["nextCheckSeconds"], 31);
    assert!(deferred["value"]["actions"].as_array().unwrap().is_empty());
    assert_eq!(
        deferred["value"]["decisions"][0]["reason"],
        "resume_deferred"
    );
    let wake = call(
        serde_json::json!({"operation":"preview_automation","root":directory.path(),"config":config,"event":"wake","now":"2030-01-01T00:00:30.100Z"}),
    );
    assert_eq!(wake["value"]["nextCheckSeconds"], 1);
    assert_eq!(wake["value"]["decisions"][0]["reason"], "resume_deferred");
    let expired = call(
        serde_json::json!({"operation":"preview_automation","root":directory.path(),"config":config,"event":"timer","now":"2030-01-01T00:00:30.200Z"}),
    );
    assert_eq!(expired["value"]["actions"].as_array().unwrap().len(), 1);
    let mut paused = config.clone();
    paused["enabled"] = Value::Bool(false);
    let pause = call(
        serde_json::json!({"operation":"preview_automation","root":directory.path(),"config":paused,"event":"timer","now":"2030-01-01T00:00:00Z"}),
    );
    assert_eq!(
        pause["value"]["decisions"][0]["reason"],
        "automation_paused"
    );
    let manual = call(
        serde_json::json!({"operation":"preview_automation","root":directory.path(),"config":paused,"event":"manual","force_rule_id":paused["defaultPolicyId"],"now":"2030-01-01T00:00:00Z"}),
    );
    assert_eq!(manual["value"]["actions"].as_array().unwrap().len(), 1);
}

#[test]
fn manual_and_rule_results_share_history_without_changing_automation_configuration() {
    let directory = tempdir().unwrap();
    let source = directory.path().join("history.png");
    fs::write(
        &source,
        include_bytes!("../../../apps/wallpaper-flutter/test/fixtures/images/iceland-coast.png"),
    )
    .unwrap();
    let scanned =
        call(serde_json::json!({"operation":"scan_path","root":directory.path(),"path":source}));
    let asset_id = scanned["value"]["assetIds"][0].clone();
    let opened = call(serde_json::json!({"operation":"get_automation","root":directory.path()}));
    let bytes = fs::read(directory.path().join("automation.json")).unwrap();
    let manual = call(
        serde_json::json!({"operation":"record_wallpaper_result","root":directory.path(),"asset_id":asset_id,"display_id":null,"applied_at":"2030-01-01T00:00:00Z","succeeded":true,"error_code":null}),
    );
    assert_eq!(manual["ok"], true, "{manual}");
    let id = manual["value"]["historyEventId"].as_str().unwrap();
    assert!(Uuid::parse_str(id).is_ok());
    let rule_id = opened["value"]["config"]["defaultPolicyId"].clone();
    let rule = call(
        serde_json::json!({"operation":"record_rule_result","root":directory.path(),"rule_id":rule_id,"asset_id":asset_id,"display_id":"screen","applied_at":"2030-01-01T00:00:01Z","succeeded":true,"error_code":null}),
    );
    assert_eq!(rule["ok"], true, "{rule}");
    assert_eq!(rule["value"], Value::Null);
    let snapshot = call(serde_json::json!({"operation":"snapshot","root":directory.path()}));
    let history = snapshot["value"]["history"].as_array().unwrap();
    assert_eq!(history.len(), 2);
    assert_eq!(history[0]["rule_id"], rule_id);
    assert_eq!(history[1]["id"], id);
    assert_eq!(history[1]["rule_id"], Value::Null);
    assert_eq!(
        fs::read(directory.path().join("automation.json")).unwrap(),
        bytes
    );
    assert_eq!(
        call(serde_json::json!({"operation":"get_automation","root":directory.path()}))["value"]["config"],
        opened["value"]["config"]
    );
}

#[test]
fn render_image_request_deserializes_optional_preview_max_edge() {
    let root = tempdir().unwrap();
    for edge in [128, 2048] {
        let request: BridgeRequest = serde_json::from_value(serde_json::json!({
            "operation": "render_image",
            "root": root.path(),
            "plugin_id": "missing",
            "option": "original",
            "input": root.path().join("missing.png"),
            "width": 800,
            "height": 600,
            "preview_max_edge": edge
        }))
        .unwrap();
        assert!(matches!(
            request,
            BridgeRequest::RenderImage {
                preview_max_edge: Some(value),
                ..
            } if value == edge
        ));
    }
    let request: BridgeRequest = serde_json::from_value(serde_json::json!({
        "operation": "render_image",
        "root": root.path(),
        "plugin_id": "missing",
        "option": "original",
        "input": root.path().join("missing.png"),
        "width": 800,
        "height": 600
    }))
    .unwrap();
    assert!(matches!(
        request,
        BridgeRequest::RenderImage {
            preview_max_edge: None,
            ..
        }
    ));
}

#[test]
fn trim_memory_request_clears_plugin_caches() {
    let trimmed = call(serde_json::json!({"operation": "trim_memory"}));
    assert_eq!(trimmed["ok"], true, "{trimmed}");
    assert_eq!(trimmed["value"]["trimmed"], true);
}
