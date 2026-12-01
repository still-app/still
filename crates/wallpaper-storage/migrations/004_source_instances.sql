INSERT OR IGNORE INTO schema_version (version, applied_at)
VALUES (4, strftime('%Y-%m-%dT%H:%M:%fZ', 'now'));

-- A plugin package can back any number of independently named/configured
-- sources. Package lifecycle and source lifecycle are deliberately separate.
CREATE TABLE IF NOT EXISTS source_instances (
    id TEXT PRIMARY KEY,
    plugin_id TEXT NOT NULL,
    name TEXT NOT NULL,
    plugin_version TEXT NOT NULL,
    enabled INTEGER NOT NULL,
    use_proxy INTEGER NOT NULL DEFAULT 0,
    config_schema_version INTEGER NOT NULL,
    config_json TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    deleted_at TEXT
);
CREATE INDEX IF NOT EXISTS idx_source_instances_plugin
    ON source_instances(plugin_id, deleted_at, updated_at);

-- The second degree of freedom: one source instance can contain several
-- independent searches, feeds, collections, boards, or other definitions.
CREATE TABLE IF NOT EXISTS source_contents (
    id TEXT PRIMARY KEY,
    source_instance_id TEXT NOT NULL,
    name TEXT NOT NULL,
    enabled INTEGER NOT NULL,
    position INTEGER NOT NULL,
    config_json TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    deleted_at TEXT,
    FOREIGN KEY(source_instance_id) REFERENCES source_instances(id)
);
CREATE INDEX IF NOT EXISTS idx_source_contents_instance
    ON source_contents(source_instance_id, deleted_at, position, updated_at);

CREATE TABLE IF NOT EXISTS source_assets (
    source_instance_id TEXT NOT NULL,
    source_item_id TEXT NOT NULL,
    asset_id TEXT NOT NULL,
    PRIMARY KEY (source_instance_id, source_item_id),
    FOREIGN KEY(source_instance_id) REFERENCES source_instances(id),
    FOREIGN KEY(asset_id) REFERENCES assets(id)
);

-- Local-folder source instances reuse the core scanner but retain their own
-- folder membership instead of turning every folder into global state.
CREATE TABLE IF NOT EXISTS local_source_folders (
    source_instance_id TEXT NOT NULL,
    folder_id TEXT NOT NULL,
    position INTEGER NOT NULL,
    PRIMARY KEY (source_instance_id, folder_id),
    FOREIGN KEY(source_instance_id) REFERENCES source_instances(id),
    FOREIGN KEY(folder_id) REFERENCES library_folders(id)
);

-- Credentials are isolated per source instance. Expiry and refresh metadata
-- allow the host to renew authorization silently without system keychains.
CREATE TABLE IF NOT EXISTS source_credentials (
    source_instance_id TEXT NOT NULL,
    field_key TEXT NOT NULL,
    secret_value TEXT NOT NULL,
    expires_at TEXT,
    refresh_json TEXT,
    updated_at TEXT NOT NULL,
    PRIMARY KEY (source_instance_id, field_key),
    FOREIGN KEY(source_instance_id) REFERENCES source_instances(id)
);

-- Existing one-per-plugin state becomes one legacy-named instance. No data or
-- credential is moved outside the application database.
INSERT OR IGNORE INTO source_instances
    (id, plugin_id, name, plugin_version, enabled, use_proxy, config_schema_version,
     config_json, updated_at, deleted_at)
SELECT plugin_id, plugin_id, plugin_id, version, enabled, 0,
       config_schema_version, config_json, updated_at, deleted_at
FROM plugin_installations;

INSERT OR IGNORE INTO source_credentials
    (source_instance_id, field_key, secret_value, expires_at, refresh_json, updated_at)
SELECT plugin_id, field_key, secret_value, NULL, NULL, updated_at
FROM plugin_credentials;
