use rusqlite::Connection;

use crate::StorageError;

/// SQLite DDL for the local offline-first vault, sync outbox, sync state, and conflict history.
pub const SCHEMA_SQL: &str = r#"
CREATE TABLE IF NOT EXISTS snippets (
    id TEXT PRIMARY KEY NOT NULL,
    trigger_text TEXT NOT NULL,
    replacement_text TEXT NOT NULL,
    boundary TEXT NOT NULL,
    case_mode TEXT NOT NULL,
    folder TEXT NOT NULL DEFAULT '',
    tags_json TEXT NOT NULL DEFAULT '[]',
    app_exclusions_json TEXT NOT NULL DEFAULT '[]',
    platform_exclusions_json TEXT NOT NULL DEFAULT '[]',
    enabled INTEGER NOT NULL DEFAULT 1,
    hlc_wall_ms INTEGER NOT NULL,
    hlc_counter INTEGER NOT NULL,
    hlc_device_id TEXT NOT NULL,
    deleted INTEGER NOT NULL DEFAULT 0
);

CREATE INDEX IF NOT EXISTS idx_snippets_trigger
    ON snippets (trigger_text);

CREATE INDEX IF NOT EXISTS idx_snippets_active
    ON snippets (deleted, enabled);

CREATE TABLE IF NOT EXISTS account_meta (
    singleton_id INTEGER PRIMARY KEY CHECK (singleton_id = 1),
    payload_json TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS user_prefs (
    singleton_id INTEGER PRIMARY KEY CHECK (singleton_id = 1),
    payload_json TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS sync_outbox (
    seq INTEGER PRIMARY KEY AUTOINCREMENT,
    entry_json TEXT NOT NULL,
    created_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS sync_state (
    key TEXT PRIMARY KEY NOT NULL,
    value TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS conflict_history (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    snippet_id TEXT NOT NULL,
    trigger_text TEXT NOT NULL,
    winning_replacement TEXT NOT NULL,
    superseded_replacement TEXT NOT NULL,
    winning_hlc_json TEXT NOT NULL,
    superseded_hlc_json TEXT NOT NULL,
    detected_at_ms INTEGER NOT NULL
);
"#;

/// Initializes pragmas and tables on the given SQLite connection.
pub fn initialize_database(conn: &Connection, use_wal: bool) -> Result<(), StorageError> {
    if use_wal {
        conn.pragma_update(None, "journal_mode", "WAL")?;
    }
    conn.pragma_update(None, "synchronous", "NORMAL")?;
    conn.pragma_update(None, "foreign_keys", "ON")?;
    conn.execute_batch(SCHEMA_SQL)?;
    Ok(())
}
