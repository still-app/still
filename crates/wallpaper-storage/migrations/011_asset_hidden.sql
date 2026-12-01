ALTER TABLE assets ADD COLUMN hidden_at TEXT;
CREATE INDEX IF NOT EXISTS idx_assets_visible
    ON assets(updated_at DESC) WHERE deleted_at IS NULL AND hidden_at IS NULL;
INSERT OR IGNORE INTO schema_version (version, applied_at)
VALUES (11, strftime('%Y-%m-%dT%H:%M:%fZ', 'now'));
