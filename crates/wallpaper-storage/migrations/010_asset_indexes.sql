CREATE INDEX IF NOT EXISTS idx_assets_local_path
    ON assets(local_path) WHERE deleted_at IS NULL;
DROP INDEX IF EXISTS idx_assets_content_hash;
CREATE INDEX IF NOT EXISTS idx_assets_content_hash
    ON assets(content_hash) WHERE deleted_at IS NULL;

INSERT OR IGNORE INTO schema_version (version, applied_at)
VALUES (10, strftime('%Y-%m-%dT%H:%M:%fZ', 'now'));
