CREATE TABLE IF NOT EXISTS schema_version (
    version INTEGER PRIMARY KEY,
    applied_at TEXT NOT NULL
);

INSERT OR IGNORE INTO schema_version (version, applied_at)
VALUES (1, strftime('%Y-%m-%dT%H:%M:%fZ', 'now'));

CREATE TABLE IF NOT EXISTS assets (
    id TEXT PRIMARY KEY,
    content_hash TEXT,
    local_path TEXT,
    source_plugin_id TEXT,
    source_item_id TEXT,
    updated_at TEXT NOT NULL,
    deleted_at TEXT,
    json TEXT NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_assets_content_hash
    ON assets(content_hash) WHERE content_hash IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_assets_source
    ON assets(source_plugin_id, source_item_id);

CREATE TABLE IF NOT EXISTS favorites (
    asset_id TEXT PRIMARY KEY REFERENCES assets(id),
    updated_at TEXT NOT NULL,
    deleted_at TEXT
);

CREATE TABLE IF NOT EXISTS history_events (
    id TEXT PRIMARY KEY,
    asset_id TEXT NOT NULL REFERENCES assets(id),
    display_id TEXT,
    rule_id TEXT,
    applied_at TEXT NOT NULL,
    succeeded INTEGER NOT NULL,
    error_code TEXT
);
CREATE INDEX IF NOT EXISTS idx_history_applied_at ON history_events(applied_at DESC);
CREATE INDEX IF NOT EXISTS idx_history_rule_applied_at
    ON history_events(rule_id, applied_at DESC) WHERE rule_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS rotation_rules (
    id TEXT PRIMARY KEY,
    enabled INTEGER NOT NULL,
    priority INTEGER NOT NULL,
    updated_at TEXT NOT NULL,
    deleted_at TEXT,
    json TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS settings (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL,
    updated_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS plugin_installations (
    plugin_id TEXT PRIMARY KEY,
    version TEXT NOT NULL,
    enabled INTEGER NOT NULL,
    config_schema_version INTEGER NOT NULL,
    config_json TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    deleted_at TEXT
);

CREATE TABLE IF NOT EXISTS sync_changes (
    id TEXT PRIMARY KEY,
    entity_kind TEXT NOT NULL,
    entity_id TEXT NOT NULL,
    device_id TEXT NOT NULL,
    version INTEGER NOT NULL,
    changed_at TEXT NOT NULL,
    deleted INTEGER NOT NULL,
    payload_json TEXT NOT NULL,
    synced_at TEXT
);
CREATE INDEX IF NOT EXISTS idx_sync_pending ON sync_changes(synced_at, changed_at);
