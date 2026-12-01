-- A synced favorite may arrive before its image is present on this device.
-- Keep the intent (including tombstones) independently of the local asset row.
ALTER TABLE favorites RENAME TO favorites_with_assets;
CREATE TABLE favorites (
    asset_id TEXT PRIMARY KEY,
    updated_at TEXT NOT NULL,
    deleted_at TEXT
);
INSERT INTO favorites SELECT asset_id, updated_at, deleted_at FROM favorites_with_assets;
DROP TABLE favorites_with_assets;

INSERT INTO schema_version (version, applied_at)
VALUES (7, strftime('%Y-%m-%dT%H:%M:%fZ', 'now'));
