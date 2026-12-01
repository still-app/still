# Wallpaper execution journal

SQLite cannot atomically commit a desktop change with the operating system.
The journal records what the host intended, what its native call acknowledged,
and what can subsequently be established. It never executes a wallpaper command.
The existing `WallpaperExecutionQueue` remains the only execution actor.

## Execution contract

1. Materialize and render **every** target before native work. Create one secure
   UUID `operation_id` for the complete intent, including a multi-screen batch.
2. `prepare` persists immutable final image paths, placements, target asset IDs,
   the authorized driver/configuration identity, and available before/expected
   snapshots. A failed prepare prevents native execution. Reusing an ID with a
   different intent fails.
3. Execute the prepared plan once. `mark_native_applied` persists the setter's
   successful acknowledgement and its original `applied_at`. It does not assert
   that another program has not subsequently changed the desktop.
4. `commit` writes all history rows and marks the journal committed in one SQLite
   transaction. Each target has a stable UUID derived from the operation ID and
   target identity. Scheduling reads this same history, so there is no separate
   counter commit. Repeating commit returns the existing result.

Journal writes use `synchronous=FULL` on their connection before entering the
SQLite transaction. Other connections retain their own synchronization setting.
The guarantee relies on the filesystem/storage honoring SQLite's synchronization
requests; it does not turn the OS wallpaper API into a SQLite participant.

An acknowledgement write or history commit failure after native success is a
persistence failure. It must not become a failed native call or trigger a second
native application. A committed operation stays committed when the user clears
history; retrying commit does not recreate that deliberately deleted history.

## Outcomes and restart recovery

| State | Meaning and permitted continuation |
| --- | --- |
| `prepared` | Durable intent; native outcome is not yet acknowledged. Observe before deciding anything. |
| `native_applied` | Durable setter acknowledgement, or sufficient exact recovery evidence. Commit history without repeating native work. |
| `committed` | Historical outcome committed atomically. No further native work belongs to this ID. |
| `in_doubt` | Native outcome cannot safely be established. Require explicit resolution; never automatically repeat or roll back. |
| `failed` | Native attempt failed and the host verified that the original state is unchanged or restored. Failed history is committed. |
| `abandoned` | Cancelled before native work, or an uncertain intent explicitly dismissed. This is not a successful application. |

At startup, list pending operations inside the same actor/profile session used
for normal wallpaper work. `reconcile` consumes an observation; it performs no OS
mutation. Changed driver/configuration identity or missing prepared files moves
a pending operation to `in_doubt`, including after a portable move or restore.

A `prepared` operation is promoted only with an exact observation matching its
stored expected state and every prepared target, with a known different before
state. Image-path agreement alone does not prove placement or appearance. A
target already present before execution does not prove that the native call ran.
Partial matches, missing snapshots, image-only queries and unavailable queries
therefore remain uncertain. Reconciliation never silently reopens an `in_doubt`
operation for automatic execution.

`resolve: confirmed_applied` records the user's explicit confirmation; it does
not fabricate an exact native snapshot. Its subsequent commit reuses the same
history IDs. `resolve: abandoned` dismisses uncertainty while retaining its
diagnostic record. This mechanism does not extend the existing short-lived Undo
window or authorize restoration with a different driver.

## Failures and cancellation

`record_failure` is for a native attempt that actually failed. Its failure history
and journal state are written in one SQLite transaction. Compensation is one of
`verified_unchanged`, `verified_restored` or `unverified`. A successful rollback
call alone is not proof of exact restoration. Unverified compensation keeps the
operation `in_doubt` and retains its failed history. Explicitly confirming it as
applied later updates that same event to success and keeps the original failure
diagnostic in the journal; it does not add a second scheduling event.

`abort_prepared` is only for an operation whose native work has definitely not
started. It records abandonment without inventing a failed or successful native
attempt. It cannot cancel an already acknowledged or uncertain operation.

## Public interface

The bridge operation is `wallpaper_transactions`. Commands are `prepare`,
`mark_native_applied`, `commit`, `record_failure`, `abort_prepared`, `reconcile`,
`resolve`, `get`, `list_pending`, `history` and `clear_history`. Definitions live in
[the bridge module](../crates/wallpaper-flutter-bridge/src/wallpaper_transactions.rs),
[the storage module](../crates/wallpaper-storage/src/journal.rs), and
[the Dart store](../apps/wallpaper-flutter/lib/services/wallpaper_transaction_store.dart).
The Dart store has no local writer, retry queue, or independent execution actor.
Its requests participate in the existing profile lease and maintenance drain.

Migration 008 adds the journal and its pending-state index. Migration 009 adds a
normalized event-to-operation relation, backfilled from the journal's stable
event IDs. New prepare writes that relation in the same transaction as intent.
`history` joins the existing history ledger to this relation and the journal;
it returns operation kind and target information without copying accounting
rows. Its limit defaults to 100 and accepts 1–100, ordered by application time
and event ID descending. Older unassociated history remains in the ledger for
future migration; this read model currently returns journal-backed events.
`clear_history` deletes the ledger rows while retaining journal state and
relations, so neither restart nor idempotent commit resurrects cleared entries.
Existing assets, preferences and rules remain intact. The database backup
includes journal and relations naturally; pending recovery evidence is retained.
Intent is bounded to 512 KiB, each native snapshot to 128 KiB, metadata to 16 KiB,
failure diagnostics to 32 KiB, and error codes to 1,000 characters. A plan has
1–64 uniquely identified targets, with existing absolute final image paths.

Storage tests cover migration/backup retention, independent-connection retries,
concurrent commits, atomic history failure injection, failed-result resolution,
strict recovery evidence and connection-local FULL synchronization. Native FFI
tests use shared profile tokens and abrupt child-process exit after prepare or
acknowledgement. Those journal tests deliberately make no OS wallpaper call;
actor/platform integration must separately verify actual desktop behavior.
