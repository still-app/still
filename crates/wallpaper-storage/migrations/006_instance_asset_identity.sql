-- The same bytes may intentionally belong to several source instances, each
-- with its own portable save directory. Content hashes remain indexed for
-- lookup, but instance identity is represented by the asset ID/source_assets.
DROP INDEX IF EXISTS idx_assets_content_hash;
CREATE INDEX IF NOT EXISTS idx_assets_content_hash ON assets(content_hash);

INSERT OR IGNORE INTO schema_version (version, applied_at)
VALUES (6, strftime('%Y-%m-%dT%H:%M:%fZ', 'now'));
