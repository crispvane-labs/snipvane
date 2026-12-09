import {
  DEFAULT_DELIMITER_CHARS,
  createChromeOsEngine,
} from "./chromeos-engine.js";
import { revokeOAuthToken, runChromeOsLaunchWebAuthFlow } from "./chromeos-oauth.js";
import { createChromeOsImeDriver } from "./ime-driver.js";

const SNIPPETS_KEY = "txp_chromeos_snippets_v1";
const PREFS_KEY = "txp_chromeos_prefs_v1";
const META_KEY = "txp_chromeos_meta_v1";
const OAUTH_SESSION_KEY = "txp_chromeos_oauth_session_v1";
const SYNC_ALARM_NAME = "txp-chromeos-sync-heartbeat";

function makeDefaultPreferences() {
  return {
    undo_on_backspace: true,
    global_app_exclusions: [],
    delimiter_chars: DEFAULT_DELIMITER_CHARS,
    paused: false,
  };
}

function generateId() {
  if (globalThis.crypto && typeof globalThis.crypto.randomUUID === "function") {
    return globalThis.crypto.randomUUID();
  }
  return `txp_${Date.now()}_${Math.random().toString(16).slice(2)}`;
}

function createNoopImeApi() {
  return {
    deleteSurroundingText() {},
    commitText() {},
    keyEventHandled() {},
  };
}

/** The form in which a snippet is stored. A snippet needs a trigger. */
function normalizeSnippet(incoming) {
  if (!incoming.trigger || !String(incoming.trigger).trim()) {
    throw new Error("Trigger cannot be empty");
  }
  return {
    id: incoming.id || generateId(),
    trigger: String(incoming.trigger),
    replacement: String(incoming.replacement || ""),
    boundary: incoming.boundary || "WordBoundary",
    case_mode: incoming.case_mode || "Exact",
    folder: String(incoming.folder || "ChromeOS"),
    tags: Array.isArray(incoming.tags) ? incoming.tags : [],
    app_exclusions: Array.isArray(incoming.app_exclusions) ? incoming.app_exclusions : [],
    platform_exclusions: Array.isArray(incoming.platform_exclusions) ? incoming.platform_exclusions : [],
    enabled: incoming.enabled !== false,
    deleted: Boolean(incoming.deleted),
    updated_at_ms: Date.now(),
  };
}

/**
 * MV3 background controller for ChromeOS `chrome.input.ime` and popup/options management.
 */
export function createChromeOsBackgroundController({
  api = globalThis.chrome,
  wasmModule = null,
  fetchImpl = globalThis.fetch,
} = {}) {
  if (!api || !api.storage || !api.storage.local) {
    throw new Error("chrome.storage.local API is required for ChromeOS controller");
  }

  const localStore = api.storage.local;
  const sessionStore = api.storage.session || localStore;
  const imeApi = api.input?.ime || createNoopImeApi();
  const engine = createChromeOsEngine({ platform: "ChromeOs", wasmModule });
  const driver = createChromeOsImeDriver({ imeApi, engine });

  let readyPromise = null;

  async function readSnippets() {
    const data = await localStore.get([SNIPPETS_KEY]);
    return Array.isArray(data[SNIPPETS_KEY]) ? data[SNIPPETS_KEY] : [];
  }

  async function readPreferences() {
    const data = await localStore.get([PREFS_KEY]);
    return { ...makeDefaultPreferences(), ...(data[PREFS_KEY] || {}) };
  }

  async function readMeta() {
    const data = await localStore.get([META_KEY]);
    return data[META_KEY] || { oauthClientId: "", lastAccountSubHash: null };
  }

  async function readSession() {
    const data = await sessionStore.get([OAUTH_SESSION_KEY]);
    return data[OAUTH_SESSION_KEY] || null;
  }

  async function syncEngineFromStorage() {
    const [snippets, prefs] = await Promise.all([readSnippets(), readPreferences()]);
    engine.loadSnippets(snippets);
    engine.setPreferences(prefs);
    driver.setPaused(Boolean(prefs.paused));
    return { snippets, prefs };
  }

  async function init() {
    if (!readyPromise) {
      readyPromise = syncEngineFromStorage();
    }
    return readyPromise;
  }

  async function hashSub(sub) {
    if (!globalThis.crypto?.subtle) {
      return `sub_${String(sub).length}`;
    }
    const digest = new Uint8Array(
      await globalThis.crypto.subtle.digest("SHA-256", new TextEncoder().encode(String(sub))),
    );
    return Array.from(digest, (b) => b.toString(16).padStart(2, "0")).join("");
  }

  function registerListeners() {
    const ime = api.input?.ime;
    if (ime) {
      ime.onActivate?.addListener((engineID) => {
        init().then(() => driver.onActivate(engineID));
      });
      ime.onDeactivated?.addListener((engineID) => {
        driver.onDeactivated(engineID);
      });
      ime.onFocus?.addListener((context) => {
        init().then(() => driver.onFocus(context));
      });
      ime.onBlur?.addListener((contextID) => {
        driver.onBlur(contextID);
      });
      ime.onReset?.addListener((engineID) => {
        driver.onReset(engineID);
      });
      ime.onKeyEvent?.addListener((engineID, keyData) => {
        return driver.onKeyEvent(engineID, keyData);
      });
    }

    if (api.alarms?.create && api.alarms?.onAlarm) {
      api.alarms.create(SYNC_ALARM_NAME, { periodInMinutes: 15 });
      api.alarms.onAlarm.addListener((alarm) => {
        if (alarm?.name === SYNC_ALARM_NAME) {
          init();
        }
      });
    }

    api.runtime?.onMessage?.addListener((message, _sender, sendResponse) => {
      handleRpc(message)
        .then((res) => sendResponse({ ok: true, data: res }))
        .catch((err) => sendResponse({ ok: false, error: err?.message || String(err) }));
      return true;
    });
  }

  async function handleRpc(message) {
    await init();
    const type = message?.type;

    if (type === "getState") {
      const [snippets, prefs, meta, session] = await Promise.all([
        readSnippets(),
        readPreferences(),
        readMeta(),
        readSession(),
      ]);
      return {
        engineMode: engine.mode,
        imeState: driver.getState(),
        paused: Boolean(prefs.paused),
        activeCount: snippets.filter((s) => s.enabled !== false && !s.deleted).length,
        totalCount: snippets.length,
        oauthClientId: meta.oauthClientId || "",
        signedIn: Boolean(session?.accessToken),
        redirectUri: api.identity?.getRedirectURL?.("oauth2") || "",
      };
    }

    if (type === "listSnippets") {
      return await readSnippets();
    }

    if (type === "upsertSnippet") {
      const normalized = normalizeSnippet(message?.snippet || {});
      const { id } = normalized;
      const snippets = await readSnippets();
      const idx = snippets.findIndex((s) => s.id === id);
      if (idx >= 0) {
        snippets[idx] = normalized;
      } else {
        snippets.push(normalized);
      }
      await localStore.set({ [SNIPPETS_KEY]: snippets });
      engine.loadSnippets(snippets);
      return normalized;
    }

    if (type === "deleteSnippet") {
      const id = String(message?.id || "");
      const snippets = await readSnippets();
      const next = snippets.map((s) =>
        s.id === id ? { ...s, deleted: true, enabled: false, updated_at_ms: Date.now() } : s,
      );
      await localStore.set({ [SNIPPETS_KEY]: next });
      engine.loadSnippets(next);
      return { deleted: true, id };
    }

    if (type === "setPaused") {
      const prefs = await readPreferences();
      prefs.paused = Boolean(message?.paused);
      await localStore.set({ [PREFS_KEY]: prefs });
      driver.setPaused(prefs.paused);
      return { paused: prefs.paused };
    }

    if (type === "expandByTrigger") {
      return engine.expandByTrigger(String(message?.trigger || ""), {});
    }

    if (type === "exportJson") {
      const [snippets, prefs] = await Promise.all([readSnippets(), readPreferences()]);
      return { schema_version: 1, exported_at_ms: Date.now(), snippets, preferences: prefs };
    }

    if (type === "importJson") {
      if (!Array.isArray(message?.snippets)) {
        throw new Error("The file does not contain a list of snippets");
      }
      const incoming = message.snippets.map((snippet) => normalizeSnippet(snippet || {}));
      await localStore.set({ [SNIPPETS_KEY]: incoming });
      engine.loadSnippets(incoming);
      return { imported: incoming.length };
    }

    if (type === "saveOAuthClientId") {
      const meta = await readMeta();
      meta.oauthClientId = String(message?.clientId || "").trim();
      await localStore.set({ [META_KEY]: meta });
      return { oauthClientId: meta.oauthClientId };
    }

    if (type === "startOAuthSignIn") {
      const meta = await readMeta();
      const clientId = String(message?.clientId || meta.oauthClientId || "").trim();
      if (clientId) {
        meta.oauthClientId = clientId;
      }
      const res = await runChromeOsLaunchWebAuthFlow({ api, clientId, fetchImpl });
      meta.lastAccountSubHash = await hashSub(res.accountSub);
      await localStore.set({ [META_KEY]: meta });
      await sessionStore.set({
        [OAUTH_SESSION_KEY]: {
          accessToken: res.accessToken,
          redirectUri: res.redirectUri,
          signedInAtMs: Date.now(),
        },
      });
      return { signedIn: true, redirectUri: res.redirectUri };
    }

    if (type === "disconnectOAuth") {
      const session = await readSession();
      if (session?.accessToken) {
        await revokeOAuthToken(session.accessToken, fetchImpl).catch(() => false);
      }
      await sessionStore.remove([OAUTH_SESSION_KEY]);
      return { signedIn: false };
    }

    if (type === "wipeAllData") {
      const session = await readSession();
      if (session?.accessToken) {
        await revokeOAuthToken(session.accessToken, fetchImpl).catch(() => false);
      }
      await sessionStore.remove([OAUTH_SESSION_KEY]);
      await localStore.remove([SNIPPETS_KEY, PREFS_KEY, META_KEY]);
      engine.loadSnippets([]);
      driver.setPaused(false);
      driver.onReset("wipe");
      return { wiped: true };
    }

    throw new Error(`Unknown ChromeOS extension RPC type: ${String(type)}`);
  }

  return {
    engine,
    driver,
    init,
    handleRpc,
    registerListeners,
  };
}

if (typeof globalThis.chrome !== "undefined" && globalThis.chrome?.runtime?.id) {
  const controller = createChromeOsBackgroundController({ api: globalThis.chrome });
  controller.registerListeners();
  controller.init().catch(() => {});
}
