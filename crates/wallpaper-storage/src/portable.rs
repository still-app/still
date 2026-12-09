use std::path::Path;

use rusqlite::params;
use serde_json::Value;

use super::{Database, StorageError};

const ROOT_KEY: &str = "portable.root";

impl Database {
    /// Rebase owned paths after moving a portable directory. External folders
    /// and credentials keep their original values. Snapshot readers do not bind.
    pub fn bind_portable_root(&self, root: &Path) -> Result<(), StorageError> {
        let current = normalized(&root.to_string_lossy());
        // Read-only fast path avoids acquiring an exclusive BEGIN IMMEDIATE
        // write lock on every FFI call when the portable root is already bound.
        if self.setting(ROOT_KEY)?.as_deref() == Some(&current) {
            return Ok(());
        }
        self.with_transaction(|db| {
            let stored = db.setting(ROOT_KEY)?;
            if stored.as_deref() == Some(&current) {
                return Ok(());
            }
            let previous = match stored {
                Some(value) => Some(value),
                None => db.infer_legacy_root(root)?,
            };
            if let Some(previous) = previous
                && normalized(&previous) != current
            {
                let previous = normalized(&previous);
                for (table, column) in [("assets", "local_path"), ("library_folders", "path")] {
                    let rows = db
                        .connection
                        .prepare(&format!(
                            "SELECT rowid, {column} FROM {table} WHERE {column} IS NOT NULL"
                        ))?
                        .query_map([], |row| {
                            Ok((row.get::<_, i64>(0)?, row.get::<_, String>(1)?))
                        })?
                        .collect::<Result<Vec<_>, _>>()?;
                    for (id, value) in rows {
                        if let Some(value) = relocated(&value, &previous, root) {
                            db.connection.execute(
                                &format!("UPDATE {table} SET {column}=?1 WHERE rowid=?2"),
                                params![value, id],
                            )?;
                        }
                    }
                }
                for (table, column) in [
                    ("assets", "json"),
                    ("library_folders", "json"),
                    ("rotation_rules", "json"),
                    ("plugin_installations", "config_json"),
                    ("source_instances", "config_json"),
                    ("source_contents", "config_json"),
                ] {
                    let rows = db
                        .connection
                        .prepare(&format!("SELECT rowid, {column} FROM {table}"))?
                        .query_map([], |row| {
                            Ok((row.get::<_, i64>(0)?, row.get::<_, String>(1)?))
                        })?
                        .collect::<Result<Vec<_>, _>>()?;
                    for (id, json) in rows {
                        let mut value: Value = serde_json::from_str(&json)?;
                        if relocate_json(&mut value, &previous, root) {
                            db.connection.execute(
                                &format!("UPDATE {table} SET {column}=?1 WHERE rowid=?2"),
                                params![serde_json::to_string(&value)?, id],
                            )?;
                        }
                    }
                }
                db.connection.execute(
                    "DELETE FROM settings
                         WHERE key LIKE 'source.preview.%'
                            OR key LIKE 'source.search.%'
                            OR key LIKE 'source.diagnostic.%'",
                    [],
                )?;
            }
            db.set_setting(ROOT_KEY, &current)
        })
    }

    fn infer_legacy_root(&self, root: &Path) -> Result<Option<String>, StorageError> {
        let mut statement = self.connection.prepare("SELECT local_path FROM assets WHERE source_plugin_id IS NOT NULL AND local_path IS NOT NULL")?;
        for value in statement.query_map([], |row| row.get::<_, String>(0))? {
            let value = normalized(&value?);
            for marker in ["/sources/", "/library/items/"] {
                if let Some((previous, suffix)) = value.rsplit_once(marker) {
                    let relative = format!("{}{suffix}", &marker[1..]);
                    if !relative.split('/').any(|part| part == "..")
                        && root.join(relative).is_file()
                    {
                        return Ok(Some(previous.to_owned()));
                    }
                }
            }
        }
        Ok(None)
    }
}

fn normalized(value: &str) -> String {
    value
        .strip_prefix(r"\\?\")
        .unwrap_or(value)
        .replace('\\', "/")
        .trim_end_matches('/')
        .to_owned()
}

fn relocated(value: &str, previous: &str, root: &Path) -> Option<String> {
    let path = normalized(value);
    let suffix = path.strip_prefix(previous)?;
    if !suffix.is_empty() && !suffix.starts_with('/') {
        return None;
    }
    let relative = suffix.trim_start_matches('/');
    if relative.split('/').any(|part| part == "..") {
        return None;
    }
    let mut target = root.to_path_buf();
    for component in relative.split('/').filter(|part| !part.is_empty()) {
        target.push(component);
    }
    Some(target.to_string_lossy().into_owned())
}

fn relocate_json(value: &mut Value, previous: &str, root: &Path) -> bool {
    match value {
        Value::String(text) => {
            if let Some(replacement) = relocated(text, previous, root) {
                *text = replacement;
                true
            } else {
                false
            }
        }
        Value::Array(items) => {
            let mut changed = false;
            for item in items {
                changed |= relocate_json(item, previous, root);
            }
            changed
        }
        Value::Object(items) => {
            let mut changed = false;
            for item in items.values_mut() {
                changed |= relocate_json(item, previous, root);
            }
            changed
        }
        _ => false,
    }
}
