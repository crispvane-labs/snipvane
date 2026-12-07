import { getBrowserApi } from "./browser-api.js";
import { createCryptoProvider } from "./crypto.js";
import { createExtensionDriveSyncClient, createHttpDriveTransport } from "./drive-sync.js";
import { createExtensionEngine } from "./engine.js";
import { revokeOAuthToken, runLaunchWebAuthFlow } from "./oauth-flow.js";
import { createExtensionVaultStore, nextHlc, normalizeSnippet } from "./vault-store.js";

const CONTENT_SCRIPT_ID = "txp-auto-expand";

const STARTER_SNIPPETS = [
  {
    id: "00000000-0000-4000-8000-000000000101",
    trigger: ";date",
    replacement: "Today is {{date}}",
    boundary: "WordBoundary",
    case_mode: "Exact",
    folder: "Examples",
    tags: ["starter", "date"],
  },
  {
    id: "00000000-0000-4000-8000-000000000102",
    trigger: ";meet",
    replacement: "Meeting notes ({{date}} {{time}}):\n- $|",
    boundary: "WordBoundary",
    case_mode: "Exact",
    folder: "Examples",
    tags: ["starter", "notes"],
  },
];

async function tryLoadOptionalWasm() {
  try {
    const mod = await import("../wasm/text_expander_wasm.js");
    if (typeof mod.default === "function") {
      await mod.default();
    }
    return mod;
  } catch {
    return null;
  }
}

/**
 * Creates an event-driven MV3 background controller hydrating all state from storage
 * across service-worker cold restarts.
 */
export function createBackgroundController({
  api,
  wasmModule = undefined,
  transport = null,
  fetchImpl = globalThis.fetch,
} = {}) {
  const store = createExtensionVaultStore(api);
  let resolvedWasm = wasmModule;
  let engine = null;
  let cryptoProvider = null;
  let syncClient = null;
  let readyPromise = null;

  async function ensureReady() {
    if (readyPromise) {
      return readyPromise;
    }
    readyPromise = (async () => {
      if (resolvedWasm === undefined) {
        resolvedWasm = await tryLoadOptionalWasm();
      }
      cryptoProvider = createCryptoProvider(resolvedWasm);
      const activeTransport = transport || createHttpDriveTransport(fetchImpl);
      syncClient = createExtensionDriveSyncClient({
        store,
        transport: activeTransport,
        cryptoProvider,
      });

      const prefs = await store.getPreferences();
      engine = createExtensionEngine({
        wasmModule: resolvedWasm,
        platform: "WebExtension",
        preferences: prefs,
      });
      engine.setPaused(await store.isPaused());

      let snippets = await store.listSnippets({ includeDeleted: true });
      if (snippets.length === 0) {
        const deviceId = await store.getOrCreateDeviceId();
        for (const starter of STARTER_SNIPPETS) {
          await store.upsertSnippet(
            {
              ...starter,
              updated_at: { wall_ms: 1, counter: 0, device_id: deviceId },
            },
            { recordOutbox: false, nowMs: 1 },
          );
        }
        snippets = await store.listSnippets({ includeDeleted: true });
      }
      engine.loadSnippets(snippets);
    })();

    try {
      await readyPromise;
    } catch (err) {
      readyPromise = null;
      throw err;
    }
  }

  async function reloadEngineFromStore() {
    const snippets = await store.listSnippets({ includeDeleted: true });
    const prefs = await store.getPreferences();
    engine.setPreferences(prefs);
    engine.loadSnippets(snippets);
    engine.setPaused(await store.isPaused());
  }

  async function syncContentScripts() {
    const perms = await api.permissions.getAll();
    const matches = (perms?.origins || []).filter(
      (origin) => typeof origin === "string" && (origin.startsWith("https://") || origin.startsWith("http://localhost")),
    );

    const existing = await api.scripting.getRegisteredContentScripts({ ids: [CONTENT_SCRIPT_ID] });
    if (existing && existing.length > 0) {
      await api.scripting.unregisterContentScripts({ ids: [CONTENT_SCRIPT_ID] });
    }
    if (matches.length > 0) {
      await api.scripting.registerContentScripts([
        {
          id: CONTENT_SCRIPT_ID,
          matches,
          js: ["src/content-script.js"],
          runAt: "document_idle",
          allFrames: false,
          persistAcrossSessions: true,
        },
      ]);
    }
    return matches;
  }

  async function insertIntoActiveTab(trigger, clipboardText = null) {
    await ensureReady();
    const expanded = engine.expandByTrigger(trigger, { clipboardText });
    if (!expanded) {
      return { inserted: false, reason: "Snippet unavailable or excluded" };
    }
    const tabs = await api.tabs.query({ active: true, currentWindow: true });
    const tab = tabs?.[0];
    if (!tab || typeof tab.id !== "number") {
      return { inserted: false, reason: "No active browser tab found" };
    }
    try {
      const reply = await api.tabs.sendMessage(tab.id, {
        type: "TXP_INSERT_TEXT",
        text: expanded.text,
        cursor_back_graphemes: expanded.cursor_back_graphemes,
      });
      if (reply && reply.inserted) {
        return { inserted: true, text: expanded.text };
      }
    } catch {
      // Content script not registered on this origin; use activeTab scripting fallback below.
    }

    await api.scripting.executeScript({
      target: { tabId: tab.id },
      args: [expanded.text, expanded.cursor_back_graphemes || 0],
      func: (textToInsert, cursorBack) => {
        const el = document.activeElement;
        if (!el) {
          return false;
        }
        const tag = String(el.tagName || "").toUpperCase();
        const type = String(el.type || "text").toLowerCase();
        if (tag === "INPUT" && type === "password") {
          return false;
        }
        if (tag === "INPUT" || tag === "TEXTAREA") {
          const start = typeof el.selectionStart === "number" ? el.selectionStart : el.value.length;
          const end = typeof el.selectionEnd === "number" ? el.selectionEnd : start;
          el.value = el.value.slice(0, start) + textToInsert + el.value.slice(end);
          const chars = Array.from(textToInsert);
          const tailLen = chars.slice(Math.max(0, chars.length - cursorBack)).join("").length;
          const nextPos = start + textToInsert.length - tailLen;
          if (typeof el.setSelectionRange === "function") {
            el.setSelectionRange(nextPos, nextPos);
          }
          el.dispatchEvent(new Event("input", { bubbles: true }));
          return true;
        }
        if (el.isContentEditable && typeof document.execCommand === "function") {
          document.execCommand("insertText", false, textToInsert);
          return true;
        }
        return false;
      },
    });
    return { inserted: true, text: expanded.text };
  }

  async function handleMessage(msg) {
    await ensureReady();
    switch (msg?.type) {
      case "GET_STATE": {
        const sessionAuth = await store.getSessionAuth();
        const perms = await api.permissions.getAll();
        return {
          ok: true,
          engineMode: engine.mode,
          hasWasmDriveE2ee: cryptoProvider.hasWasmDriveE2ee,
          paused: await store.isPaused(),
          deviceId: await store.getOrCreateDeviceId(),
          snippets: await store.listSnippets({ includeDeleted: false }),
          allSnippetsCount: (await store.listSnippets({ includeDeleted: true })).length,
          conflicts: await store.listConflicts(),
          preferences: await store.getPreferences(),
          syncMeta: await store.getSyncMeta(),
          outboxCount: (await store.getPendingOutbox()).snippets.length,
          oauthClientId: await store.getOAuthClientId(),
          signedIn: Boolean(sessionAuth?.accessToken),
          redirectUri: api.identity.getRedirectURL("oauth2"),
          approvedOrigins: perms?.origins || [],
        };
      }
      case "SET_PAUSED": {
        await store.setPaused(Boolean(msg.paused));
        engine.setPaused(Boolean(msg.paused));
        return { ok: true, paused: await store.isPaused() };
      }
      case "UPSERT_SNIPPET": {
        const deviceId = await store.getOrCreateDeviceId();
        const existing = msg.snippet?.id ? await store.getSnippet(msg.snippet.id) : null;
        const candidate = normalizeSnippet(
          {
            ...msg.snippet,
            updated_at: nextHlc(existing?.updated_at, Date.now(), deviceId),
          },
          deviceId,
        );
        const res = await store.upsertSnippet(candidate, { recordOutbox: true });
        await reloadEngineFromStore();
        return { ok: true, snippet: res.snippet };
      }
      case "DELETE_SNIPPET": {
        const deleted = await store.softDeleteSnippet(msg.id);
        await reloadEngineFromStore();
        return { ok: true, snippet: deleted };
      }
      case "RESTORE_CONFLICT": {
        const restored = await store.restoreConflict(msg.index);
        await reloadEngineFromStore();
        return { ok: true, snippet: restored };
      }
      case "SAVE_PREFERENCES": {
        const deviceId = await store.getOrCreateDeviceId();
        const current = await store.getPreferences();
        const next = {
          ...current,
          ...msg.preferences,
          updated_at: nextHlc(current.updated_at, Date.now(), deviceId),
        };
        await store.savePreferences(next, { recordOutbox: true });
        await reloadEngineFromStore();
        return { ok: true, preferences: next };
      }
      case "EXPORT_VAULT": {
        return { ok: true, vault: await store.exportVaultJson() };
      }
      case "IMPORT_SNIPPETS": {
        const res = await store.importSnippetsMerge(msg.snippets || [], Date.now(), {
          recordOutbox: true,
        });
        await reloadEngineFromStore();
        return { ok: true, ...res };
      }
      case "EXPAND_TRIGGER": {
        if (msg.hostname) {
          engine.setActiveApp(msg.hostname);
        }
        const res = engine.expandByTrigger(msg.trigger, {
          clipboardText: msg.clipboardText || null,
        });
        return { ok: true, expanded: res };
      }
      case "PROCESS_CHAR": {
        if (msg.hostname) {
          engine.setActiveApp(msg.hostname);
        }
        const action = engine.processChar(msg.ch, {
          nowMs: msg.nowMs || Date.now(),
          clipboardText: msg.clipboardText || null,
        });
        return { ok: true, action };
      }
      case "PROCESS_BACKSPACE": {
        if (msg.hostname) {
          engine.setActiveApp(msg.hostname);
        }
        return { ok: true, undo: engine.processBackspace() };
      }
      case "RESET_CONTEXT": {
        if (typeof msg.secureField === "boolean") {
          engine.setSecureField(msg.secureField);
        }
        if (msg.hostname) {
          engine.setActiveApp(msg.hostname);
        }
        engine.resetContext();
        return { ok: true };
      }
      case "SYNC_CONTENT_SCRIPTS": {
        const matches = await syncContentScripts();
        return { ok: true, matches };
      }
      case "INSERT_INTO_ACTIVE_TAB": {
        return {
          ok: true,
          ...(await insertIntoActiveTab(msg.trigger, msg.clipboardText || null)),
        };
      }
      case "SAVE_OAUTH_CLIENT_ID": {
        await store.setOAuthClientId(msg.clientId);
        return { ok: true };
      }
      case "START_OAUTH_PKCE": {
        const clientId = String(msg.clientId || (await store.getOAuthClientId()) || "").trim();
        await store.setOAuthClientId(clientId);
        const auth = await runLaunchWebAuthFlow({ api, clientId, fetchImpl });
        await store.setSessionAuth({
          accessToken: auth.accessToken,
          accountSub: auth.accountSub,
        });
        return { ok: true, signedIn: true };
      }
      case "SIGN_OUT": {
        const auth = await store.getSessionAuth();
        await store.clearSessionAuth();
        if (auth?.accessToken) {
          await revokeOAuthToken(auth.accessToken, fetchImpl).catch(() => false);
        }
        return { ok: true };
      }
      case "SYNC_NOW": {
        const auth = await store.getSessionAuth();
        if (!auth?.accessToken || !auth?.accountSub) {
          throw new Error("Sign in with Google first before syncing");
        }
        const report = await syncClient.syncOnce({
          accessToken: auth.accessToken,
          accountSub: auth.accountSub,
          passphrase: msg.passphrase || null,
          keyBytes: msg.keyBytes || null,
        });
        await reloadEngineFromStore();
        return { ok: true, report };
      }
      case "COMPACT_NOW": {
        const auth = await store.getSessionAuth();
        if (!auth?.accessToken || !auth?.accountSub) {
          throw new Error("Sign in with Google first before compacting");
        }
        const result = await syncClient.compactNow({
          accessToken: auth.accessToken,
          accountSub: auth.accountSub,
          passphrase: msg.passphrase || null,
          keyBytes: msg.keyBytes || null,
        });
        return { ok: true, ...result };
      }
      case "DELETE_ACCOUNT_AND_DATA": {
        const auth = await store.getSessionAuth();
        await syncClient.deleteAccountAndCloudData({
          accessToken: auth?.accessToken || null,
          revokeFn: (tok) => revokeOAuthToken(tok, fetchImpl),
        });
        engine.resetContext();
        engine.loadSnippets([]);
        return { ok: true, wiped: true };
      }
      default:
        return { ok: false, error: `Unknown message type: ${msg?.type}` };
    }
  }

  return {
    ensureReady,
    handleMessage,
    syncContentScripts,
    store,
    getEngine: () => engine,
    getCryptoProvider: () => cryptoProvider,
  };
}

function registerRuntimeListeners() {
  const hasExtensionRuntime = Boolean(
    globalThis.chrome?.runtime?.onMessage || globalThis.browser?.runtime?.onMessage,
  );
  if (!hasExtensionRuntime) {
    return;
  }

  const api = getBrowserApi();
  const controller = createBackgroundController({ api });

  api.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
    controller
      .handleMessage(msg)
      .then((res) => sendResponse(res))
      .catch((err) => sendResponse({ ok: false, error: err?.message || String(err) }));
    return true;
  });

  if (api.runtime.onInstalled) {
    api.runtime.onInstalled.addListener(() => {
      controller.ensureReady().then(() => controller.syncContentScripts()).catch(() => {});
    });
  }
  if (api.runtime.onStartup) {
    api.runtime.onStartup.addListener(() => {
      controller.ensureReady().then(() => controller.syncContentScripts()).catch(() => {});
    });
  }
  if (api.permissions.onAdded) {
    api.permissions.onAdded.addListener(() => {
      controller.syncContentScripts().catch(() => {});
    });
  }
  if (api.permissions.onRemoved) {
    api.permissions.onRemoved.addListener(() => {
      controller.syncContentScripts().catch(() => {});
    });
  }
}

registerRuntimeListeners();
