//! What a host app sees through the facade, across restarts.

use std::sync::Arc;

use text_expander_engine::{HlcTimestamp, Snippet};
use text_expander_ffi::{
    FfiCaseMode, FfiExpansion, FfiSnippet, FfiTriggerBoundary, TextExpanderCore,
};
use text_expander_storage::{OutboxEntry, SqliteVaultStore, VaultStore};

struct VaultFile(std::path::PathBuf);

impl VaultFile {
    fn new() -> Self {
        let folder = std::env::temp_dir().join(format!("vault-session-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir(&folder).unwrap();
        Self(folder)
    }

    fn path(&self) -> String {
        self.0.join("vault.sqlite").to_str().unwrap().to_string()
    }

    fn launch_app(&self) -> Arc<TextExpanderCore> {
        TextExpanderCore::open_vault(self.path(), "this-device".to_string()).unwrap()
    }

    fn store(&self) -> SqliteVaultStore {
        SqliteVaultStore::open(self.path()).unwrap()
    }
}

impl Drop for VaultFile {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn snippet(id: Option<String>, trigger: &str, replacement: &str) -> FfiSnippet {
    FfiSnippet {
        id,
        trigger: trigger.to_string(),
        replacement: replacement.to_string(),
        boundary: FfiTriggerBoundary::Immediate,
        case_mode: FfiCaseMode::Exact,
        folder: String::new(),
        tags: vec![],
        app_exclusions: vec![],
        platform_exclusions: vec![],
        enabled: true,
        deleted: false,
    }
}

#[test]
fn a_later_edit_is_newer_even_if_the_clock_was_set_back() {
    let file = VaultFile::new();
    let id = file
        .launch_app()
        .upsert_snippet(snippet(None, ";a", "first"), 5_000)
        .unwrap();
    let first = file.store().list_snippets(true).unwrap().remove(0);

    file.launch_app()
        .upsert_snippet(snippet(Some(id), ";a", "second"), 1_000)
        .unwrap();
    let second = file.store().list_snippets(true).unwrap().remove(0);
    assert_eq!(second.replacement, "second");
    assert!(
        second.updated_at > first.updated_at,
        "{:?} is not newer than {:?}",
        second.updated_at,
        first.updated_at
    );
}

#[test]
fn an_edit_is_newer_than_the_version_it_changes() {
    let file = VaultFile::new();
    let mut from_other_device =
        Snippet::new(";a", "text", HlcTimestamp::new(9_000, 3, "a-fast-clock"));
    from_other_device.deleted = true;
    let received = from_other_device.updated_at.clone();
    file.store()
        .upsert_snippet(&from_other_device, false)
        .unwrap();

    let id = Some(from_other_device.id.to_string());
    file.launch_app()
        .upsert_snippet(snippet(id, ";a", "restored"), 1_000)
        .unwrap();
    let edited = file.store().list_snippets(true).unwrap().remove(0);
    assert!(edited.updated_at > received);
}

#[test]
fn changed_preferences_are_queued_for_upload() {
    let file = VaultFile::new();
    let app = file.launch_app();
    let mut preferences = app.get_preferences().unwrap();
    preferences.undo_on_backspace = false;
    app.update_preferences(preferences, 1_000).unwrap();

    let queued = file.store().list_outbox().unwrap();
    assert!(
        queued.iter().any(|row| matches!(
            &row.entry,
            OutboxEntry::UpdateAccountPrefs { prefs, .. } if !prefs.undo_on_backspace
        )),
        "queued: {queued:?}"
    );
}

fn type_key(app: &TextExpanderCore, key: &str) -> Option<FfiExpansion> {
    app.process_char(key.to_string(), 1, String::new(), String::new(), None)
        .unwrap()
}

#[test]
fn an_emoji_made_of_several_parts_is_one_key() {
    let app = TextExpanderCore::open_in_memory("device".to_string()).unwrap();
    app.upsert_snippet(snippet(None, "👋🏽", "Hello"), 1).unwrap();
    app.upsert_snippet(snippet(None, "👍", "Good"), 1).unwrap();
    assert_eq!(type_key(&app, "👋🏽").unwrap().insert_text, "Hello");
    assert!(
        type_key(&app, "👍🏽").is_none(),
        "this is a different emoji from the trigger"
    );
    assert_eq!(type_key(&app, "👍").unwrap().insert_text, "Good");
}
