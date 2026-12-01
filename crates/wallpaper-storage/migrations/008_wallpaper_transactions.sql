-- Local execution intent and acknowledgement. This is not a distributed
-- transaction with the OS; uncertain native outcomes require reconciliation.
CREATE TABLE wallpaper_transactions (
    operation_id TEXT PRIMARY KEY,
    state TEXT NOT NULL CHECK (state IN
        ('prepared', 'native_applied', 'committed', 'in_doubt', 'abandoned', 'failed')),
    intent_json TEXT NOT NULL,
    native_result_json TEXT,
    failure_result_json TEXT,
    history_ids_json TEXT NOT NULL,
    reason TEXT,
    recovered INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);
CREATE INDEX idx_wallpaper_transactions_pending
    ON wallpaper_transactions(state, created_at)
    WHERE state IN ('prepared', 'native_applied', 'in_doubt');

INSERT INTO schema_version (version, applied_at)
VALUES (8, strftime('%Y-%m-%dT%H:%M:%fZ', 'now'));
