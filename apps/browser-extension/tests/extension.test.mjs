import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

import { createBackgroundController } from "../src/background.js";
import { createMockBrowserApi } from "../src/browser-api.js";
import {
  PROTECTED_ECOSYSTEM_CONTAINER_SELECTOR,
  applyTextReplacement,
  isSensitiveEditableElement,
  isSupportedEditable,
} from "../src/content-logic.js";
import { createCryptoProvider, createDefaultKdfParams, hashAccountSub } from "../src/crypto.js";
import { createExtensionDriveSyncClient, createInMemoryDriveTransport } from "../src/drive-sync.js";
import { createExtensionEngine } from "../src/engine.js";
import {
  DRIVE_APPDATA_SCOPE,
  OPENID_SCOPE,
  buildTokenExchangeBody,
  buildWebExtensionAuthUrl,
  extractSubjectFromIdToken,
  generatePkcePair,
  parseOAuthCallback,
  validateExtensionRedirectUri,
  validateRequestedScopes,
} from "../src/oauth-flow.js";
import { createExtensionVaultStore } from "../src/vault-store.js";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const EXT_ROOT = path.resolve(__dirname, "..");

function makeTestWasmCryptoStub() {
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
      const stream = createHash("sha256").update(key).update(nonce).digest();
      const out = new Uint8Array(24 + plaintext.length);
      out.set(nonce, 0);
      for (let i = 0; i < plaintext.length; i += 1) {
        out[24 + i] = plaintext[i] ^ stream[i % stream.length];
      }
      return out;
    },
    wasm_decrypt_xchacha20(key, encrypted) {
      assert.equal(key.length, 32);
      assert.ok(encrypted.length > 24);
      const nonce = encrypted.subarray(0, 24);
      const cipher = encrypted.subarray(24);
      const stream = createHash("sha256").update(key).update(nonce).digest();
      const out = new Uint8Array(cipher.length);
      for (let i = 0; i < cipher.length; i += 1) {
        out[i] = cipher[i] ^ stream[i % stream.length];
      }
      return out;
    },
  };
}

test("MV3 manifest.json and PNG icons satisfy Chrome Web Store policy and metadata hygiene", () => {
  const manifestRaw = fs.readFileSync(path.join(EXT_ROOT, "manifest.json"), "utf8");
  const manifest = JSON.parse(manifestRaw);

  assert.equal(manifest.manifest_version, 3);
  assert.equal("author" in manifest, false);
  assert.equal(manifest.incognito, "split");
  assert.ok(manifest.description.length > 0 && manifest.description.length <= 132);
  assert.deepEqual(manifest.permissions, ["storage", "identity", "activeTab", "scripting"]);
  assert.equal(manifest.optional_host_permissions.includes("<all_urls>"), false);
  assert.ok(manifest.content_security_policy.extension_pages.includes("'wasm-unsafe-eval'"));
  assert.equal(manifest.browser_specific_settings.gecko.id.includes("@"), false);
  assert.equal("web_accessible_resources" in manifest, false);

  const expectedIcons = [
    ["16", 16],
    ["48", 48],
    ["128", 128],
  ];
  const pngSig = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
  const forbiddenChunks = new Set(["tEXt", "iTXt", "zTXt", "eXIf"]);

  for (const [key, expectedDim] of expectedIcons) {
    const iconBytes = fs.readFileSync(path.join(EXT_ROOT, manifest.icons[key]));
    assert.ok(iconBytes.subarray(0, 8).equals(pngSig));
    let pos = 8;
    let ihdrChecked = false;
    while (pos + 8 <= iconBytes.length) {
      const length = iconBytes.readUInt32BE(pos);
      const chunkType = iconBytes.subarray(pos + 4, pos + 8).toString("ascii");
      assert.equal(forbiddenChunks.has(chunkType), false, `Unexpected metadata chunk ${chunkType}`);
      if (chunkType === "IHDR") {
        const width = iconBytes.readUInt32BE(pos + 8);
        const height = iconBytes.readUInt32BE(pos + 12);
        assert.equal(width, expectedDim);
        assert.equal(height, expectedDim);
        ihdrChecked = true;
      }
      pos += 12 + length;
      if (chunkType === "IEND") {
        break;
      }
    }
    assert.equal(ihdrChecked, true);
  }
});

test("Extension HTML pages enforce zero inline scripts and pass verify_ohos_and_wasm checks", () => {
  for (const htmlName of ["popup.html", "options.html"]) {
    const html = fs.readFileSync(path.join(EXT_ROOT, htmlName), "utf8");
    assert.equal(html.includes("https://"), false, `${htmlName} must not contain https:// literals`);
    assert.equal(/\bonclick=/i.test(html), false);
    assert.equal(/<script\b(?![^>]*\bsrc=)[^>]*>/i.test(html), false);
  }
});

test("OAuth flow validates extension redirect URIs, S256 PKCE, Non-Sensitive scopes, and CSRF", async () => {
  assert.ok(validateExtensionRedirectUri("https://abcdef.chromiumapp.org/oauth2"));
  assert.ok(validateExtensionRedirectUri("https://ffext.extensions.allizom.org/oauth2"));
  assert.ok(validateExtensionRedirectUri("safari-web-ext://callback"));

  assert.throws(() => validateExtensionRedirectUri("http://localhost/cb"));
  assert.throws(() => validateExtensionRedirectUri("https://untrusted.example/cb"));
  assert.throws(() => validateExtensionRedirectUri("https://.chromiumapp.org/cb"));

  const pkce = await generatePkcePair();
  const url = buildWebExtensionAuthUrl({
    clientId: "ext-client.apps.googleusercontent.com",
    redirectUri: "https://abcdef.chromiumapp.org/oauth2",
    codeChallenge: pkce.codeChallenge,
    state: pkce.state,
  });
  const parsed = new URL(url);
  assert.equal(parsed.searchParams.get("scope"), `${OPENID_SCOPE} ${DRIVE_APPDATA_SCOPE}`);
  assert.throws(() =>
    validateRequestedScopes(["openid", "https://www.googleapis.com/auth/" + "drive"]),
  );

  const cb = parseOAuthCallback(`https://abcdef.chromiumapp.org/oauth2?code=c99&state=${pkce.state}`, pkce.state);
  assert.equal(cb.code, "c99");
  assert.throws(() => parseOAuthCallback("https://abcdef.chromiumapp.org/oauth2?code=c99&state=bad", pkce.state));

  const body = buildTokenExchangeBody({
    clientId: "ext-client",
    redirectUri: "https://abcdef.chromiumapp.org/oauth2",
    code: "c99",
    codeVerifier: pkce.codeVerifier,
  });
  assert.equal(body.get("client_secret"), null);
  assert.equal(body.get("code_verifier"), pkce.codeVerifier);

  const fakeJwt = Buffer.from(JSON.stringify({ sub: "sub-ext-77" })).toString("base64url");
  assert.equal(extractSubjectFromIdToken(`a.${fakeJwt}.b`), "sub-ext-77");
});

test("Content script security filters suppress password, OTP, card, and nested iframe inputs", () => {
  assert.equal(isSensitiveEditableElement({ tagName: "INPUT", type: "password" }), true);
  assert.equal(
    isSensitiveEditableElement({ tagName: "INPUT", type: "text", autocomplete: "one-time-code" }),
    true,
  );
  assert.equal(
    isSensitiveEditableElement({ tagName: "INPUT", type: "text", autocomplete: "cc-number" }),
    true,
  );
  assert.equal(
    isSensitiveEditableElement({ tagName: "INPUT", type: "text", name: "otp_code" }),
    true,
  );
  assert.equal(
    isSensitiveEditableElement({ tagName: "INPUT", type: "text", placeholder: "Enter Secret PIN" }),
    true,
  );
  assert.equal(
    isSensitiveEditableElement({ tagName: "INPUT", type: "text", name: "gemini_api_key" }),
    true,
  );
  assert.equal(
    isSensitiveEditableElement({ tagName: "INPUT", type: "text", id: "oauth_client_secret" }),
    true,
  );
  assert.equal(
    isSensitiveEditableElement({ tagName: "INPUT", type: "text", ariaLabel: "Australian TFN" }),
    true,
  );
  assert.equal(
    isSupportedEditable({
      tagName: "DIV",
      isContentEditable: true,
      isTopFrame: true,
      insideProtectedContainer: true,
    }),
    false,
  );
  assert.ok(PROTECTED_ECOSYSTEM_CONTAINER_SELECTOR.includes("adsbygoogle"));
  assert.ok(PROTECTED_ECOSYSTEM_CONTAINER_SELECTOR.includes("google_ads_"));
  assert.ok(PROTECTED_ECOSYSTEM_CONTAINER_SELECTOR.includes("ytd-ad-slot-renderer"));

  const contentScriptSrc = fs.readFileSync(path.join(EXT_ROOT, "src", "content-script.js"), "utf8");
  assert.equal(contentScriptSrc.includes("fetch("), false);
  assert.equal(contentScriptSrc.includes("XMLHttpRequest"), false);
  assert.equal(contentScriptSrc.includes(".submit("), false);
  assert.equal(contentScriptSrc.includes(".click("), false);

  assert.equal(
    isSupportedEditable({ tagName: "TEXTAREA", isTopFrame: false }),
    false,
  );
  assert.equal(
    isSupportedEditable({ tagName: "TEXTAREA", isTopFrame: true, readOnly: true }),
    false,
  );
  assert.equal(
    isSupportedEditable({ tagName: "TEXTAREA", isTopFrame: true }),
    true,
  );

  const input = "👋;hi ";
  const replaced = applyTextReplacement(input, input.length, 4, "Hello  world ", 7);
  assert.equal(replaced.value, "👋Hello  world ");
  assert.equal(replaced.caretPos, "👋Hello ".length);
});

test("Extension engine respects WebExtension exclusions, hostname exclusions, macros, and undo", () => {
  const engine = createExtensionEngine({ platform: "WebExtension" });
  engine.loadSnippets([
    {
      id: "s1",
      trigger: ";hi",
      replacement: "Hello {{date}} {{snippet:;tail}}",
      boundary: "WordBoundary",
      case_mode: "PropagateCase",
      app_exclusions: ["bank.example"],
      enabled: true,
      deleted: false,
    },
    {
      id: "s2",
      trigger: ";tail",
      replacement: "team!",
      boundary: "Immediate",
      case_mode: "Exact",
      enabled: true,
      deleted: false,
    },
    {
      id: "s3",
      trigger: ";noext",
      replacement: "blocked",
      boundary: "Immediate",
      platform_exclusions: ["WebExtension"],
      enabled: true,
      deleted: false,
    },
  ]);

  assert.equal(engine.expandByTrigger(";noext"), null);

  engine.setActiveApp("bank.example");
  assert.equal(engine.processChar(";", { dateStr: "2026-12-04" }), null);
  engine.setActiveApp("docs.example");

  for (const ch of ";Hi") {
    engine.processChar(ch, { dateStr: "2026-12-04" });
  }
  const hit = engine.processChar(" ", { dateStr: "2026-12-04" });
  assert.ok(hit);
  assert.equal(hit.insert_text, "Hello 2026-12-04 team! ");

  const undo = engine.processBackspace();
  assert.deepEqual(undo, { delete_graphemes: 22, restore_text: ";Hi " });
});

test("Delimiter expands only after whitespace/start and does not re-fire mid-phrase", () => {
  const engine = createExtensionEngine({ platform: "WebExtension" });
  engine.loadSnippets([
    {
      id: "d1",
      trigger: "jj",
      replacement: "Alex Citizen",
      boundary: "Delimiter",
      case_mode: "Exact",
      enabled: true,
      deleted: false,
    },
  ]);

  engine.processChar("j");
  const first = engine.processChar("j");
  assert.ok(first);
  assert.equal(first.insert_text, "Alex Citizen");

  // Back-to-back without whitespace must not re-trigger.
  engine.processChar("j");
  assert.equal(engine.processChar("j"), null);

  engine.resetContext();
  for (const ch of "hello.jj") {
    assert.equal(engine.processChar(ch), null);
  }

  engine.resetContext();
  for (const ch of "https://jj") {
    assert.equal(engine.processChar(ch), null);
  }

  engine.resetContext();
  for (const ch of "Hi ") {
    assert.equal(engine.processChar(ch), null);
  }
  engine.processChar("j");
  assert.equal(engine.processChar("j")?.insert_text, "Alex Citizen");
});

test("Extension Drive sync refuses weak crypto without Wasm and handles 2-device sync + wipe", async () => {
  const kdf = createDefaultKdfParams();
  const weak = createCryptoProvider(null);
  assert.throws(() => weak.deriveDriveKey("pass", kdf));

  const apiA = createMockBrowserApi();
  const apiB = createMockBrowserApi();
  const storeA = createExtensionVaultStore(apiA);
  const storeB = createExtensionVaultStore(apiB);
  const transport = createInMemoryDriveTransport();
  const wasmCrypto = createCryptoProvider(makeTestWasmCryptoStub());

  const syncA = createExtensionDriveSyncClient({
    store: storeA,
    transport,
    cryptoProvider: wasmCrypto,
    compactionThreshold: 2,
  });
  const syncB = createExtensionDriveSyncClient({
    store: storeB,
    transport,
    cryptoProvider: wasmCrypto,
    compactionThreshold: 2,
  });

  const devA = await storeA.getOrCreateDeviceId();
  const devB = await storeB.getOrCreateDeviceId();
  const id = "22222222-2222-4222-8222-222222222222";

  await storeA.upsertSnippet(
    {
      id,
      trigger: ";ext",
      replacement: "Alpha",
      updated_at: { wall_ms: 1000, counter: 0, device_id: devA },
    },
    { nowMs: 1000 },
  );
  await syncA.syncOnce({ accessToken: "tA", accountSub: "ext-user-1", passphrase: "p1", nowMs: 1050 });
  await syncB.syncOnce({ accessToken: "tB", accountSub: "ext-user-1", passphrase: "p1", nowMs: 1100 });
  assert.equal((await storeB.getSnippet(id)).replacement, "Alpha");

  // Concurrent offline edits: A at 2000, B at 2600 -> B wins + 1 conflict recorded
  await storeA.upsertSnippet(
    {
      id,
      trigger: ";ext",
      replacement: "Edit A",
      updated_at: { wall_ms: 2000, counter: 0, device_id: devA },
    },
    { nowMs: 2000 },
  );
  await storeB.upsertSnippet(
    {
      id,
      trigger: ";ext",
      replacement: "Edit B",
      updated_at: { wall_ms: 2600, counter: 0, device_id: devB },
    },
    { nowMs: 2600 },
  );

  await syncB.syncOnce({ accessToken: "tB", accountSub: "ext-user-1", passphrase: "p1", nowMs: 2700 });
  const rMerge = await syncA.syncOnce({
    accessToken: "tA",
    accountSub: "ext-user-1",
    passphrase: "p1",
    nowMs: 2800,
  });
  assert.equal(rMerge.compacted, true);
  assert.equal(rMerge.syncEpoch, 2);
  assert.equal((await storeA.listConflicts()).length, 1);

  await storeA.restoreConflict(0, 3000);
  await syncA.syncOnce({ accessToken: "tA", accountSub: "ext-user-1", passphrase: "p1", nowMs: 3050 });
  await syncB.syncOnce({ accessToken: "tB", accountSub: "ext-user-1", passphrase: "p1", nowMs: 3100 });
  assert.equal((await storeB.getSnippet(id)).replacement, "Edit A");

  const expectedSubHash = await hashAccountSub("ext-user-1");
  assert.equal((await storeB.getSyncMeta()).account_sub_hash, expectedSubHash);

  await syncA.deleteAccountAndCloudData({ accessToken: "tA", revokeFn: async () => true });
  assert.equal((await transport.listAppDataFiles("tA")).length, 0);
  assert.equal((await storeA.listSnippets({ includeDeleted: true })).length, 0);
});

test("Background controller survives MV3 service-worker cold restarts and dynamically manages scripts", async () => {
  const sharedLocal = new Map();
  const sharedSession = new Map();
  const grantedOrigins = new Set(["https://notes.example/*"]);
  const api = createMockBrowserApi({
    localMap: sharedLocal,
    sessionMap: sharedSession,
    grantedOrigins,
  });

  const controller1 = createBackgroundController({ api, wasmModule: null });
  await controller1.ensureReady();
  const syncedOrigins = await controller1.syncContentScripts();
  assert.deepEqual(syncedOrigins, ["https://notes.example/*"]);
  assert.equal(api._registeredScripts.size, 1);

  await controller1.handleMessage({
    type: "UPSERT_SNIPPET",
    snippet: {
      trigger: ";brb",
      replacement: "Be right back",
      boundary: "WordBoundary",
      case_mode: "Exact",
    },
  });

  // Simulate MV3 worker termination and fresh cold start reading persistent storage maps
  const apiAfterRestart = createMockBrowserApi({
    localMap: sharedLocal,
    sessionMap: sharedSession,
    grantedOrigins,
  });
  const controller2 = createBackgroundController({ api: apiAfterRestart, wasmModule: null });

  const state = await controller2.handleMessage({ type: "GET_STATE" });
  assert.ok(state.snippets.some((s) => s.trigger === ";brb"));

  await controller2.handleMessage({ type: "PROCESS_CHAR", ch: ";", hostname: "notes.example" });
  await controller2.handleMessage({ type: "PROCESS_CHAR", ch: "b", hostname: "notes.example" });
  await controller2.handleMessage({ type: "PROCESS_CHAR", ch: "r", hostname: "notes.example" });
  await controller2.handleMessage({ type: "PROCESS_CHAR", ch: "b", hostname: "notes.example" });
  const match = await controller2.handleMessage({
    type: "PROCESS_CHAR",
    ch: " ",
    hostname: "notes.example",
  });
  assert.equal(match.action.insert_text, "Be right back ");

  await apiAfterRestart.permissions.remove({ origins: ["https://notes.example/*"] });
  const afterRevoke = await controller2.handleMessage({ type: "SYNC_CONTENT_SCRIPTS" });
  assert.deepEqual(afterRevoke.matches, []);
  assert.equal(apiAfterRestart._registeredScripts.size, 0);

  await controller2.handleMessage({ type: "DELETE_ACCOUNT_AND_DATA" });
  assert.equal(sharedLocal.size, 0);
  assert.equal(sharedSession.size, 0);
});
