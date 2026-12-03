use super::*;
use wallpaper_core::SourceInstance;
use wallpaper_core::automation::AutomationPolicy;

#[test]
fn subscription_planning_uses_all_live_memberships_and_excludes_deleted_sources() {
    let database = Database::in_memory().unwrap();
    let directory = tempfile::tempdir().unwrap();
    let image = directory.path().join("shared.png");
    std::fs::copy(
        std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../apps/wallpaper-flutter/test/fixtures/images/alpine-stillness.png"),
        &image,
    )
    .unwrap();
    let mut asset = wallpaper_core::scan_path(&image).unwrap().remove(0).asset;
    // Provenance cannot represent membership in two source instances. A stale
    // legacy value must not revive a removed source's candidate collection.
    asset
        .metadata
        .insert("source_instance_id".into(), Value::String("removed".into()));
    database.upsert_asset(&asset).unwrap();
    for (id, enabled, deleted) in [
        ("local-a", true, false),
        ("local-b", false, false),
        ("removed", true, true),
    ] {
        database
            .upsert_source_instance(&SourceInstance {
                id: id.into(),
                plugin_id: "org.wallpaper.source.local-folders".into(),
                name: id.into(),
                plugin_version: "0.1.0".into(),
                enabled,
                use_proxy: false,
                config_schema_version: 1,
                config: BTreeMap::new(),
                updated_at: Utc::now(),
                deleted_at: deleted.then(Utc::now),
            })
            .unwrap();
        database.link_source_asset(id, "image", asset.id).unwrap();
        database
            .link_source_asset(id, "same-image-again", asset.id)
            .unwrap();
    }
    let rule = RotationRule {
        id: Uuid::new_v4(),
        name: "Subscribed artwork".into(),
        enabled: true,
        priority: 1,
        target_display_ids: vec![],
        triggers: vec![RuleTrigger::OnStartup],
        sources: vec![],
        selection_mode: Default::default(),
        avoid_recent_count: 0,
        favorite_weight: 1,
        placement: Placement::Fit,
        updated_at: Utc::now(),
        deleted_at: None,
    };
    for (sources, count) in [
        (vec!["local-a"], 1),
        (vec!["local-b"], 1),
        (vec!["local-a", "local-b"], 1),
        (vec!["removed"], 0),
        (vec!["missing"], 0),
    ] {
        let mut selected_rule = rule.clone();
        selected_rule.sources = sources
            .iter()
            .map(|id| CandidateSource::Subscription((*id).into()))
            .collect();
        let config = AutomationConfig {
            schema_version: 1,
            enabled: true,
            default_policy_id: None,
            resume_after: None,
            rules: vec![AutomationPolicy::from(selected_rule)],
            extensions: BTreeMap::new(),
        };
        let plan = plan_rules_in_database(
            &database,
            Some(&config),
            RuleEvent::Startup,
            "2026-11-30T10:00:00Z",
            &["screen-A".into()],
            None,
        )
        .unwrap();
        assert_eq!(plan.decisions[0].candidate_count, count, "{sources:?}");
        assert_eq!(plan.actions.len(), count, "{sources:?}");
        if let Some(action) = plan.actions.first() {
            assert_eq!(action.asset_id, asset.id);
        }
    }
    assert_eq!(database.asset(asset.id).unwrap().unwrap(), asset);
}
