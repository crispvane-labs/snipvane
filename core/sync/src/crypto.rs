use argon2::{Algorithm, Argon2, Params, Version};
use base64::{engine::general_purpose::STANDARD, Engine as _};
use chacha20poly1305::aead::{Aead, AeadCore, KeyInit, OsRng};
use chacha20poly1305::{XChaCha20Poly1305, XNonce};
use rand::RngCore;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use zeroize::{Zeroize, ZeroizeOnDrop};

use crate::SyncError;

/// Nonce byte length for XChaCha20-Poly1305 (192-bit extended nonce).
pub const XCHACHA_NONCE_LEN: usize = 24;

/// 256-bit client-side encryption key, automatically zeroized on drop.
#[derive(Clone, Zeroize, ZeroizeOnDrop)]
pub struct SyncKey(pub [u8; 32]);

impl SyncKey {
    /// Generates a fresh random 256-bit key using the OS CSPRNG.
    pub fn generate_random() -> Self {
        let mut bytes = [0u8; 32];
        rand::rngs::OsRng.fill_bytes(&mut bytes);
        Self(bytes)
    }
}

/// Argon2id parameters stored in `manifest.json` so all devices derive the identical `SyncKey`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct KdfParams {
    pub salt_b64: String,
    pub mem_cost_kib: u32,
    pub time_cost: u32,
    pub parallelism: u32,
}

impl KdfParams {
    /// Creates standard Argon2id parameters (64 MiB, 3 iterations, 1 lane) with a random 16-byte salt.
    pub fn generate_default() -> Self {
        let mut salt = [0u8; 16];
        rand::rngs::OsRng.fill_bytes(&mut salt);
        Self {
            salt_b64: STANDARD.encode(salt),
            mem_cost_kib: 64 * 1024,
            time_cost: 3,
            parallelism: 1,
        }
    }
}

/// Highest accepted Argon2id costs. The parameters come from `manifest.json`, which anyone with access to the Drive
/// folder can change, and excessive values would exhaust the device's memory or never finish.
const MAX_MEM_COST_KIB: u32 = 1024 * 1024;
const MAX_TIME_COST: u32 = 64;
const MAX_PARALLELISM: u32 = 16;

/// Derives a 256-bit `SyncKey` from a user passphrase using Argon2id.
pub fn derive_key_from_passphrase(passphrase: &str, kdf: &KdfParams) -> Result<SyncKey, SyncError> {
    if passphrase.is_empty() {
        return Err(SyncError::Crypto(
            "sync passphrase must not be empty".to_string(),
        ));
    }

    if kdf.mem_cost_kib > MAX_MEM_COST_KIB
        || kdf.time_cost > MAX_TIME_COST
        || kdf.parallelism > MAX_PARALLELISM
    {
        return Err(SyncError::Crypto(
            "the Argon2id costs in the sync manifest are unreasonably high".to_string(),
        ));
    }

    let salt_bytes = STANDARD
        .decode(&kdf.salt_b64)
        .map_err(|e| SyncError::Crypto(format!("invalid KDF salt base64: {e}")))?;

    let params = Params::new(kdf.mem_cost_kib, kdf.time_cost, kdf.parallelism, Some(32))
        .map_err(|e| SyncError::Crypto(format!("invalid Argon2id params: {e}")))?;
    let argon2 = Argon2::new(Algorithm::Argon2id, Version::V0x13, params);

    let mut out = [0u8; 32];
    argon2
        .hash_password_into(passphrase.as_bytes(), &salt_bytes, &mut out)
        .map_err(|e| SyncError::Crypto(format!("Argon2id derivation failed: {e}")))?;

    Ok(SyncKey(out))
}

/// Encrypts `plaintext` with a random 24-byte `XNonce` prefixed to the XChaCha20-Poly1305 ciphertext.
pub fn encrypt_payload(key: &SyncKey, plaintext: &[u8]) -> Result<Vec<u8>, SyncError> {
    let cipher = XChaCha20Poly1305::new_from_slice(&key.0)
        .map_err(|_| SyncError::Crypto("invalid encryption key length".to_string()))?;
    let nonce = XChaCha20Poly1305::generate_nonce(&mut OsRng);
    let ciphertext = cipher
        .encrypt(&nonce, plaintext)
        .map_err(|_| SyncError::Crypto("XChaCha20-Poly1305 encryption failed".to_string()))?;

    let mut out = Vec::with_capacity(XCHACHA_NONCE_LEN + ciphertext.len());
    out.extend_from_slice(nonce.as_slice());
    out.extend_from_slice(&ciphertext);
    Ok(out)
}

/// Decrypts a payload produced by `encrypt_payload`.
pub fn decrypt_payload(key: &SyncKey, encrypted: &[u8]) -> Result<Vec<u8>, SyncError> {
    if encrypted.len() <= XCHACHA_NONCE_LEN {
        return Err(SyncError::Crypto(
            "encrypted payload shorter than nonce header".to_string(),
        ));
    }

    let (nonce_bytes, ciphertext) = encrypted.split_at(XCHACHA_NONCE_LEN);
    let nonce = XNonce::from_slice(nonce_bytes);
    let cipher = XChaCha20Poly1305::new_from_slice(&key.0)
        .map_err(|_| SyncError::Crypto("invalid decryption key length".to_string()))?;

    cipher.decrypt(nonce, ciphertext).map_err(|_| {
        SyncError::Crypto("decryption failed (wrong key or tampered data)".to_string())
    })
}

/// Computes a lowercase SHA-256 hex digest of the Google OpenID `sub` identifier
/// so `manifest.json` avoids storing raw user IDs or email addresses.
pub fn hash_account_sub(sub: &str) -> String {
    let digest = Sha256::digest(sub.as_bytes());
    let mut hex = String::with_capacity(digest.len() * 2);
    for byte in digest {
        use std::fmt::Write as _;
        let _ = write!(&mut hex, "{byte:02x}");
    }
    hex
}
