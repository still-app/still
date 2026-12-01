use std::{
    collections::HashSet,
    fs,
    io::{Read, Write},
    path::{Path, PathBuf},
};

use serde::Serialize;
use sha2::{Digest, Sha256};
use uuid::Uuid;
use wallpaper_core::automation::{AutomationConfig, AutomationPolicy, LegacyRotationPreferences};

use crate::{Database, StorageError};

pub const AUTOMATION_SNAPSHOT_KEY: &str = "automation.last_valid";
const MAXIMUM_DOCUMENT_BYTES: usize = 1024 * 1024;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AutomationDocument {
    pub config: AutomationConfig,
    pub revision: String,
}

fn failure(error: impl std::fmt::Display) -> StorageError {
    StorageError::Automation(error.to_string())
}

fn parse(bytes: &[u8]) -> Result<AutomationConfig, StorageError> {
    let config: AutomationConfig = serde_json::from_slice(bytes).map_err(failure)?;
    config.validate().map_err(failure)?;
    Ok(config)
}

fn read(path: &Path) -> Result<Option<Vec<u8>>, StorageError> {
    let metadata = match fs::symlink_metadata(path) {
        Ok(metadata) => metadata,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(error) => return Err(failure(error)),
    };
    if !metadata.is_file() || metadata.len() > MAXIMUM_DOCUMENT_BYTES as u64 {
        return Err(failure(
            "automation.json must be a regular file of at most 1 MiB",
        ));
    }
    let mut bytes = Vec::new();
    fs::File::open(path)
        .map_err(failure)?
        .take(MAXIMUM_DOCUMENT_BYTES as u64 + 1)
        .read_to_end(&mut bytes)
        .map_err(failure)?;
    if bytes.len() > MAXIMUM_DOCUMENT_BYTES {
        return Err(failure("document exceeds 1 MiB"));
    }
    Ok(Some(bytes))
}

fn revision(bytes: &[u8]) -> String {
    format!("{:x}", Sha256::digest(bytes))
}

fn current_config(
    database: &Database,
    current: Option<&[u8]>,
    legacy: LegacyRotationPreferences,
) -> Result<AutomationConfig, StorageError> {
    if let Some(bytes) = current {
        return parse(bytes);
    }
    if let Some(snapshot) = database.setting(AUTOMATION_SNAPSHOT_KEY)? {
        return parse(snapshot.as_bytes());
    }
    Ok(AutomationConfig::migrate(database.rules()?, legacy))
}

impl Database {
    /// The JSON document is authoritative; SQLite holds its validated recovery
    /// snapshot and the rule projection used by history, sync and older readers.
    pub fn load_automation(
        &self,
        path: &Path,
        legacy: LegacyRotationPreferences,
    ) -> Result<AutomationDocument, StorageError> {
        self.edit_automation(path, None, |database, current| {
            current_config(database, current, legacy)
        })
    }

    pub fn save_automation(
        &self,
        path: &Path,
        config: AutomationConfig,
        expected_revision: Option<&str>,
    ) -> Result<AutomationDocument, StorageError> {
        config.validate().map_err(failure)?;
        self.edit_automation(path, expected_revision, |_, _| Ok(config))
    }

    pub fn restore_automation(
        &self,
        path: &Path,
        expected_revision: Option<&str>,
    ) -> Result<AutomationDocument, StorageError> {
        self.edit_automation(path, expected_revision, |database, _| {
            let snapshot = database
                .setting(AUTOMATION_SNAPSHOT_KEY)?
                .ok_or_else(|| failure("no previously valid configuration is available"))?;
            parse(snapshot.as_bytes())
        })
    }

    /// Compatibility writers edit the same document after migration, preserving
    /// adaptation and unknown advanced/plugin fields on an existing policy.
    pub fn upsert_automation_rule(
        &self,
        path: &Path,
        rule: wallpaper_core::RotationRule,
    ) -> Result<AutomationDocument, StorageError> {
        self.edit_automation(path, None, |database, current| {
            let mut config = current_config(database, current, Default::default())?;
            if let Some(policy) = config
                .rules
                .iter_mut()
                .find(|policy| policy.rule.id == rule.id)
            {
                policy.rule = rule;
            } else {
                config.rules.push(AutomationPolicy::from(rule));
            }
            Ok(config)
        })
    }

    pub fn remove_automation_rule(&self, path: &Path, id: Uuid) -> Result<bool, StorageError> {
        let mut removed = false;
        self.edit_automation(path, None, |database, current| {
            let mut config = current_config(database, current, Default::default())?;
            let count = config.rules.len();
            config.rules.retain(|policy| policy.rule.id != id);
            removed = count != config.rules.len();
            if config.default_policy_id == Some(id) {
                config.default_policy_id = None;
            }
            Ok(config)
        })?;
        Ok(removed)
    }

    fn edit_automation(
        &self,
        path: &Path,
        expected_revision: Option<&str>,
        edit: impl FnOnce(&Self, Option<&[u8]>) -> Result<AutomationConfig, StorageError>,
    ) -> Result<AutomationDocument, StorageError> {
        let mut swap = None;
        let result = self.with_transaction(|database| {
            let current = read(path)?;
            if let Some(expected) = expected_revision
                && current.as_deref().map(revision).as_deref() != Some(expected)
            {
                return Err(failure(
                    "configuration changed since it was opened; reload before saving",
                ));
            }
            let config = edit(database, current.as_deref())?;
            config.validate().map_err(failure)?;
            let json = serde_json::to_string(&config)?;
            if json.len() > MAXIMUM_DOCUMENT_BYTES {
                return Err(failure("document exceeds 1 MiB"));
            }
            // The document is the source of truth even if a compatibility
            // reader/writer or restored database changed its derived rows.
            let projected: Vec<wallpaper_core::RotationRule> = database
                .connection
                .prepare("SELECT json FROM rotation_rules")?
                .query_map([], |row| row.get::<_, String>(0))?
                .map(|row| Ok(serde_json::from_str(&row?)?))
                .collect::<Result<_, StorageError>>()?;
            let ids: HashSet<_> = config.rules.iter().map(|policy| policy.rule.id).collect();
            for old in &projected {
                if old.deleted_at.is_none() && !ids.contains(&old.id) {
                    database.remove_rule(old.id)?;
                }
            }
            for policy in &config.rules {
                if !projected.iter().any(|stored| stored == &policy.rule) {
                    database.upsert_rule(&policy.rule)?;
                }
            }
            if database.setting(AUTOMATION_SNAPSHOT_KEY)?.as_deref() != Some(&json) {
                database.set_setting(AUTOMATION_SNAPSHOT_KEY, &json)?;
            }
            let bytes = if current
                .as_deref()
                .and_then(|bytes| parse(bytes).ok())
                .as_ref()
                == Some(&config)
            {
                current.expect("matching configuration has source bytes")
            } else {
                let mut bytes = serde_json::to_vec_pretty(&config)?;
                bytes.push(b'\n');
                if bytes.len() > MAXIMUM_DOCUMENT_BYTES {
                    return Err(failure("formatted document exceeds 1 MiB"));
                }
                if read(path)? != current {
                    return Err(failure(
                        "configuration changed while editing; reload before saving",
                    ));
                }
                swap = Some(FileSwap::install(path, &bytes)?);
                bytes
            };
            Ok(AutomationDocument {
                config,
                revision: revision(&bytes),
            })
        });
        if result.is_err()
            && let Some(swap) = swap
            && let Err(rollback) = swap.rollback()
        {
            return Err(failure(format!(
                "{}; rollback failed: {rollback}",
                result.as_ref().unwrap_err()
            )));
        }
        result
    }
}

struct FileSwap {
    path: PathBuf,
    backup: PathBuf,
    had_previous: bool,
    installed_revision: String,
}

impl FileSwap {
    fn install(path: &Path, bytes: &[u8]) -> Result<Self, StorageError> {
        let temporary = path.with_extension(format!("{}.tmp", Uuid::new_v4()));
        let backup = path.with_extension("json.bak");
        let mut options = fs::OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let outcome = (|| {
            let mut file = options.open(&temporary).map_err(failure)?;
            file.write_all(bytes).map_err(failure)?;
            file.sync_all().map_err(failure)?;
            let had_previous = path.exists();
            if had_previous {
                if backup.exists() {
                    fs::remove_file(&backup).map_err(failure)?;
                }
                fs::rename(path, &backup).map_err(failure)?;
            }
            if let Err(error) = fs::rename(&temporary, path) {
                if had_previous {
                    fs::rename(&backup, path).map_err(failure)?;
                }
                return Err(failure(error));
            }
            Ok(Self {
                path: path.to_owned(),
                backup,
                had_previous,
                installed_revision: revision(bytes),
            })
        })();
        if temporary.exists() {
            let _ = fs::remove_file(temporary);
        }
        outcome
    }

    fn rollback(self) -> Result<(), StorageError> {
        if read(&self.path)?.as_deref().map(revision).as_deref() != Some(&self.installed_revision) {
            return Err(failure(
                "configuration changed during rollback; previous document remains in automation.json.bak",
            ));
        }
        fs::remove_file(&self.path).map_err(failure)?;
        if self.had_previous {
            fs::rename(self.backup, self.path).map_err(failure)?;
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use wallpaper_core::{RuleTrigger, SelectionMode};

    #[test]
    fn migration_is_once_and_preserves_history_references_and_legacy_preferences() {
        let folder = tempfile::tempdir().unwrap();
        let database = Database::open(&folder.path().join("library.db")).unwrap();
        let path = folder.path().join("automation.json");
        let preferences = LegacyRotationPreferences {
            enabled: true,
            interval_seconds: 47,
            favorites_only: true,
            shuffle: false,
        };
        let first = database.load_automation(&path, preferences).unwrap();
        let second = database.load_automation(&path, Default::default()).unwrap();
        assert_eq!(first.config, second.config);
        assert_eq!(first.revision, second.revision);
        assert_eq!(
            second.config.rules[0].rule.triggers,
            vec![RuleTrigger::IntervalSeconds(47)]
        );
        assert_eq!(
            second.config.rules[0].rule.selection_mode,
            SelectionMode::Sequential
        );
        assert_eq!(
            database.rules().unwrap()[0].id,
            first.config.default_policy_id.unwrap()
        );
    }

    #[test]
    fn invalid_external_edits_keep_last_valid_snapshot_and_can_be_explicitly_restored() {
        let folder = tempfile::tempdir().unwrap();
        let database = Database::in_memory().unwrap();
        let path = folder.path().join("automation.json");
        let first = database.load_automation(&path, Default::default()).unwrap();
        fs::write(&path, b"invalid JSON").unwrap();
        assert!(database.load_automation(&path, Default::default()).is_err());
        assert_eq!(
            database.rules().unwrap()[0].id,
            first.config.default_policy_id.unwrap()
        );
        let restored = database
            .restore_automation(&path, Some(&revision(b"invalid JSON")))
            .unwrap();
        assert_eq!(restored.config, first.config);
    }

    #[test]
    fn stale_editor_and_invalid_documents_do_not_partially_change_file_or_projection() {
        let folder = tempfile::tempdir().unwrap();
        let database = Database::in_memory().unwrap();
        let path = folder.path().join("automation.json");
        let first = database.load_automation(&path, Default::default()).unwrap();
        let mut changed = first.config.clone();
        changed.enabled = true;
        let saved = database
            .save_automation(&path, changed, Some(&first.revision))
            .unwrap();
        let bytes = fs::read(&path).unwrap();
        assert!(
            database
                .save_automation(&path, first.config.clone(), Some(&first.revision))
                .is_err()
        );
        let mut invalid = saved.config;
        invalid.rules.clear();
        assert!(
            database
                .save_automation(&path, invalid, Some(&saved.revision))
                .is_err()
        );
        assert_eq!(fs::read(&path).unwrap(), bytes);
        assert_eq!(database.rules().unwrap().len(), 1);
    }

    #[test]
    fn sqlite_failure_before_commit_restores_the_previous_file() {
        let folder = tempfile::tempdir().unwrap();
        let database = Database::in_memory().unwrap();
        let path = folder.path().join("automation.json");
        let first = database.load_automation(&path, Default::default()).unwrap();
        let bytes = fs::read(&path).unwrap();
        database.connection.execute_batch("PRAGMA foreign_keys=ON;
            CREATE TABLE automation_test_parent (id INTEGER PRIMARY KEY);
            CREATE TABLE automation_test_child (parent INTEGER REFERENCES automation_test_parent(id) DEFERRABLE INITIALLY DEFERRED);
            CREATE TRIGGER reject_policy AFTER UPDATE ON rotation_rules BEGIN INSERT INTO automation_test_child VALUES(999); END;").unwrap();
        let mut changed = first.config;
        changed.rules[0].rule.name = "Edited".into();
        assert!(database.save_automation(&path, changed, None).is_err());
        assert_eq!(fs::read(&path).unwrap(), bytes);
        assert_ne!(database.rules().unwrap()[0].name, "Edited");
    }

    #[test]
    fn file_installation_failure_rolls_back_sqlite_and_preserves_the_previous_document() {
        let folder = tempfile::tempdir().unwrap();
        let database = Database::in_memory().unwrap();
        let path = folder.path().join("automation.json");
        let first = database.load_automation(&path, Default::default()).unwrap();
        let bytes = fs::read(&path).unwrap();
        fs::create_dir(path.with_extension("json.bak")).unwrap();
        let mut changed = first.config.clone();
        changed.rules[0].rule.name = "Edited".into();
        assert!(
            database
                .save_automation(&path, changed, Some(&first.revision))
                .is_err()
        );
        assert_eq!(fs::read(&path).unwrap(), bytes);
        assert_eq!(
            database.rules().unwrap()[0].name,
            first.config.rules[0].rule.name
        );
    }

    #[test]
    fn an_external_write_during_a_basic_edit_is_not_overwritten() {
        let folder = tempfile::tempdir().unwrap();
        let database = Database::in_memory().unwrap();
        let path = folder.path().join("automation.json");
        let first = database.load_automation(&path, Default::default()).unwrap();
        let mut external = first.config.clone();
        external.enabled = true;
        let external_bytes = serde_json::to_vec_pretty(&external).unwrap();
        let result = database.edit_automation(&path, Some(&first.revision), |_, _| {
            fs::write(&path, &external_bytes).unwrap();
            let mut config = first.config.clone();
            config.rules[0].rule.name = "Basic edit".into();
            Ok(config)
        });
        assert!(
            result
                .unwrap_err()
                .to_string()
                .contains("changed while editing")
        );
        assert_eq!(fs::read(&path).unwrap(), external_bytes);
        assert_eq!(database.rules().unwrap()[0], first.config.rules[0].rule);
        let imported = database.load_automation(&path, Default::default()).unwrap();
        assert_eq!(imported.config, external);
    }

    #[test]
    fn an_unchanged_document_repairs_a_drifted_rule_projection() {
        let folder = tempfile::tempdir().unwrap();
        let database = Database::in_memory().unwrap();
        let path = folder.path().join("automation.json");
        let first = database.load_automation(&path, Default::default()).unwrap();
        let bytes = fs::read(&path).unwrap();
        let mut drifted = first.config.rules[0].rule.clone();
        drifted.name = "Legacy projection edit".into();
        database.upsert_rule(&drifted).unwrap();
        let recovered = database.load_automation(&path, Default::default()).unwrap();
        assert_eq!(recovered.config, first.config);
        assert_eq!(database.rules().unwrap()[0], first.config.rules[0].rule);
        assert_eq!(fs::read(&path).unwrap(), bytes);
    }
}
