//! The vault holds everything the user has saved, so its files must be private and must not outlive a wipe.

use std::path::{Path, PathBuf};

use text_expander_engine::{HlcTimestamp, Snippet};
use text_expander_storage::{SqliteVaultStore, VaultStore};

struct TemporaryFolder(PathBuf);

impl TemporaryFolder {
    fn new() -> Self {
        let path = std::env::temp_dir().join(format!("vault-files-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir(&path).unwrap();
        Self(path)
    }

    fn files(&self) -> Vec<PathBuf> {
        let entries = std::fs::read_dir(&self.0).unwrap();
        entries.map(|entry| entry.unwrap().path()).collect()
    }
}

impl Drop for TemporaryFolder {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn store_with_one_snippet(path: &Path) -> SqliteVaultStore {
    let mut store = SqliteVaultStore::open(path).unwrap();
    let snippet = Snippet::new(
        ";private",
        "A-TEXT-THAT-MUST-NOT-REMAIN",
        HlcTimestamp::new(1, 0, "a"),
    );
    store.upsert_snippet(&snippet, true).unwrap();
    store
}

#[test]
fn wiped_text_does_not_stay_in_the_files() {
    let folder = TemporaryFolder::new();
    let mut store = store_with_one_snippet(&folder.0.join("vault.sqlite"));
    store.wipe_all_local_data().unwrap();

    for file in folder.files() {
        let bytes = std::fs::read(&file).unwrap();
        let text = String::from_utf8_lossy(&bytes);
        assert!(
            !text.contains("A-TEXT-THAT-MUST-NOT-REMAIN"),
            "{file:?} still contains the text"
        );
    }
    assert!(store.list_snippets(true).unwrap().is_empty());
}

#[cfg(unix)]
#[test]
fn other_users_of_the_computer_cannot_read_the_files() {
    use std::os::unix::fs::PermissionsExt;

    let folder = TemporaryFolder::new();
    let _store = store_with_one_snippet(&folder.0.join("vault.sqlite"));
    for file in folder.files() {
        let mode = std::fs::metadata(&file).unwrap().permissions().mode() & 0o777;
        assert_eq!(mode, 0o600, "{file:?} has mode {mode:o}");
    }
}
