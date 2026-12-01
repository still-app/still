INSERT OR IGNORE INTO schema_version (version, applied_at)
VALUES (3, strftime('%Y-%m-%dT%H:%M:%fZ', 'now'));

-- Credentials deliberately live in the application's own SQLite database.
-- They are separated from config_json so normal source reads never expose
-- secret values to the webview or plugin catalog APIs.
CREATE TABLE IF NOT EXISTS plugin_credentials (
    plugin_id TEXT NOT NULL,
    field_key TEXT NOT NULL,
    secret_value TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    PRIMARY KEY (plugin_id, field_key)
);
