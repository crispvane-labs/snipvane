import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

import { createChromeOsBackgroundController } from "../src/background.js";
import {
  DRIVE_APPDATA_SCOPE,
  OPENID_SCOPE,
  buildChromeOsAuthUrl,
  buildTokenExchangeBody,
  extractSubjectFromIdToken,
  generatePkcePair,
  parseOAuthCallback,
  validateChromeOsRedirectUri,
  validateRequestedScopes,
} from "../src/chromeos-oauth.js";
import { createMockChromeImeApi } from "../src/ime-driver.js";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const CHROMEOS_ROOT = path.resolve(__dirname, "..");
const REPO_ROOT = path.resolve(CHROMEOS_ROOT, "..", "..");

function createMockChromeOsApi(mockImeApi) {
  const localMap = new Map();
  const sessionMap = new Map();
  const alarms = [];
  const imeListeners = {};
  const runtimeListeners = [];

  function makeStoreArea(map) {
    return {
      async get(keys) {
        const out = {};
        for (const k of Array.isArray(keys) ? keys : [keys]) {
          if (map.has(k)) {
            out[k] = structuredClone(map.get(k));
          }
        }
        return out;
      },
      async set(obj) {
        for (const [k, v] of Object.entries(obj || {})) {
          map.set(k, structuredClone(v));
        }
      },
      async remove(keys) {
        for (const k of Array.isArray(keys) ? keys : [keys]) {
          map.delete(k);
        }
      },
    };
  }

  return {
    imeListeners,
    createdAlarms: alarms,
    runtimeListeners,
    storage: {
      local: makeStoreArea(localMap),
      session: makeStoreArea(sessionMap),
    },
    input: {
      ime: {
        deleteSurroundingText: mockImeApi.deleteSurroundingText,
        commitText: mockImeApi.commitText,
        keyEventHandled: mockImeApi.keyEventHandled,
        onActivate: { addListener: (fn) => (imeListeners.onActivate = fn) },
        onDeactivated: { addListener: (fn) => (imeListeners.onDeactivated = fn) },
        onFocus: { addListener: (fn) => (imeListeners.onFocus = fn) },
        onBlur: { addListener: (fn) => (imeListeners.onBlur = fn) },
        onReset: { addListener: (fn) => (imeListeners.onReset = fn) },
        onKeyEvent: { addListener: (fn) => (imeListeners.onKeyEvent = fn) },
      },
    },
    alarms: {
      create: (name, info) => alarms.push({ name, info }),
      onAlarm: { addListener: () => {} },
    },
    identity: {
      getRedirectURL: (pathName) => `https://abcdefchromeosid.chromiumapp.org/${pathName}`,
      async launchWebAuthFlow({ url }) {
        const parsed = new URL(url);
        const state = parsed.searchParams.get("state");
        return `https://abcdefchromeosid.chromiumapp.org/oauth2?code=cros_code_1&state=${encodeURIComponent(state)}`;
      },
    },
    runtime: {
      onMessage: { addListener: (fn) => runtimeListeners.push(fn) },
    },
  };
}

test("ChromeOS MV3 manifest.json, input_components, PNG icons, and HTML policy pass", () => {
  const manifest = JSON.parse(fs.readFileSync(path.join(CHROMEOS_ROOT, "manifest.json"), "utf8"));
  assert.equal(manifest.manifest_version, 3);
  assert.equal("author" in manifest, false);
  assert.equal(manifest.incognito, "split");
  assert.ok(manifest.description.length <= 132);
  assert.deepEqual(manifest.permissions, ["input", "storage", "identity", "alarms"]);
  assert.equal(manifest.input_components.length, 1);
  assert.equal(manifest.input_components[0].type, "ime");
  assert.ok(manifest.content_security_policy.extension_pages.includes("'wasm-unsafe-eval'"));

  const pngSig = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
  const forbiddenChunks = new Set(["tEXt", "iTXt", "zTXt", "eXIf"]);
  for (const [key, dim] of [
    ["16", 16],
    ["48", 48],
    ["128", 128],
  ]) {
    const iconBytes = fs.readFileSync(path.join(CHROMEOS_ROOT, manifest.icons[key]));
    assert.ok(iconBytes.subarray(0, 8).equals(pngSig));
    let pos = 8;
    while (pos + 8 <= iconBytes.length) {
      const len = iconBytes.readUInt32BE(pos);
      const chunkType = iconBytes.subarray(pos + 4, pos + 8).toString("ascii");
      assert.equal(forbiddenChunks.has(chunkType), false);
      if (chunkType === "IHDR") {
        assert.equal(iconBytes.readUInt32BE(pos + 8), dim);
        assert.equal(iconBytes.readUInt32BE(pos + 12), dim);
      }
      pos += 12 + len;
      if (chunkType === "IEND") {
        break;
      }
    }
  }

  for (const htmlFile of ["popup.html", "options.html"]) {
    const raw = fs.readFileSync(path.join(CHROMEOS_ROOT, htmlFile), "utf8");
    assert.equal(raw.includes("https://"), false);
    assert.equal(/<script(?![^>]*src=)/i.test(raw), false);
  }
});

test("apps/chromeos ime-driver.js matches drivers/chromeos-ime/src/ime-driver.js byte-for-byte", () => {
  const canonical = fs.readFileSync(
    path.join(REPO_ROOT, "drivers", "chromeos-ime", "src", "ime-driver.js"),
    "utf8",
  );
  const bundled = fs.readFileSync(path.join(CHROMEOS_ROOT, "src", "ime-driver.js"), "utf8");
  assert.equal(bundled, canonical);
});

test("ChromeOS OAuth PKCE restricts redirect URIs to chromiumapp.org and Non-Sensitive scopes", async () => {
  assert.equal(
    validateChromeOsRedirectUri("https://ext123.chromiumapp.org/oauth2"),
    "https://ext123.chromiumapp.org/oauth2",
  );
  assert.throws(() => validateChromeOsRedirectUri("http://ext123.chromiumapp.org/oauth2"));
  assert.throws(() => validateChromeOsRedirectUri("https://evil.example/oauth2"));
  assert.deepEqual(validateRequestedScopes([OPENID_SCOPE, DRIVE_APPDATA_SCOPE]), [
    OPENID_SCOPE,
    DRIVE_APPDATA_SCOPE,
  ]);
  assert.throws(() =>
    validateRequestedScopes(["https://www.googleapis.com/auth/" + "drive.readonly"]),
  );

  const pkce = await generatePkcePair();
  const authUrl = new URL(
    buildChromeOsAuthUrl({
      clientId: "cros-client.apps.googleusercontent.com",
      redirectUri: "https://ext123.chromiumapp.org/oauth2",
      codeChallenge: pkce.codeChallenge,
      state: pkce.state,
    }),
  );
  assert.equal(authUrl.searchParams.get("code_challenge_method"), "S256");
  assert.throws(() =>
    parseOAuthCallback("https://ext123.chromiumapp.org/oauth2?code=abc&state=wrong", pkce.state),
  );

  const tokenForm = buildTokenExchangeBody({
    clientId: "cros-client",
    redirectUri: "https://ext123.chromiumapp.org/oauth2",
    code: "abc",
    codeVerifier: pkce.codeVerifier,
  });
  assert.equal(tokenForm.has("client_secret"), false);
  assert.equal(tokenForm.get("code_verifier"), pkce.codeVerifier);

  const payload = Buffer.from(JSON.stringify({ sub: "cros-user-1" }), "utf8").toString("base64url");
  assert.equal(extractSubjectFromIdToken(`h.${payload}.s`), "cros-user-1");
});

test("ChromeOS background controller handles IME lifecycle, Undo, OAuth session, and account wipe", async () => {
  const mockIme = createMockChromeImeApi();
  const api = createMockChromeOsApi(mockIme);
  const fetchCalls = [];
  const mockFetch = async (url, init) => {
    fetchCalls.push({ url, init });
    const jwtPayload = Buffer.from(JSON.stringify({ sub: "cros-sub-9" }), "utf8").toString(
      "base64url",
    );
    return {
      ok: true,
      status: 200,
      async json() {
        return { access_token: "cros_tok_1", id_token: `hdr.${jwtPayload}.sig` };
      },
      async text() {
        return "ok";
      },
    };
  };

  const controller = createChromeOsBackgroundController({ api, fetchImpl: mockFetch });
  controller.registerListeners();
  await controller.init();

  assert.equal(api.createdAlarms.length, 1);

  const saved = await controller.handleRpc({
    type: "upsertSnippet",
    snippet: {
      trigger: ";btw",
      replacement: "by the way",
      boundary: "WordBoundary",
      case_mode: "Exact",
    },
  });
  assert.ok(saved.id);

  const engineId = "text_expander_chromeos_ime";
  api.imeListeners.onActivate(engineId);
  await new Promise((r) => setTimeout(r, 10));
  api.imeListeners.onFocus({ contextID: 7, type: "text" });
  await new Promise((r) => setTimeout(r, 10));

  for (const ch of [";", "b", "t", "w", " "]) {
    const handled = api.imeListeners.onKeyEvent(engineId, {
      type: "keydown",
      key: ch,
      requestId: `k_${ch}`,
    });
    if (!handled) {
      mockIme.typeNativeChar(ch);
    }
  }
  assert.equal(mockIme.getText(), "by the way ");

  const undoHandled = api.imeListeners.onKeyEvent(engineId, {
    type: "keydown",
    key: "Backspace",
    requestId: "k_bs",
  });
  assert.equal(undoHandled, true);
  assert.equal(mockIme.getText(), ";btw ");

  // Password field suppresses typing immediately.
  mockIme.setText("");
  api.imeListeners.onFocus({ contextID: 8, type: "password", shouldDoLearning: false });
  await new Promise((r) => setTimeout(r, 10));
  for (const ch of [";", "b", "t", "w", " "]) {
    const handled = api.imeListeners.onKeyEvent(engineId, {
      type: "keydown",
      key: ch,
      requestId: `pw_${ch}`,
    });
    assert.equal(handled, false);
    mockIme.typeNativeChar(ch);
  }
  assert.equal(mockIme.getText(), ";btw ");

  // Pause & resume + expandByTrigger + export/import.
  await controller.handleRpc({ type: "setPaused", paused: true });
  let state = await controller.handleRpc({ type: "getState" });
  assert.equal(state.paused, true);
  await controller.handleRpc({ type: "setPaused", paused: false });
  api.imeListeners.onFocus({ contextID: 7, type: "text" });
  await new Promise((r) => setTimeout(r, 10));
  const picked = await controller.handleRpc({ type: "expandByTrigger", trigger: ";btw" });
  assert.equal(picked.text, "by the way");

  const exported = await controller.handleRpc({ type: "exportJson" });
  assert.equal(exported.snippets.length, 1);

  // OAuth sign-in, disconnect, and wipe.
  const signInRes = await controller.handleRpc({
    type: "startOAuthSignIn",
    clientId: "cros-client.apps.googleusercontent.com",
  });
  assert.equal(signInRes.signedIn, true);
  state = await controller.handleRpc({ type: "getState" });
  assert.equal(state.signedIn, true);

  await controller.handleRpc({ type: "wipeAllData" });
  state = await controller.handleRpc({ type: "getState" });
  assert.equal(state.signedIn, false);
  assert.equal(state.totalCount, 0);
  assert.ok(fetchCalls.some((c) => c.url.includes("oauth2.googleapis.com/revoke")));
});
