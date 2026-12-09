use super::*;
use serde_json::json;

fn seed(database: &Database, image: &Path) -> Uuid {
    let id = Uuid::new_v4();
    database
        .upsert_asset(&wallpaper_core::Asset {
            id,
            kind: wallpaper_core::AssetKind::Local,
            content_hash: None,
            local_path: Some(image.into()),
            source_plugin_id: None,
            source_item_id: None,
            source_page_url: None,
            title: None,
            description: None,
            width: 1,
            height: 1,
            mime_type: None,
            tags: vec![],
            content_rating: wallpaper_core::ContentRating::Safe,
            attribution: None,
            metadata: BTreeMap::new(),
            created_at: Utc::now(),
            updated_at: Utc::now(),
            deleted_at: None,
            hidden_at: None,
        })
        .unwrap();
    id
}

fn fixture() -> (tempfile::TempDir, Database, WallpaperTransactionIntent) {
    let root = tempfile::tempdir().unwrap();
    let image = root.path().join("prepared image.png");
    std::fs::write(&image, b"fixture").unwrap();
    let database = Database::open(&root.path().join("wallpaper.db")).unwrap();
    let asset_id = seed(&database, &image);
    let intent = WallpaperTransactionIntent {
        operation_id: Uuid::new_v4(),
        kind: WallpaperOperationKind::Desktop,
        asset_id: Some(asset_id),
        rule_id: None,
        driver_identity: "authorized-package-hash:configuration-hash".into(),
        targets: vec![WallpaperTransactionTarget {
            display_id: None,
            image_path: image.to_string_lossy().into(),
            placement: "fill".into(),
            asset_id: None,
        }],
        before_state: Some(json!({"image":"old","placement":"fill"})),
        expected_state: Some(json!({"image":image,"placement":"fill"})),
        metadata: None,
    };
    (root, database, intent)
}

fn result() -> WallpaperNativeResult {
    WallpaperNativeResult {
        applied_at: Utc::now(),
        after_state: None,
    }
}
fn observation(
    intent: &WallpaperTransactionIntent,
    kind: WallpaperObservationKind,
) -> WallpaperObservation {
    WallpaperObservation {
        kind,
        state: intent.expected_state.clone(),
        images: intent
            .targets
            .iter()
            .map(|target| {
                (
                    target.display_id.clone().unwrap_or("all".into()),
                    target.image_path.clone(),
                )
            })
            .collect(),
        observed_at: Utc::now(),
    }
}

#[test]
fn durable_acknowledgement_and_history_are_idempotent_across_connections() {
    let (root, database, intent) = fixture();
    let id = intent.operation_id;
    let prepared = database
        .prepare_wallpaper_transaction(intent.clone())
        .unwrap();
    assert_eq!(
        database
            .prepare_wallpaper_transaction(intent.clone())
            .unwrap(),
        prepared
    );
    assert!(database.commit_wallpaper_transaction(id).is_err());
    assert_eq!(database.pending_wallpaper_transactions().unwrap().len(), 1);
    let native = result();
    database
        .mark_wallpaper_native_applied(id, native.clone())
        .unwrap();
    drop(database);
    let database = Database::open(&root.path().join("wallpaper.db")).unwrap();
    assert_eq!(
        database.wallpaper_transaction(id).unwrap().unwrap().state,
        WallpaperTransactionState::NativeApplied
    );
    assert!(
        database
            .mark_wallpaper_native_applied(id, result())
            .is_err()
    );
    let committed = database.commit_wallpaper_transaction(id).unwrap();
    assert_eq!(
        database.commit_wallpaper_transaction(id).unwrap(),
        committed
    );
    assert_eq!(
        database.mark_wallpaper_native_applied(id, native).unwrap(),
        committed
    );
    assert_eq!(database.history(10).unwrap().len(), 1);
    assert_eq!(
        database.history(10).unwrap()[0].id,
        prepared.history_event_ids[0]
    );
    assert!(
        database
            .pending_wallpaper_transactions()
            .unwrap()
            .is_empty()
    );
    database.clear_history().unwrap();
    database.commit_wallpaper_transaction(id).unwrap();
    assert!(
        database.history(10).unwrap().is_empty(),
        "retry must respect deliberate history deletion"
    );
}

#[test]
fn per_target_assets_and_rule_history_commit_in_the_same_transaction() {
    let (root, database, mut intent) = fixture();
    let id = intent.operation_id;
    let second = root.path().join("second.png");
    std::fs::write(&second, b"second").unwrap();
    let second_asset = seed(&database, &second);
    intent.rule_id = Some(Uuid::new_v4());
    intent.targets[0].display_id = Some("DP-1".into());
    intent.targets.push(WallpaperTransactionTarget {
        display_id: Some("DP-2".into()),
        image_path: second.to_string_lossy().into(),
        placement: "fill".into(),
        asset_id: Some(second_asset),
    });
    database
        .prepare_wallpaper_transaction(intent.clone())
        .unwrap();
    database
        .mark_wallpaper_native_applied(id, result())
        .unwrap();
    database.connection.execute_batch("CREATE TRIGGER fail_second_history BEFORE INSERT ON history_events WHEN NEW.display_id='DP-2' BEGIN SELECT RAISE(ABORT,'injected history failure'); END;").unwrap();
    assert!(database.commit_wallpaper_transaction(id).is_err());
    assert!(database.history(10).unwrap().is_empty());
    assert!(
        database
            .last_rule_event(intent.rule_id.unwrap())
            .unwrap()
            .is_none()
    );
    assert_eq!(
        database.wallpaper_transaction(id).unwrap().unwrap().state,
        WallpaperTransactionState::NativeApplied
    );
    database
        .connection
        .execute_batch("DROP TRIGGER fail_second_history")
        .unwrap();
    let committed = database.commit_wallpaper_transaction(id).unwrap();
    assert_eq!(committed.history_event_ids.len(), 2);
    let history = database.history(10).unwrap();
    assert_eq!(history.len(), 2);
    assert!(
        history
            .iter()
            .any(|event| event.asset_id == second_asset
                && event.display_id.as_deref() == Some("DP-2"))
    );
    assert!(
        database
            .last_rule_event(intent.rule_id.unwrap())
            .unwrap()
            .is_some()
    );
}

#[test]
fn conflicting_intents_or_unusable_images_never_become_prepared() {
    let (_root, database, intent) = fixture();
    let id = intent.operation_id;
    database
        .prepare_wallpaper_transaction(intent.clone())
        .unwrap();
    let mut changed = intent.clone();
    changed.targets[0].placement = "fit".into();
    assert!(database.prepare_wallpaper_transaction(changed).is_err());
    let mut absent = intent.clone();
    absent.operation_id = Uuid::new_v4();
    absent.asset_id = Some(Uuid::new_v4());
    assert!(
        database
            .prepare_wallpaper_transaction(absent.clone())
            .is_err()
    );
    assert!(
        database
            .wallpaper_transaction(absent.operation_id)
            .unwrap()
            .is_none()
    );
    assert_eq!(
        database.wallpaper_transaction(id).unwrap().unwrap().intent,
        intent
    );
}

#[test]
fn exact_changed_state_can_recover_a_lost_acknowledgement_without_native_work() {
    let (root, database, intent) = fixture();
    let id = intent.operation_id;
    database
        .prepare_wallpaper_transaction(intent.clone())
        .unwrap();
    drop(database);
    let database = Database::open(&root.path().join("wallpaper.db")).unwrap();
    let recovered = database
        .reconcile_wallpaper_transaction(
            id,
            &intent.driver_identity,
            observation(&intent, WallpaperObservationKind::Exact),
        )
        .unwrap();
    assert_eq!(recovered.state, WallpaperTransactionState::NativeApplied);
    assert!(recovered.recovered);
    database.commit_wallpaper_transaction(id).unwrap();
    assert_eq!(database.history(10).unwrap().len(), 1);
}

#[test]
fn image_only_unknown_or_already_present_state_is_always_uncertain() {
    for kind in [
        WallpaperObservationKind::ImageOnly,
        WallpaperObservationKind::Unavailable,
        WallpaperObservationKind::Exact,
    ] {
        let (_root, database, mut intent) = fixture();
        let id = intent.operation_id;
        if kind == WallpaperObservationKind::Exact {
            intent.before_state = intent.expected_state.clone();
        }
        database
            .prepare_wallpaper_transaction(intent.clone())
            .unwrap();
        let record = database
            .reconcile_wallpaper_transaction(
                id,
                &intent.driver_identity,
                observation(&intent, kind),
            )
            .unwrap();
        assert_eq!(record.state, WallpaperTransactionState::InDoubt);
        assert!(database.commit_wallpaper_transaction(id).is_err());
        assert!(database.history(10).unwrap().is_empty());
        let repeated = database
            .reconcile_wallpaper_transaction(
                id,
                &intent.driver_identity,
                observation(&intent, WallpaperObservationKind::Exact),
            )
            .unwrap();
        assert_eq!(
            repeated.state,
            WallpaperTransactionState::InDoubt,
            "uncertainty requires explicit resolution"
        );
    }
}

#[test]
fn changed_binding_missing_images_and_partial_targets_stay_uncertain() {
    for scenario in ["driver", "missing", "partial"] {
        let (_root, database, intent) = fixture();
        let id = intent.operation_id;
        database
            .prepare_wallpaper_transaction(intent.clone())
            .unwrap();
        let mut observed = observation(&intent, WallpaperObservationKind::Exact);
        let identity = if scenario == "driver" {
            "other-package:config"
        } else {
            &intent.driver_identity
        };
        if scenario == "missing" {
            std::fs::remove_file(&intent.targets[0].image_path).unwrap();
            database
                .mark_wallpaper_native_applied(id, result())
                .unwrap();
        }
        if scenario == "partial" {
            observed.images.clear();
        }
        let record = database
            .reconcile_wallpaper_transaction(id, identity, observed)
            .unwrap();
        assert_eq!(
            record.state,
            WallpaperTransactionState::InDoubt,
            "{scenario}"
        );
    }
}

#[test]
fn durable_native_acknowledgement_does_not_need_a_current_image_query_to_commit() {
    let (_root, database, intent) = fixture();
    let id = intent.operation_id;
    database
        .prepare_wallpaper_transaction(intent.clone())
        .unwrap();
    database
        .mark_wallpaper_native_applied(id, result())
        .unwrap();
    let record = database
        .reconcile_wallpaper_transaction(
            id,
            &intent.driver_identity,
            WallpaperObservation {
                kind: WallpaperObservationKind::Unavailable,
                state: None,
                images: BTreeMap::new(),
                observed_at: Utc::now(),
            },
        )
        .unwrap();
    assert_eq!(record.state, WallpaperTransactionState::NativeApplied);
    database.commit_wallpaper_transaction(id).unwrap();
    assert_eq!(database.history(10).unwrap().len(), 1);
}

#[test]
fn explicit_resolution_does_not_execute_native_or_fabricate_exact_state() {
    for resolution in [
        WallpaperResolution::ConfirmedApplied,
        WallpaperResolution::Abandoned,
    ] {
        let (_root, database, intent) = fixture();
        let id = intent.operation_id;
        database
            .prepare_wallpaper_transaction(intent.clone())
            .unwrap();
        assert!(
            database
                .resolve_wallpaper_transaction(id, resolution, Some(Utc::now()))
                .is_err()
        );
        database
            .reconcile_wallpaper_transaction(
                id,
                &intent.driver_identity,
                observation(&intent, WallpaperObservationKind::Unavailable),
            )
            .unwrap();
        let record = database
            .resolve_wallpaper_transaction(id, resolution, Some(Utc::now()))
            .unwrap();
        if resolution == WallpaperResolution::ConfirmedApplied {
            assert_eq!(record.state, WallpaperTransactionState::NativeApplied);
            assert!(record.result.unwrap().after_state.is_none());
            database.commit_wallpaper_transaction(id).unwrap();
            assert_eq!(database.history(10).unwrap().len(), 1);
        } else {
            assert_eq!(record.state, WallpaperTransactionState::Abandoned);
            assert!(database.commit_wallpaper_transaction(id).is_err());
            assert!(database.history(10).unwrap().is_empty());
            assert!(
                database
                    .pending_wallpaper_transactions()
                    .unwrap()
                    .is_empty()
            );
        }
    }
}

#[test]
fn concurrent_commit_replies_share_one_history_event() {
    let (root, database, intent) = fixture();
    let id = intent.operation_id;
    database.prepare_wallpaper_transaction(intent).unwrap();
    database
        .mark_wallpaper_native_applied(id, result())
        .unwrap();
    drop(database);
    std::thread::scope(|scope| {
        let handles: Vec<_> = (0..8)
            .map(|_| {
                let path = root.path().join("wallpaper.db");
                scope.spawn(move || {
                    Database::open(&path)
                        .unwrap()
                        .commit_wallpaper_transaction(id)
                        .unwrap()
                })
            })
            .collect();
        let records: Vec<_> = handles
            .into_iter()
            .map(|handle| handle.join().unwrap())
            .collect();
        assert!(
            records
                .windows(2)
                .all(|pair| pair[0].history_event_ids == pair[1].history_event_ids)
        );
    });
    let database = Database::open(&root.path().join("wallpaper.db")).unwrap();
    assert_eq!(database.history(10).unwrap().len(), 1);
}

#[test]
fn migration_and_backup_restore_preserve_history_settings_and_pending_intent() {
    let (root, database, intent) = fixture();
    let id = intent.operation_id;
    database.set_setting("kept.setting", "kept").unwrap();
    database
        .connection
        .execute_batch(
            "DROP TABLE wallpaper_history_operations; DROP TABLE wallpaper_transactions; DELETE FROM schema_version WHERE version>=8;",
        )
        .unwrap();
    drop(database);
    let database = Database::open(&root.path().join("wallpaper.db")).unwrap();
    assert_eq!(
        database.setting("kept.setting").unwrap().as_deref(),
        Some("kept")
    );
    assert!(database.asset(intent.asset_id.unwrap()).unwrap().is_some());
    database.prepare_wallpaper_transaction(intent).unwrap();
    let backup = root.path().join("snapshot.db");
    database.export_backup(&backup, true).unwrap();
    let restored = root.path().join("restored.db");
    Database::restore_backup_in_place(&restored, Some(&backup)).unwrap();
    let database = Database::open(&restored).unwrap();
    let pending = database.pending_wallpaper_transactions().unwrap();
    assert_eq!(pending.len(), 1);
    assert_eq!(pending[0].intent.operation_id, id);
    let record = database
        .reconcile_wallpaper_transaction(
            id,
            "different-restored-session",
            WallpaperObservation {
                kind: WallpaperObservationKind::Unavailable,
                state: None,
                images: BTreeMap::new(),
                observed_at: Utc::now(),
            },
        )
        .unwrap();
    assert_eq!(record.state, WallpaperTransactionState::InDoubt);
}

fn failure(compensation: WallpaperCompensation) -> WallpaperFailureResult {
    WallpaperFailureResult {
        failed_at: Utc::now(),
        error_code: "native_set_failed".into(),
        compensation,
        diagnostic: Some(
            json!({"native_error":"fixture failure","rollback":"recorded separately from native success"}),
        ),
    }
}

#[test]
fn verified_failure_records_one_failed_history_and_rule_event_atomically() {
    let (_root, database, mut intent) = fixture();
    intent.rule_id = Some(Uuid::new_v4());
    let id = intent.operation_id;
    database
        .prepare_wallpaper_transaction(intent.clone())
        .unwrap();
    let failure = failure(WallpaperCompensation::VerifiedRestored);
    database.connection.execute_batch("CREATE TRIGGER fail_failure_journal BEFORE UPDATE ON wallpaper_transactions WHEN NEW.state='failed' BEGIN SELECT RAISE(ABORT,'injected journal failure'); END;").unwrap();
    assert!(
        database
            .record_wallpaper_transaction_failure(id, failure.clone())
            .is_err()
    );
    assert!(database.history(10).unwrap().is_empty());
    assert!(
        database
            .last_rule_event(intent.rule_id.unwrap())
            .unwrap()
            .is_none()
    );
    assert_eq!(
        database.wallpaper_transaction(id).unwrap().unwrap().state,
        WallpaperTransactionState::Prepared
    );
    database
        .connection
        .execute_batch("DROP TRIGGER fail_failure_journal")
        .unwrap();
    let record = database
        .record_wallpaper_transaction_failure(id, failure.clone())
        .unwrap();
    assert_eq!(record.state, WallpaperTransactionState::Failed);
    assert!(record.result.is_none());
    assert_eq!(
        database
            .record_wallpaper_transaction_failure(id, failure.clone())
            .unwrap(),
        record
    );
    let mut conflicting = failure;
    conflicting.error_code = "different".into();
    assert!(
        database
            .record_wallpaper_transaction_failure(id, conflicting)
            .is_err()
    );
    assert_eq!(database.history(10).unwrap().len(), 1);
    assert!(!database.history(10).unwrap()[0].succeeded);
    assert!(
        database
            .last_rule_event(intent.rule_id.unwrap())
            .unwrap()
            .is_some()
    );
    assert!(
        database
            .pending_wallpaper_transactions()
            .unwrap()
            .is_empty()
    );
    assert!(database.commit_wallpaper_transaction(id).is_err());
}

#[test]
fn uncertain_failure_keeps_diagnostic_and_user_confirmation_reuses_history_identity() {
    let (_root, database, intent) = fixture();
    let id = intent.operation_id;
    let prepared = database
        .prepare_wallpaper_transaction(intent.clone())
        .unwrap();
    let failure = failure(WallpaperCompensation::Unverified);
    let uncertain = database
        .record_wallpaper_transaction_failure(id, failure.clone())
        .unwrap();
    assert_eq!(uncertain.state, WallpaperTransactionState::InDoubt);
    assert!(!database.history(10).unwrap()[0].succeeded);
    let observed = database
        .reconcile_wallpaper_transaction(
            id,
            &intent.driver_identity,
            observation(&intent, WallpaperObservationKind::Exact),
        )
        .unwrap();
    assert_eq!(observed.state, WallpaperTransactionState::InDoubt);
    assert!(database.commit_wallpaper_transaction(id).is_err());
    database
        .resolve_wallpaper_transaction(id, WallpaperResolution::ConfirmedApplied, Some(Utc::now()))
        .unwrap();
    let committed = database.commit_wallpaper_transaction(id).unwrap();
    assert_eq!(committed.failure, Some(failure));
    assert_eq!(committed.history_event_ids, prepared.history_event_ids);
    let history = database.history(10).unwrap();
    assert_eq!(history.len(), 1);
    assert!(history[0].succeeded);
    assert_eq!(history[0].id, prepared.history_event_ids[0]);
    assert_eq!(
        database.commit_wallpaper_transaction(id).unwrap(),
        committed
    );
}

#[test]
fn cancellation_before_native_is_abandoned_without_success_or_failure_history() {
    let (_root, database, intent) = fixture();
    let id = intent.operation_id;
    database.prepare_wallpaper_transaction(intent).unwrap();
    let aborted = database
        .abort_prepared_wallpaper_transaction(id, Some("new intent superseded plan".into()))
        .unwrap();
    assert_eq!(aborted.state, WallpaperTransactionState::Abandoned);
    assert_eq!(
        database
            .abort_prepared_wallpaper_transaction(id, None)
            .unwrap(),
        aborted
    );
    assert!(database.history(10).unwrap().is_empty());
    assert!(
        database
            .wallpaper_transaction_history(100)
            .unwrap()
            .is_empty()
    );
    assert!(
        database
            .pending_wallpaper_transactions()
            .unwrap()
            .is_empty()
    );
    assert!(
        database
            .mark_wallpaper_native_applied(id, result())
            .is_err()
    );
}

#[test]
fn history_read_model_tracks_failure_confirmation_and_deliberate_deletion() {
    let (_root, database, mut intent) = fixture();
    intent.kind = WallpaperOperationKind::UndoLockScreen;
    intent.rule_id = Some(Uuid::new_v4());
    intent.targets[0].display_id = Some("display 中文".into());
    let prepared = database
        .prepare_wallpaper_transaction(intent.clone())
        .unwrap();
    assert!(
        database
            .wallpaper_transaction_history(100)
            .unwrap()
            .is_empty()
    );
    let failed = failure(WallpaperCompensation::Unverified);
    database
        .record_wallpaper_transaction_failure(intent.operation_id, failed.clone())
        .unwrap();
    let before = database.wallpaper_transaction_history(100).unwrap();
    assert_eq!(before.len(), 1);
    assert_eq!(before[0].id, prepared.history_event_ids[0]);
    assert_eq!(before[0].operation_id, intent.operation_id);
    assert_eq!(before[0].kind, intent.kind);
    assert_eq!(before[0].asset_id, intent.asset_id.unwrap());
    assert_eq!(before[0].display_id, intent.targets[0].display_id);
    assert_eq!(before[0].rule_id, intent.rule_id);
    assert!(!before[0].succeeded);
    assert_eq!(
        before[0].error_code.as_deref(),
        Some(failed.error_code.as_str())
    );
    database
        .resolve_wallpaper_transaction(
            intent.operation_id,
            WallpaperResolution::ConfirmedApplied,
            Some(Utc::now()),
        )
        .unwrap();
    database
        .commit_wallpaper_transaction(intent.operation_id)
        .unwrap();
    let after = database.wallpaper_transaction_history(100).unwrap();
    assert_eq!(after.len(), 1);
    assert_eq!(after[0].id, before[0].id);
    assert!(after[0].succeeded);
    assert!(after[0].error_code.is_none());
    assert!(database.wallpaper_transaction_history(0).is_err());
    assert!(database.wallpaper_transaction_history(101).is_err());
    database.clear_history().unwrap();
    database
        .commit_wallpaper_transaction(intent.operation_id)
        .unwrap();
    assert!(
        database
            .wallpaper_transaction_history(100)
            .unwrap()
            .is_empty()
    );
    assert_eq!(
        database
            .wallpaper_transaction(intent.operation_id)
            .unwrap()
            .unwrap()
            .state,
        WallpaperTransactionState::Committed
    );
}

#[test]
fn schema_eight_upgrade_backfills_only_history_links_and_preserves_the_ledger() {
    let (root, database, intent) = fixture();
    database
        .set_setting("history.upgrade", "preserved")
        .unwrap();
    let prepared = database
        .prepare_wallpaper_transaction(intent.clone())
        .unwrap();
    database
        .mark_wallpaper_native_applied(intent.operation_id, result())
        .unwrap();
    database
        .commit_wallpaper_transaction(intent.operation_id)
        .unwrap();
    database
        .record_history(&HistoryEvent {
            id: Uuid::new_v4(),
            asset_id: intent.asset_id.unwrap(),
            display_id: None,
            rule_id: None,
            applied_at: Utc::now(),
            succeeded: true,
            error_code: None,
        })
        .unwrap();
    let before = database.history(100).unwrap();
    assert_eq!(before.len(), 2);
    database
        .connection
        .execute_batch(
            "DROP TABLE wallpaper_history_operations; DELETE FROM schema_version WHERE version>=9;",
        )
        .unwrap();
    drop(database);
    let database = Database::open(&root.path().join("wallpaper.db")).unwrap();
    assert_eq!(
        super::super::schema_version(&database.connection).unwrap(),
        super::super::CURRENT_SCHEMA_VERSION
    );
    assert_eq!(
        database.setting("history.upgrade").unwrap().as_deref(),
        Some("preserved")
    );
    assert_eq!(database.history(100).unwrap(), before);
    let read = database.wallpaper_transaction_history(100).unwrap();
    assert_eq!(read.len(), 1);
    assert_eq!(read[0].id, prepared.history_event_ids[0]);
    assert_eq!(read[0].operation_id, intent.operation_id);
    database.clear_history().unwrap();
    drop(database);
    let database = Database::open(&root.path().join("wallpaper.db")).unwrap();
    database
        .commit_wallpaper_transaction(intent.operation_id)
        .unwrap();
    assert!(
        database
            .wallpaper_transaction_history(100)
            .unwrap()
            .is_empty()
    );
}

#[test]
fn prepare_rolls_back_if_the_normalized_history_mapping_cannot_be_written() {
    let (_root, database, intent) = fixture();
    let id = intent.operation_id;
    database.connection.execute_batch("CREATE TRIGGER reject_history_mapping BEFORE INSERT ON wallpaper_history_operations BEGIN SELECT RAISE(ABORT,'injected mapping failure'); END;").unwrap();
    assert!(database.prepare_wallpaper_transaction(intent).is_err());
    assert!(database.wallpaper_transaction(id).unwrap().is_none());
    assert!(database.history(100).unwrap().is_empty());
}

#[test]
fn lost_native_ack_write_is_not_reclassified_as_a_confirmed_failure() {
    let (root, database, intent) = fixture();
    let id = intent.operation_id;
    database
        .prepare_wallpaper_transaction(intent.clone())
        .unwrap();
    database.connection.execute_batch("CREATE TRIGGER fail_native_ack BEFORE UPDATE ON wallpaper_transactions WHEN NEW.state='native_applied' BEGIN SELECT RAISE(ABORT,'injected ack write failure'); END;").unwrap();
    assert!(
        database
            .mark_wallpaper_native_applied(id, result())
            .is_err()
    );
    assert!(database.history(10).unwrap().is_empty());
    drop(database);
    let database = Database::open(&root.path().join("wallpaper.db")).unwrap();
    let record = database
        .reconcile_wallpaper_transaction(
            id,
            &intent.driver_identity,
            observation(&intent, WallpaperObservationKind::Unavailable),
        )
        .unwrap();
    assert_eq!(record.state, WallpaperTransactionState::InDoubt);
    assert!(record.failure.is_none());
}

#[test]
fn journal_sync_setting_is_connection_local_and_native_success_cannot_become_failure() {
    let (root, database, intent) = fixture();
    let id = intent.operation_id;
    let other = Database::open(&root.path().join("wallpaper.db")).unwrap();
    other
        .connection
        .pragma_update(None, "synchronous", "NORMAL")
        .unwrap();
    database.prepare_wallpaper_transaction(intent).unwrap();
    assert_eq!(
        database
            .connection
            .pragma_query_value(None, "synchronous", |row| row.get::<_, i64>(0))
            .unwrap(),
        2
    );
    assert_eq!(
        other
            .connection
            .pragma_query_value(None, "synchronous", |row| row.get::<_, i64>(0))
            .unwrap(),
        1
    );
    database
        .mark_wallpaper_native_applied(id, result())
        .unwrap();
    assert!(
        database
            .abort_prepared_wallpaper_transaction(id, None)
            .is_err()
    );
    assert!(
        database
            .record_wallpaper_transaction_failure(
                id,
                failure(WallpaperCompensation::VerifiedUnchanged)
            )
            .is_err()
    );
    assert_eq!(
        database.wallpaper_transaction(id).unwrap().unwrap().state,
        WallpaperTransactionState::NativeApplied
    );
}
