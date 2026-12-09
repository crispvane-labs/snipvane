use argon2::{Algorithm, Argon2, Params, Version};
use chacha20poly1305::aead::{Aead, KeyInit};
use chacha20poly1305::{XChaCha20Poly1305, XNonce};
use serde::Serialize;
use sha2::{Digest, Sha256};
use text_expander_engine::{
    HlcTimestamp, MacroContext, PlatformKind, Snippet, TriggerEngine, UserPreferences,
    MAX_MACRO_DEPTH,
};
use text_expander_storage::CompactIndex;
use wasm_bindgen::prelude::*;
use zeroize::Zeroize;

const XCHACHA_NONCE_LEN: usize = 24;

/// Highest accepted Argon2id costs, as in `core/sync`.
const MAX_MEM_COST_KIB: u32 = 1024 * 1024;
const MAX_TIME_COST: u32 = 64;
const MAX_PARALLELISM: u32 = 16;

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct WasmExpansion {
    pub snippet_id: String,
    pub trigger: String,
    pub delete_graphemes: usize,
    pub insert_text: String,
    pub cursor_back_graphemes: usize,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct WasmUndoAction {
    pub delete_graphemes: usize,
    pub restore_text: String,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct WasmExpandedPreview {
    pub text: String,
    pub cursor_back_graphemes: usize,
}

/// WebAssembly trigger-matching wrapper targeting ChromeOS (`chrome.input.ime`) and
/// Googlebook Chrome Manifest V3 extensions (`wasm32-unknown-unknown`).
#[wasm_bindgen]
pub struct WasmTriggerEngine {
    engine: TriggerEngine,
}

impl WasmTriggerEngine {
    /// Pure-Rust constructor reusable in native host tests.
    pub fn new_inner(platform_name: &str) -> Self {
        let mut engine = TriggerEngine::new(UserPreferences::default());
        engine.set_active_platform(PlatformKind::from_str_lossy(platform_name));
        Self { engine }
    }

    pub fn load_snippets_json_inner(&mut self, snippets_json: &str) -> Result<(), String> {
        let snippets: Vec<Snippet> = serde_json::from_str(snippets_json)
            .map_err(|e| format!("invalid snippets JSON: {e}"))?;
        self.engine.load_snippets(snippets);
        Ok(())
    }

    pub fn load_compact_index_bytes_inner(&mut self, blob: &[u8]) -> Result<u32, String> {
        let index =
            CompactIndex::decode(blob).map_err(|e| format!("invalid TXPX compact index: {e}"))?;
        let entries = index.entries();
        let count = u32::try_from(entries.len()).unwrap_or(u32::MAX);
        let snippets: Vec<Snippet> = entries
            .iter()
            .map(|entry| Snippet {
                id: entry.id,
                trigger: entry.trigger.clone(),
                replacement: entry.replacement.clone(),
                boundary: entry.boundary,
                case_mode: entry.case_mode,
                folder: String::new(),
                tags: Vec::new(),
                app_exclusions: entry.app_exclusions.clone(),
                platform_exclusions: Vec::new(),
                enabled: true,
                updated_at: HlcTimestamp::new(0, 0, "wasm"),
                deleted: false,
            })
            .collect();
        self.engine.load_snippets(snippets);
        Ok(count)
    }

    pub fn process_char_json_inner(
        &mut self,
        ch: &str,
        now_ms: u64,
        date_str: &str,
        time_str: &str,
        clipboard_text: Option<String>,
    ) -> Result<Option<String>, String> {
        let ctx = MacroContext {
            date_str: date_str.to_string(),
            time_str: time_str.to_string(),
            clipboard_text,
            max_depth: MAX_MACRO_DEPTH,
        };
        let action = self
            .engine
            .process_key(ch, now_ms, &ctx)
            .map_err(|e| e.to_string())?;
        match action {
            Some(exp) => {
                let payload = WasmExpansion {
                    snippet_id: exp.snippet_id.to_string(),
                    trigger: exp.trigger,
                    delete_graphemes: exp.delete_graphemes,
                    insert_text: exp.insert_text,
                    cursor_back_graphemes: exp.cursor_back_graphemes,
                };
                let json = serde_json::to_string(&payload)
                    .map_err(|e| format!("failed to serialize expansion: {e}"))?;
                Ok(Some(json))
            }
            None => Ok(None),
        }
    }

    pub fn process_backspace_json_inner(&mut self) -> Option<String> {
        self.engine.process_backspace().and_then(|undo| {
            serde_json::to_string(&WasmUndoAction {
                delete_graphemes: undo.delete_graphemes,
                restore_text: undo.restore_text,
            })
            .ok()
        })
    }

    pub fn expand_by_trigger_json_inner(
        &self,
        trigger: &str,
        date_str: &str,
        time_str: &str,
        clipboard_text: Option<String>,
    ) -> Result<Option<String>, String> {
        let ctx = MacroContext {
            date_str: date_str.to_string(),
            time_str: time_str.to_string(),
            clipboard_text,
            max_depth: MAX_MACRO_DEPTH,
        };
        let expanded = self
            .engine
            .expand_by_trigger(trigger, &ctx)
            .map_err(|e| e.to_string())?;
        match expanded {
            Some(out) => {
                let payload = WasmExpandedPreview {
                    text: out.text,
                    cursor_back_graphemes: out.cursor_back_graphemes,
                };
                let json = serde_json::to_string(&payload)
                    .map_err(|e| format!("failed to serialize preview: {e}"))?;
                Ok(Some(json))
            }
            None => Ok(None),
        }
    }

    pub fn encode_compact_index_for_platform_inner(
        &self,
        snippets_json: &str,
        platform_name: &str,
    ) -> Result<Vec<u8>, String> {
        let snippets: Vec<Snippet> = serde_json::from_str(snippets_json)
            .map_err(|e| format!("invalid snippets JSON: {e}"))?;
        let platform = PlatformKind::from_str_lossy(platform_name);
        CompactIndex::encode_for_platform(&snippets, platform)
            .map_err(|e| format!("failed to encode compact index: {e}"))
    }
}

#[wasm_bindgen]
impl WasmTriggerEngine {
    #[wasm_bindgen(constructor)]
    pub fn new(platform_name: &str) -> Self {
        Self::new_inner(platform_name)
    }

    pub fn load_snippets_json(&mut self, snippets_json: &str) -> Result<(), JsValue> {
        self.load_snippets_json_inner(snippets_json)
            .map_err(|msg| JsValue::from_str(&msg))
    }

    pub fn load_compact_index_bytes(&mut self, blob: &[u8]) -> Result<u32, JsValue> {
        self.load_compact_index_bytes_inner(blob)
            .map_err(|msg| JsValue::from_str(&msg))
    }

    pub fn set_paused(&mut self, paused: bool) {
        self.engine.set_paused(paused);
    }

    pub fn set_secure_field(&mut self, secure: bool) {
        self.engine.set_secure_field(secure);
    }

    pub fn set_active_app(&mut self, app_id: Option<String>) {
        self.engine.set_active_app(app_id);
    }

    pub fn set_active_platform(&mut self, platform_name: &str) {
        self.engine
            .set_active_platform(PlatformKind::from_str_lossy(platform_name));
    }

    pub fn reset_context(&mut self) {
        self.engine.reset_context();
    }

    pub fn process_char_json(
        &mut self,
        ch: &str,
        now_ms: f64,
        date_str: &str,
        time_str: &str,
        clipboard_text: Option<String>,
    ) -> Result<Option<String>, JsValue> {
        let ts = if now_ms.is_finite() && now_ms >= 0.0 {
            now_ms as u64
        } else {
            0
        };
        self.process_char_json_inner(ch, ts, date_str, time_str, clipboard_text)
            .map_err(|msg| JsValue::from_str(&msg))
    }

    pub fn process_backspace_json(&mut self) -> Option<String> {
        self.process_backspace_json_inner()
    }

    pub fn expand_by_trigger_json(
        &self,
        trigger: &str,
        date_str: &str,
        time_str: &str,
        clipboard_text: Option<String>,
    ) -> Result<Option<String>, JsValue> {
        self.expand_by_trigger_json_inner(trigger, date_str, time_str, clipboard_text)
            .map_err(|msg| JsValue::from_str(&msg))
    }

    pub fn encode_compact_index_for_platform(
        &self,
        snippets_json: &str,
        platform_name: &str,
    ) -> Result<Vec<u8>, JsValue> {
        self.encode_compact_index_for_platform_inner(snippets_json, platform_name)
            .map_err(|msg| JsValue::from_str(&msg))
    }
}

/// Computes a lowercase SHA-256 hex digest of an OpenID `sub` identifier
/// so cloud manifests avoid storing raw user IDs or email addresses.
#[wasm_bindgen]
pub fn wasm_hash_account_sub(sub: &str) -> String {
    let digest = Sha256::digest(sub.as_bytes());
    let mut hex = String::with_capacity(digest.len() * 2);
    for byte in digest {
        use std::fmt::Write as _;
        let _ = write!(&mut hex, "{byte:02x}");
    }
    hex
}

pub fn wasm_derive_key_argon2id_inner(
    passphrase: &str,
    salt: &[u8],
    mem_cost_kib: u32,
    time_cost: u32,
    parallelism: u32,
) -> Result<Vec<u8>, String> {
    if passphrase.is_empty() {
        return Err("sync passphrase must not be empty".to_string());
    }
    if salt.len() < 8 {
        return Err("KDF salt must be at least 8 bytes".to_string());
    }
    if mem_cost_kib > MAX_MEM_COST_KIB || time_cost > MAX_TIME_COST || parallelism > MAX_PARALLELISM
    {
        return Err("the Argon2id costs in the sync manifest are unreasonably high".to_string());
    }

    let params = Params::new(mem_cost_kib, time_cost, parallelism, Some(32))
        .map_err(|e| format!("invalid Argon2id params: {e}"))?;
    let argon2 = Argon2::new(Algorithm::Argon2id, Version::V0x13, params);

    let mut out = [0u8; 32];
    argon2
        .hash_password_into(passphrase.as_bytes(), salt, &mut out)
        .map_err(|e| format!("Argon2id derivation failed: {e}"))?;
    let key = out.to_vec();
    out.zeroize();
    Ok(key)
}

/// Derives a 256-bit E2EE sync key using Argon2id (`V0x13`), wire-compatible with `core/sync`.
#[wasm_bindgen]
pub fn wasm_derive_key_argon2id(
    passphrase: &str,
    salt: &[u8],
    mem_cost_kib: u32,
    time_cost: u32,
    parallelism: u32,
) -> Result<Vec<u8>, JsValue> {
    wasm_derive_key_argon2id_inner(passphrase, salt, mem_cost_kib, time_cost, parallelism)
        .map_err(|msg| JsValue::from_str(&msg))
}

pub fn wasm_encrypt_xchacha20_inner(
    key: &[u8],
    nonce: &[u8],
    plaintext: &[u8],
) -> Result<Vec<u8>, String> {
    if key.len() != 32 {
        return Err("encryption key must be 32 bytes".to_string());
    }
    if nonce.len() != XCHACHA_NONCE_LEN {
        return Err("XChaCha20 nonce must be 24 bytes".to_string());
    }

    let mut key_buf = [0u8; 32];
    key_buf.copy_from_slice(key);
    let cipher = XChaCha20Poly1305::new_from_slice(&key_buf);
    key_buf.zeroize();
    let cipher = cipher.map_err(|_| "invalid encryption key length".to_string())?;

    let xnonce = XNonce::from_slice(nonce);
    let ciphertext = cipher
        .encrypt(xnonce, plaintext)
        .map_err(|_| "XChaCha20-Poly1305 encryption failed".to_string())?;

    let mut out = Vec::with_capacity(XCHACHA_NONCE_LEN + ciphertext.len());
    out.extend_from_slice(nonce);
    out.extend_from_slice(&ciphertext);
    Ok(out)
}

/// Encrypts `plaintext` into `24-byte XNonce || XChaCha20-Poly1305 ciphertext`, matching `core/sync`.
#[wasm_bindgen]
pub fn wasm_encrypt_xchacha20(
    key: &[u8],
    nonce: &[u8],
    plaintext: &[u8],
) -> Result<Vec<u8>, JsValue> {
    wasm_encrypt_xchacha20_inner(key, nonce, plaintext).map_err(|msg| JsValue::from_str(&msg))
}

pub fn wasm_decrypt_xchacha20_inner(key: &[u8], encrypted: &[u8]) -> Result<Vec<u8>, String> {
    if key.len() != 32 {
        return Err("decryption key must be 32 bytes".to_string());
    }
    if encrypted.len() <= XCHACHA_NONCE_LEN {
        return Err("encrypted payload shorter than nonce header".to_string());
    }

    let (nonce_bytes, ciphertext) = encrypted.split_at(XCHACHA_NONCE_LEN);
    let mut key_buf = [0u8; 32];
    key_buf.copy_from_slice(key);
    let cipher = XChaCha20Poly1305::new_from_slice(&key_buf);
    key_buf.zeroize();
    let cipher = cipher.map_err(|_| "invalid decryption key length".to_string())?;

    let xnonce = XNonce::from_slice(nonce_bytes);
    cipher
        .decrypt(xnonce, ciphertext)
        .map_err(|_| "decryption failed (wrong key or tampered data)".to_string())
}

/// Decrypts a `24-byte XNonce || XChaCha20-Poly1305 ciphertext` payload produced by `core/sync` or Wasm.
#[wasm_bindgen]
pub fn wasm_decrypt_xchacha20(key: &[u8], encrypted: &[u8]) -> Result<Vec<u8>, JsValue> {
    wasm_decrypt_xchacha20_inner(key, encrypted).map_err(|msg| JsValue::from_str(&msg))
}

#[cfg(test)]
mod tests {
    use super::*;
    use text_expander_engine::{HlcTimestamp, PlatformKind, Snippet, TriggerBoundary};

    #[test]
    fn wasm_engine_loads_json_and_respects_chromeos_platform_exclusions() {
        let mut chromeos_s = Snippet::new(";cb", "ChromeOS Phrase", HlcTimestamp::new(10, 0, "cb"));
        chromeos_s.boundary = TriggerBoundary::Immediate;

        let mut excluded_s = Snippet::new(";skip", "Skipped", HlcTimestamp::new(10, 0, "cb"));
        excluded_s.boundary = TriggerBoundary::Immediate;
        excluded_s.platform_exclusions = vec![PlatformKind::ChromeOs];

        let json = serde_json::to_string(&vec![chromeos_s, excluded_s]).unwrap();

        let mut engine = WasmTriggerEngine::new_inner("chromeos");
        engine.load_snippets_json_inner(&json).unwrap();

        for ch in [";", "s", "k", "i", "p"] {
            assert!(engine
                .process_char_json_inner(ch, 10, "", "", None)
                .unwrap()
                .is_none());
        }

        engine
            .process_char_json_inner(";", 20, "", "", None)
            .unwrap();
        engine
            .process_char_json_inner("c", 21, "", "", None)
            .unwrap();
        let out = engine
            .process_char_json_inner("b", 22, "", "", None)
            .unwrap()
            .expect("expected ChromeOS expansion JSON");
        assert!(out.contains("ChromeOS Phrase"));
    }

    #[test]
    fn wasm_engine_loads_compact_index_and_blocks_secure_fields() {
        let mut s = Snippet::new(";gb", "Googlebook OK", HlcTimestamp::new(10, 0, "gb"));
        s.boundary = TriggerBoundary::Immediate;
        let blob = CompactIndex::encode_for_platform(&[s], PlatformKind::GoogleBook).unwrap();

        let mut engine = WasmTriggerEngine::new_inner("googlebook");
        assert_eq!(engine.load_compact_index_bytes_inner(&blob).unwrap(), 1);

        engine.engine.set_secure_field(true);
        for ch in [";", "g", "b"] {
            assert!(engine
                .process_char_json_inner(ch, 1, "", "", None)
                .unwrap()
                .is_none());
        }

        engine.engine.set_secure_field(false);
        engine
            .process_char_json_inner(";", 10, "", "", None)
            .unwrap();
        engine
            .process_char_json_inner("g", 11, "", "", None)
            .unwrap();
        let out = engine
            .process_char_json_inner("b", 12, "", "", None)
            .unwrap()
            .expect("expected expansion after leaving secure field");
        assert!(out.contains("Googlebook OK"));
    }

    #[test]
    fn wasm_web_extension_and_pwa_picker_and_compact_export() {
        let mut s_all = Snippet::new(";date", "Today: {{date}}", HlcTimestamp::new(10, 0, "pwa"));
        s_all.boundary = TriggerBoundary::WordBoundary;

        let mut s_no_ext =
            Snippet::new(";desktop", "Desktop only", HlcTimestamp::new(10, 0, "pwa"));
        s_no_ext.platform_exclusions = vec![PlatformKind::WebExtension];

        let json = serde_json::to_string(&vec![s_all, s_no_ext]).unwrap();

        let mut ext_engine = WasmTriggerEngine::new_inner("firefox");
        ext_engine.load_snippets_json_inner(&json).unwrap();
        assert!(ext_engine
            .expand_by_trigger_json_inner(";desktop", "2026-12-04", "", None)
            .unwrap()
            .is_none());

        let mut pwa_engine = WasmTriggerEngine::new_inner("pwa");
        pwa_engine.load_snippets_json_inner(&json).unwrap();
        let preview = pwa_engine
            .expand_by_trigger_json_inner(";date", "2026-12-04", "", None)
            .unwrap()
            .expect("expected PWA snippet expansion");
        assert!(preview.contains("Today: 2026-12-04"));

        let blob = pwa_engine
            .encode_compact_index_for_platform_inner(&json, "webextension")
            .unwrap();
        let decoded = CompactIndex::decode(&blob).unwrap();
        assert_eq!(decoded.entries().len(), 1);
        assert_eq!(decoded.entries()[0].trigger, ";date");
    }

    #[test]
    fn wasm_engine_treats_an_emoji_made_of_several_parts_as_one_key() {
        let mut s = Snippet::new("👋🏽", "Hello", HlcTimestamp::new(10, 0, "web"));
        s.boundary = TriggerBoundary::Immediate;
        let mut engine = WasmTriggerEngine::new_inner("pwa");
        engine
            .load_snippets_json_inner(&serde_json::to_string(&[s]).unwrap())
            .unwrap();
        let expansion = engine
            .process_char_json_inner("👋🏽", 1, "", "", None)
            .unwrap()
            .expect("the whole emoji completes the trigger");
        assert!(expansion.contains("Hello"));
    }

    #[test]
    fn wasm_key_derivation_refuses_costs_that_would_hang_the_page() {
        let salt = b"0123456789abcdef";
        assert!(wasm_derive_key_argon2id_inner("passphrase", salt, 64, 5_000, 1).is_err());
        assert!(wasm_derive_key_argon2id_inner("passphrase", salt, 4_096, 1, 500).is_err());
    }

    #[test]
    fn wasm_e2ee_argon2id_xchacha20_roundtrip_and_sub_hash() {
        let h1 = wasm_hash_account_sub("oidc-subject-identifier");
        let h2 = wasm_hash_account_sub("oidc-subject-identifier");
        assert_eq!(h1, h2);
        assert_eq!(h1.len(), 64);
        assert!(h1
            .chars()
            .all(|c| c.is_ascii_hexdigit() && !c.is_ascii_uppercase()));

        let salt = b"0123456789abcdef";
        assert!(wasm_derive_key_argon2id_inner("", salt, 1024, 1, 1).is_err());
        assert!(wasm_derive_key_argon2id_inner("passphrase", b"short", 1024, 1, 1).is_err());

        let mut key = wasm_derive_key_argon2id_inner("correct-passphrase", salt, 1024, 1, 1)
            .expect("Argon2id key derivation");
        assert_eq!(key.len(), 32);

        let nonce = [7u8; XCHACHA_NONCE_LEN];
        let plaintext = br#"{"trigger":";hi","replacement":"Hello"}"#;
        let encrypted =
            wasm_encrypt_xchacha20_inner(&key, &nonce, plaintext).expect("XChaCha20 encryption");
        assert!(encrypted.len() > XCHACHA_NONCE_LEN);
        assert_eq!(&encrypted[..XCHACHA_NONCE_LEN], &nonce);

        let decrypted =
            wasm_decrypt_xchacha20_inner(&key, &encrypted).expect("XChaCha20 decryption");
        assert_eq!(decrypted, plaintext);

        let wrong_key = [9u8; 32];
        assert!(wasm_decrypt_xchacha20_inner(&wrong_key, &encrypted).is_err());
        assert!(wasm_decrypt_xchacha20_inner(&key, &nonce).is_err());
        assert!(wasm_encrypt_xchacha20_inner(&[0u8; 16], &nonce, plaintext).is_err());
        assert!(wasm_encrypt_xchacha20_inner(&key, &[0u8; 12], plaintext).is_err());

        key.zeroize();
    }
}
