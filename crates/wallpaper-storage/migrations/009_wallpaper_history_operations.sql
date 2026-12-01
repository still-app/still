-- Event identity remains in history_events; this relation only supplies the
-- operation context needed to read that single accounting ledger.
CREATE TABLE wallpaper_history_operations (
    event_id TEXT PRIMARY KEY,
    operation_id TEXT NOT NULL REFERENCES wallpaper_transactions(operation_id)
);
CREATE INDEX idx_wallpaper_history_operation
    ON wallpaper_history_operations(operation_id);

INSERT INTO wallpaper_history_operations (event_id, operation_id)
SELECT ids.value, journal.operation_id
FROM wallpaper_transactions AS journal, json_each(journal.history_ids_json) AS ids;

INSERT INTO schema_version (version, applied_at)
VALUES (9, strftime('%Y-%m-%dT%H:%M:%fZ', 'now'));
