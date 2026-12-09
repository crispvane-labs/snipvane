import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import test from "node:test";

import {
  DEFAULT_KDF_PARAMS,
  bytesToBase64,
  createCryptoProvider,
  createDefaultKdfParams,
  hashAccountSub,
} from "../src/crypto.js";
import {
  MANIFEST_FILE_NAME,
  createGoogleDriveSyncClient,
  createInMemoryDriveTransport,
} from "../src/drive-sync.js";
import { createTriggerAdapter } from "../src/engine-adapter.js";
import {
  ALLOWED_SCOPES,
  DRIVE_APPDATA_SCOPE,
  OPENID_SCOPE,
  buildTokenExchangeBody,
  buildWebPwaAuthUrl,
  extractSubjectFromIdToken,
  generatePkcePair,
  parseOAuthCallback,
  validateRequestedScopes,
} from "../src/oauth-pkce.js";
import { compareHlc, createMemoryVaultStore, nextHlc } from "../src/storage.js";

function makeTestWasmCryptoStub() {
  // Deterministic 24-byte-nonce prefixed test cipher implementing core/wasm export signatures
  // to exercise Drive E2EE orchestration in pure Node without compiling binary wasm artifacts.
  return {
    wasm_hash_account_sub(sub) {
      return createHash("sha256").update(sub, "utf8").digest("hex");
    },
    wasm_derive_key_argon2id(passphrase, salt, memKib, timeCost, parallelism) {
      assert.ok(passphrase.length > 0);
      assert.ok(salt.length >= 8);
      return new Uint8Array(
        createHash("sha256")
          .update(`argon2id|${memKib}|${timeCost}|${parallelism}|`)
          .update(passphrase, "utf8")
          .update(salt)
          .digest(),
      );
    },
    wasm_encrypt_xchacha20(key, nonce, plaintext) {
      assert.equal(key.length, 32);
      assert.equal(nonce.length, 24);
      const maskStream = createHash("sha256").update(key).update(nonce).digest();
      const out = new Uint8Array(24 + plaintext.length);
      out.set(nonce, 0);
      for (let i = 0; i < plaintext.length; i += 1) {
        out[24 + i] = plaintext[i] ^ maskStream[i % maskStream.length];
      }
      return out;
    },
    wasm_decrypt_xchacha20(key, encrypted) {
      assert.equal(key.length, 32);
      assert.ok(encrypted.length > 24);
      const nonce = encrypted.subarray(0, 24);
      const cipher = encrypted.subarray(24);
      const maskStream = createHash("sha256").update(key).update(nonce).digest();
      const plain = new Uint8Array(cipher.length);
      for (let i = 0; i < cipher.length; i += 1) {
        plain[i] = cipher[i] ^ maskStream[i % maskStream.length];
      }
      return plain;
    },
  };
}

test("OAuth PKCE enforces Non-Sensitive drive.appdata + openid scopes and CSRF state", async () => {
  const pkce = await generatePkcePair();
  assert.ok(pkce.codeVerifier.length >= 43 && pkce.codeVerifier.length <= 128);
  assert.equal(pkce.codeChallengeMethod, "S256");

  const expectedChallenge = createHash("sha256")
    .update(pkce.codeVerifier)
    .digest("base64url");
  assert.equal(pkce.codeChallenge, expectedChallenge);

  const authUrl = buildWebPwaAuthUrl({
    clientId: "test-web-client.apps.googleusercontent.com",
    redirectUri: "https://vault.example/index.html",
    codeChallenge: pkce.codeChallenge,
    state: pkce.state,
  });

  const parsed = new URL(authUrl);
  assert.equal(parsed.origin, "https://accounts.google.com");
  assert.equal(parsed.searchParams.get("response_type"), "code");
  assert.equal(parsed.searchParams.get("code_challenge_method"), "S256");
  assert.equal(parsed.searchParams.get("scope"), `${OPENID_SCOPE} ${DRIVE_APPDATA_SCOPE}`);
  assert.deepEqual(ALLOWED_SCOPES, [OPENID_SCOPE, DRIVE_APPDATA_SCOPE]);

  assert.throws(() =>
    validateRequestedScopes(["openid", "https://www.googleapis.com/auth/" + "drive"]),
  );
  assert.throws(() =>
    validateRequestedScopes(["openid", "https://www.googleapis.com/auth/" + "drive.readonly"]),
  );

  const okCallback = parseOAuthCallback(`?code=abc123&state=${pkce.state}`, pkce.state);
  assert.equal(okCallback.code, "abc123");

  assert.throws(() => parseOAuthCallback("?code=abc123&state=wrong-state", pkce.state));
  assert.throws(() => parseOAuthCallback("?error=access_denied", pkce.state));

  const body = buildTokenExchangeBody({
    clientId: "test-client",
    redirectUri: "https://vault.example/index.html",
    code: "abc123",
    codeVerifier: pkce.codeVerifier,
  });
  assert.equal(body.get("grant_type"), "authorization_code");
  assert.equal(body.get("code_verifier"), pkce.codeVerifier);
  assert.equal(body.get("client_secret"), null);

  const fakeJwtPayload = Buffer.from(JSON.stringify({ sub: "google-sub-999" })).toString("base64url");
  assert.equal(extractSubjectFromIdToken(`hdr.${fakeJwtPayload}.sig`), "google-sub-999");
});

test("TriggerEngine JS fallback enforces macros, cursor placement, case propagation, exclusions, and undo", () => {
  const adapter = createTriggerAdapter({ platform: "WebPwa" });
  adapter.loadSnippets([
    {
      id: "1",
      trigger: ";meet",
      replacement: "Notes {{date}} {{time}} ({{clipboard}}): $| done",
      boundary: "WordBoundary",
      case_mode: "Exact",
      enabled: true,
      deleted: false,
    },
    {
      id: "2",
      trigger: ";greet",
      replacement: "hello {{snippet:;who}}",
      boundary: "WordBoundary",
      case_mode: "PropagateCase",
      enabled: true,
      deleted: false,
    },
    {
      id: "3",
      trigger: ";who",
      replacement: "world",
      boundary: "Immediate",
      case_mode: "Exact",
      enabled: true,
      deleted: false,
    },
    {
      id: "4",
      trigger: ";pwa-blocked",
      replacement: "hidden",
      boundary: "Immediate",
      case_mode: "Exact",
      platform_exclusions: ["WebPwa"],
      enabled: true,
      deleted: false,
    },
    {
      id: "5",
      trigger: ";loop-a",
      replacement: "{{snippet:;loop-b}}",
      boundary: "Immediate",
      case_mode: "Exact",
      enabled: true,
      deleted: false,
    },
    {
      id: "6",
      trigger: ";loop-b",
      replacement: "{{snippet:;loop-a}}",
      boundary: "Immediate",
      case_mode: "Exact",
      enabled: true,
      deleted: false,
    },
  ]);

  // Platform exclusion blocks matching on WebPwa
  for (const ch of ";pwa-blocked") {
    assert.equal(adapter.processChar(ch, { dateStr: "2026-12-04", timeStr: "11:50" }), null);
  }
  adapter.resetContext();

  // Case propagation + nested macro expansion + Backspace undo
  for (const ch of ";Greet") {
    assert.equal(adapter.processChar(ch, { dateStr: "2026-12-04", timeStr: "11:50" }), null);
  }
  const greetHit = adapter.processChar(" ", { dateStr: "2026-12-04", timeStr: "11:50" });
  assert.ok(greetHit);
  assert.equal(greetHit.insert_text, "Hello world ");
  assert.equal(greetHit.delete_graphemes, 7);

  const undo = adapter.processBackspace();
  assert.deepEqual(undo, {
    delete_graphemes: 11,
    restore_text: ";Greet ",
  });

  // Cursor placement `$|` + date/time/clipboard macros
  for (const ch of ";meet") {
    adapter.processChar(ch, {
      dateStr: "2026-12-04",
      timeStr: "11:50",
      clipboardText: "Agenda",
    });
  }
  const meetHit = adapter.processChar(" ", {
    dateStr: "2026-12-04",
    timeStr: "11:50",
    clipboardText: "Agenda",
  });
  assert.ok(meetHit);
  assert.equal(meetHit.insert_text, "Notes 2026-12-04 11:50 (Agenda):  done ");
  assert.equal(meetHit.cursor_back_graphemes, 6); // " done" and the trailing delimiter

  // Secure field zeroes buffer and suppresses expansion
  adapter.setSecureField(true);
  for (const ch of ";who") {
    assert.equal(adapter.processChar(ch), null);
  }
  adapter.setSecureField(false);
  assert.equal(adapter.expandByTrigger(";who")?.text, "world");

  // Global app exclusion blocks matching cleanly
  adapter.setActiveApp("1password");
  assert.equal(adapter.expandByTrigger(";who")?.text, "world");
  adapter.setPreferences({
    undo_on_backspace: true,
    global_app_exclusions: ["1password"],
    delimiter_chars: " \t\n",
  });
  assert.equal(adapter.expandByTrigger(";who"), null);
  adapter.setActiveApp(null);

  // Nested recursion guard
  assert.throws(() => adapter.expandByTrigger(";loop-a"));
});

test("Crypto provider produces wire-compatible sub hash, AES-GCM local backup, and refuses weak Drive crypto without Wasm", async () => {
  const hash = await hashAccountSub("oidc-subject-identifier");
  assert.equal(hash.length, 64);
  assert.equal(
    hash,
    createHash("sha256").update("oidc-subject-identifier", "utf8").digest("hex"),
  );

  const kdf = createDefaultKdfParams();
  assert.equal(kdf.mem_cost_kib, DEFAULT_KDF_PARAMS.mem_cost_kib);
  assert.equal(kdf.time_cost, 3);
  assert.equal(kdf.parallelism, 1);

  const noWasmCrypto = createCryptoProvider(null);
  assert.equal(noWasmCrypto.hasWasmDriveE2ee, false);
  assert.throws(() => noWasmCrypto.deriveDriveKey("passphrase", kdf));
  assert.throws(() => noWasmCrypto.encryptDriveBytes(new Uint8Array(32), new Uint8Array([1, 2])));

  const backup = await noWasmCrypto.localEncryptJson("backup-secret-123", {
    snippets: [{ trigger: ";a", replacement: "Alpha" }],
  });
  assert.equal(backup.format, "txp-local-aesgcm-v1");
  const decrypted = await noWasmCrypto.localDecryptJson("backup-secret-123", backup);
  assert.equal(decrypted.snippets[0].replacement, "Alpha");
  await assert.rejects(() => noWasmCrypto.localDecryptJson("wrong-secret", backup));
});

test("Multi-device Drive appDataFolder sync resolves HLC conflicts, compacts snapshots, and wipes on account delete", async () => {
  const transport = createInMemoryDriveTransport();
  const wasmCrypto = createCryptoProvider(makeTestWasmCryptoStub());

  const storeA = createMemoryVaultStore();
  const storeB = createMemoryVaultStore();
  await storeA.init();
  await storeB.init();

  const syncA = createGoogleDriveSyncClient({
    store: storeA,
    transport,
    cryptoProvider: wasmCrypto,
    compactionThreshold: 2,
  });
  const syncB = createGoogleDriveSyncClient({
    store: storeB,
    transport,
    cryptoProvider: wasmCrypto,
    compactionThreshold: 2,
  });

  const devA = await storeA.getOrCreateDeviceId();
  const sharedId = "11111111-1111-4111-8111-111111111111";

  await storeA.upsertSnippet(
    {
      id: sharedId,
      trigger: ";sig",
      replacement: "Device A original",
      updated_at: nextHlc(null, 1000, devA),
    },
    { nowMs: 1000 },
  );

  // Device A bootstraps manifest + E2EE delta onto Drive appDataFolder
  const pass = "strong-e2ee-passphrase";
  const r1 = await syncA.syncOnce({
    accessToken: "tok-a",
    accountSub: "user-sub-001",
    passphrase: pass,
    nowMs: 1050,
  });
  assert.equal(r1.pushedDeltas, 1);

  // Verify stored manifest contains no raw sub & no plaintext replacement leaked in Drive files
  const cloudFiles = await transport.listAppDataFiles("tok-a");
  const manifestFile = cloudFiles.find((f) => f.name === MANIFEST_FILE_NAME);
  assert.ok(manifestFile);
  const downloadedManifest = await transport.downloadFile("tok-a", manifestFile.id);
  const manifestJson = JSON.parse(new TextDecoder().decode(downloadedManifest.bytes));
  assert.equal(manifestJson.e2ee_enabled, true);
  assert.equal(manifestJson.account_sub_hash, await hashAccountSub("user-sub-001"));
  assert.ok(bytesToBase64(new Uint8Array(16)).length > 0);

  for (const f of cloudFiles.filter((item) => item.name.endsWith(".enc"))) {
    const dl = await transport.downloadFile("tok-a", f.id);
    const asText = new TextDecoder().decode(dl.bytes);
    assert.equal(asText.includes("Device A original"), false);
  }

  // Device B joins and pulls Device A's snippet
  const r2 = await syncB.syncOnce({
    accessToken: "tok-b",
    accountSub: "user-sub-001",
    passphrase: pass,
    nowMs: 1100,
  });
  assert.equal(r2.pulledDeltas, 1);
  assert.equal((await storeB.getSnippet(sharedId)).replacement, "Device A original");

  // Concurrent offline edits: Device A edits at t=2000, Device B edits at t=2500 -> B wins LWW
  const devB = await storeB.getOrCreateDeviceId();
  await storeA.upsertSnippet(
    {
      id: sharedId,
      trigger: ";sig",
      replacement: "Device A concurrent edit",
      updated_at: { wall_ms: 2000, counter: 0, device_id: devA },
    },
    { nowMs: 2000 },
  );
  await storeB.upsertSnippet(
    {
      id: sharedId,
      trigger: ";sig",
      replacement: "Device B newer edit",
      updated_at: { wall_ms: 2500, counter: 0, device_id: devB },
    },
    { nowMs: 2500 },
  );
  assert.equal(compareHlc({ wall_ms: 2000, counter: 0, device_id: devA }, { wall_ms: 2500, counter: 0, device_id: devB }), -1);

  await syncB.syncOnce({
    accessToken: "tok-b",
    accountSub: "user-sub-001",
    passphrase: pass,
    nowMs: 2600,
  });
  const mergeReport = await syncA.syncOnce({
    accessToken: "tok-a",
    accountSub: "user-sub-001",
    passphrase: pass,
    nowMs: 2700,
  });

  // Compaction threshold=2 triggers after 3rd delta pushes
  assert.equal(mergeReport.compacted, true);
  assert.equal(mergeReport.syncEpoch, 2);
  assert.equal((await storeA.getSnippet(sharedId)).replacement, "Device B newer edit");

  const conflicts = await storeA.listConflicts();
  assert.equal(conflicts.length, 1);
  assert.equal(conflicts[0].superseded_replacement, "Device A concurrent edit");

  // Restore superseded conflict -> stamps newer HLC and converges on Device B
  await storeA.restoreConflict(0, 3000);
  await syncA.syncOnce({
    accessToken: "tok-a",
    accountSub: "user-sub-001",
    passphrase: pass,
    nowMs: 3050,
  });
  await syncB.syncOnce({
    accessToken: "tok-b",
    accountSub: "user-sub-001",
    passphrase: pass,
    nowMs: 3100,
  });
  assert.equal((await storeB.getSnippet(sharedId)).replacement, "Device A concurrent edit");

  // Wrong-account sync must be blocked cleanly
  await assert.rejects(() =>
    syncB.syncOnce({
      accessToken: "tok-other",
      accountSub: "different-google-account",
      passphrase: pass,
      nowMs: 3200,
    }),
  );

  // Full 1-click Account & Synced Data wipe deletes Drive appDataFolder & local store
  let revoked = null;
  await syncA.deleteAccountAndCloudData({
    accessToken: "tok-a",
    revokeFn: async (tok) => {
      revoked = tok;
    },
  });
  assert.equal(revoked, "tok-a");
  assert.equal((await transport.listAppDataFiles("tok-a")).length, 0);
  assert.equal((await storeA.listSnippets({ includeDeleted: true })).length, 0);
});
