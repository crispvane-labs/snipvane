export const XCHACHA_NONCE_LEN = 24;
export const DEFAULT_KDF_PARAMS = Object.freeze({
  mem_cost_kib: 65536,
  time_cost: 3,
  parallelism: 1,
});

function getCrypto() {
  if (!globalThis.crypto || !globalThis.crypto.subtle || !globalThis.crypto.getRandomValues) {
    throw new Error("WebCrypto API is unavailable in this environment");
  }
  return globalThis.crypto;
}

/**
 * Encodes bytes as standard base64 matching Rust `base64::engine::general_purpose::STANDARD`.
 * @param {Uint8Array} bytes
 * @returns {string}
 */
export function bytesToBase64(bytes) {
  if (typeof btoa === "function") {
    let binary = "";
    const chunkSize = 0x8000;
    for (let i = 0; i < bytes.length; i += chunkSize) {
      const slice = bytes.subarray(i, i + chunkSize);
      binary += String.fromCharCode(...slice);
    }
    return btoa(binary);
  }
  return Buffer.from(bytes).toString("base64");
}

/**
 * Decodes a standard base64 string into `Uint8Array`.
 * @param {string} b64
 * @returns {Uint8Array}
 */
export function base64ToBytes(b64) {
  if (typeof atob === "function") {
    const raw = atob(b64);
    const out = new Uint8Array(raw.length);
    for (let i = 0; i < raw.length; i += 1) {
      out[i] = raw.charCodeAt(i);
    }
    return out;
  }
  return new Uint8Array(Buffer.from(b64, "base64"));
}

/**
 * Converts bytes to a lowercase hexadecimal string.
 * @param {Uint8Array} bytes
 * @returns {string}
 */
export function bytesToHex(bytes) {
  let out = "";
  for (let i = 0; i < bytes.length; i += 1) {
    out += bytes[i].toString(16).padStart(2, "0");
  }
  return out;
}

/**
 * Zeroizes a typed byte buffer in place when holding key material in memory.
 * @param {Uint8Array | null | undefined} buf
 */
export function zeroizeBytes(buf) {
  if (buf instanceof Uint8Array) {
    buf.fill(0);
  }
}

/**
 * Computes lowercase SHA-256 hex digest of an OpenID `sub` identifier, matching `core/sync`
 * and `core/wasm::wasm_hash_account_sub`.
 * @param {string} sub
 * @param {object | null} wasmModule
 * @returns {Promise<string>}
 */
export async function hashAccountSub(sub, wasmModule = null) {
  if (typeof sub !== "string" || !sub.length) {
    throw new Error("Account subject identifier must be a non-empty string");
  }
  if (wasmModule && typeof wasmModule.wasm_hash_account_sub === "function") {
    return wasmModule.wasm_hash_account_sub(sub);
  }
  const cryptoApi = getCrypto();
  const digest = new Uint8Array(
    await cryptoApi.subtle.digest("SHA-256", new TextEncoder().encode(sub)),
  );
  return bytesToHex(digest);
}

/**
 * Creates standard Argon2id KDF parameters matching `KdfParams::generate_default()` in `core/sync`.
 */
export function createDefaultKdfParams() {
  const cryptoApi = getCrypto();
  const salt = new Uint8Array(16);
  cryptoApi.getRandomValues(salt);
  return {
    salt_b64: bytesToBase64(salt),
    mem_cost_kib: DEFAULT_KDF_PARAMS.mem_cost_kib,
    time_cost: DEFAULT_KDF_PARAMS.time_cost,
    parallelism: DEFAULT_KDF_PARAMS.parallelism,
  };
}

/**
 * Creates the PWA crypto provider.
 *
 * Google Drive E2EE strictly requires the compiled Rust Wasm module (`wasm_derive_key_argon2id`,
 * `wasm_encrypt_xchacha20`, `wasm_decrypt_xchacha20`) so encrypted batches remain 100%
 * wire-compatible with native Android, iOS, macOS, Windows, Linux, and ChromeOS clients.
 * Native WebCrypto PBKDF2 + AES-GCM is provided exclusively for local offline backups.
 */
export function createCryptoProvider(wasmModule = null) {
  const hasWasmDriveE2ee = Boolean(
    wasmModule &&
      typeof wasmModule.wasm_derive_key_argon2id === "function" &&
      typeof wasmModule.wasm_encrypt_xchacha20 === "function" &&
      typeof wasmModule.wasm_decrypt_xchacha20 === "function",
  );

  function requireWasmDriveE2ee() {
    if (!hasWasmDriveE2ee) {
      throw new Error(
        "Rust Wasm E2EE module (text-expander-wasm) is required for wire-compatible Argon2id + XChaCha20-Poly1305 Drive sync",
      );
    }
  }

  return {
    hasWasmDriveE2ee,
    mode: hasWasmDriveE2ee ? "wasm-xchacha20" : "local-only-aesgcm",

    async hashSub(sub) {
      return hashAccountSub(sub, wasmModule);
    },

    deriveDriveKey(passphrase, kdfParams) {
      requireWasmDriveE2ee();
      if (!passphrase || typeof passphrase !== "string") {
        throw new Error("Sync passphrase must not be empty");
      }
      if (!kdfParams || !kdfParams.salt_b64) {
        throw new Error("Missing KDF parameters in manifest");
      }
      const salt = base64ToBytes(kdfParams.salt_b64);
      const memKib = Number(kdfParams.mem_cost_kib || DEFAULT_KDF_PARAMS.mem_cost_kib);
      const timeCost = Number(kdfParams.time_cost || DEFAULT_KDF_PARAMS.time_cost);
      const parallelism = Number(kdfParams.parallelism || DEFAULT_KDF_PARAMS.parallelism);
      return new Uint8Array(
        wasmModule.wasm_derive_key_argon2id(passphrase, salt, memKib, timeCost, parallelism),
      );
    },

    encryptDriveBytes(keyBytes, plaintextBytes) {
      requireWasmDriveE2ee();
      if (!(keyBytes instanceof Uint8Array) || keyBytes.length !== 32) {
        throw new Error("Drive encryption key must be 32 bytes");
      }
      const cryptoApi = getCrypto();
      const nonce = new Uint8Array(XCHACHA_NONCE_LEN);
      cryptoApi.getRandomValues(nonce);
      const plain = plaintextBytes instanceof Uint8Array ? plaintextBytes : new Uint8Array(plaintextBytes);
      return new Uint8Array(wasmModule.wasm_encrypt_xchacha20(keyBytes, nonce, plain));
    },

    decryptDriveBytes(keyBytes, encryptedBytes) {
      requireWasmDriveE2ee();
      if (!(keyBytes instanceof Uint8Array) || keyBytes.length !== 32) {
        throw new Error("Drive decryption key must be 32 bytes");
      }
      const cipher =
        encryptedBytes instanceof Uint8Array ? encryptedBytes : new Uint8Array(encryptedBytes);
      return new Uint8Array(wasmModule.wasm_decrypt_xchacha20(keyBytes, cipher));
    },

    encryptDriveJson(keyBytes, obj) {
      const encoded = new TextEncoder().encode(JSON.stringify(obj));
      return this.encryptDriveBytes(keyBytes, encoded);
    },

    decryptDriveJson(keyBytes, encryptedBytes) {
      const plaintext = this.decryptDriveBytes(keyBytes, encryptedBytes);
      return JSON.parse(new TextDecoder().decode(plaintext));
    },

    /**
     * Encrypts an offline local vault export with WebCrypto PBKDF2 + AES-GCM-256.
     */
    async localEncryptJson(passphrase, obj) {
      if (!passphrase || typeof passphrase !== "string") {
        throw new Error("Backup passphrase must not be empty");
      }
      const cryptoApi = getCrypto();
      const salt = new Uint8Array(16);
      const iv = new Uint8Array(12);
      cryptoApi.getRandomValues(salt);
      cryptoApi.getRandomValues(iv);

      const keyMaterial = await cryptoApi.subtle.importKey(
        "raw",
        new TextEncoder().encode(passphrase),
        "PBKDF2",
        false,
        ["deriveKey"],
      );
      const aesKey = await cryptoApi.subtle.deriveKey(
        { name: "PBKDF2", salt, iterations: 310000, hash: "SHA-256" },
        keyMaterial,
        { name: "AES-GCM", length: 256 },
        false,
        ["encrypt"],
      );

      const plaintext = new TextEncoder().encode(JSON.stringify(obj));
      const ciphertext = new Uint8Array(
        await cryptoApi.subtle.encrypt({ name: "AES-GCM", iv }, aesKey, plaintext),
      );

      return {
        format: "txp-local-aesgcm-v1",
        kdf: "PBKDF2-SHA256",
        iterations: 310000,
        salt_b64: bytesToBase64(salt),
        iv_b64: bytesToBase64(iv),
        ciphertext_b64: bytesToBase64(ciphertext),
      };
    },

    /**
     * Decrypts a `txp-local-aesgcm-v1` offline backup envelope.
     */
    async localDecryptJson(passphrase, envelope) {
      if (!passphrase || typeof passphrase !== "string") {
        throw new Error("Backup passphrase must not be empty");
      }
      if (!envelope || envelope.format !== "txp-local-aesgcm-v1") {
        throw new Error("Unsupported local backup envelope format");
      }
      const cryptoApi = getCrypto();
      const salt = base64ToBytes(envelope.salt_b64);
      const iv = base64ToBytes(envelope.iv_b64);
      const ciphertext = base64ToBytes(envelope.ciphertext_b64);

      const keyMaterial = await cryptoApi.subtle.importKey(
        "raw",
        new TextEncoder().encode(passphrase),
        "PBKDF2",
        false,
        ["deriveKey"],
      );
      const aesKey = await cryptoApi.subtle.deriveKey(
        {
          name: "PBKDF2",
          salt,
          iterations: Number(envelope.iterations || 310000),
          hash: "SHA-256",
        },
        keyMaterial,
        { name: "AES-GCM", length: 256 },
        false,
        ["decrypt"],
      );

      const plaintext = new Uint8Array(
        await cryptoApi.subtle.decrypt({ name: "AES-GCM", iv }, aesKey, ciphertext),
      );
      return JSON.parse(new TextDecoder().decode(plaintext));
    },
  };
}
