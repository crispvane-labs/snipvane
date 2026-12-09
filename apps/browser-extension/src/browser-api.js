/**
 * Normalizes Chrome (`chrome.*`) and WebExtension (`browser.*`) MV3 APIs behind async helpers.
 */
function promisifyCall(fn, ctx, ...args) {
  if (typeof fn !== "function") {
    return Promise.reject(new Error("Requested browser extension API is unavailable"));
  }
  if (fn.length > args.length && !globalThis.browser) {
    return new Promise((resolve, reject) => {
      try {
        fn.call(ctx, ...args, (result) => {
          const lastErr = globalThis.chrome?.runtime?.lastError;
          if (lastErr) {
            reject(new Error(lastErr.message || String(lastErr)));
            return;
          }
          resolve(result);
        });
      } catch (err) {
        reject(err);
      }
    });
  }
  try {
    const res = fn.apply(ctx, args);
    return Promise.resolve(res);
  } catch (err) {
    return Promise.reject(err);
  }
}

export function getBrowserApi(override = null) {
  if (override) {
    return override;
  }
  const raw = globalThis.browser ?? globalThis.chrome;
  if (!raw) {
    throw new Error("Neither chrome nor browser WebExtension runtime API is available");
  }

  const ephemeralSessionFallback = new Map();

  const localArea = raw.storage?.local;
  const sessionArea = raw.storage?.session;

  return {
    storage: {
      local: {
        get: (keys) => promisifyCall(localArea.get, localArea, keys),
        set: (items) => promisifyCall(localArea.set, localArea, items),
        remove: (keys) => promisifyCall(localArea.remove, localArea, keys),
      },
      session: sessionArea
        ? {
            get: (keys) => promisifyCall(sessionArea.get, sessionArea, keys),
            set: (items) => promisifyCall(sessionArea.set, sessionArea, items),
            remove: (keys) => promisifyCall(sessionArea.remove, sessionArea, keys),
          }
        : {
            async get(keys) {
              const keyList = Array.isArray(keys) ? keys : keys ? [keys] : Array.from(ephemeralSessionFallback.keys());
              const out = {};
              for (const k of keyList) {
                if (ephemeralSessionFallback.has(k)) {
                  out[k] = ephemeralSessionFallback.get(k);
                }
              }
              return out;
            },
            async set(items) {
              for (const [k, v] of Object.entries(items || {})) {
                ephemeralSessionFallback.set(k, v);
              }
            },
            async remove(keys) {
              const keyList = Array.isArray(keys) ? keys : [keys];
              for (const k of keyList) {
                ephemeralSessionFallback.delete(k);
              }
            },
          },
    },
    identity: {
      getRedirectURL(path = "") {
        if (raw.identity && typeof raw.identity.getRedirectURL === "function") {
          return raw.identity.getRedirectURL(path);
        }
        const id = raw.runtime?.id || "extension-id";
        const suffix = String(path || "").replace(/^\/+/, "");
        return `https://${id}.chromiumapp.org/${suffix}`;
      },
      launchWebAuthFlow: (details) =>
        promisifyCall(raw.identity?.launchWebAuthFlow, raw.identity, details),
    },
    permissions: {
      contains: (perms) => promisifyCall(raw.permissions.contains, raw.permissions, perms),
      request: (perms) => promisifyCall(raw.permissions.request, raw.permissions, perms),
      remove: (perms) => promisifyCall(raw.permissions.remove, raw.permissions, perms),
      getAll: () => promisifyCall(raw.permissions.getAll, raw.permissions),
      onAdded: raw.permissions?.onAdded,
      onRemoved: raw.permissions?.onRemoved,
    },
    scripting: {
      registerContentScripts: (scripts) =>
        promisifyCall(raw.scripting.registerContentScripts, raw.scripting, scripts),
      unregisterContentScripts: (filter) =>
        promisifyCall(raw.scripting.unregisterContentScripts, raw.scripting, filter),
      getRegisteredContentScripts: (filter) =>
        promisifyCall(raw.scripting.getRegisteredContentScripts, raw.scripting, filter),
      executeScript: (injection) => promisifyCall(raw.scripting.executeScript, raw.scripting, injection),
    },
    tabs: {
      query: (info) => promisifyCall(raw.tabs.query, raw.tabs, info),
      sendMessage: (tabId, msg) => promisifyCall(raw.tabs.sendMessage, raw.tabs, tabId, msg),
    },
    runtime: {
      sendMessage: (msg) => promisifyCall(raw.runtime.sendMessage, raw.runtime, msg),
      openOptionsPage: () => promisifyCall(raw.runtime.openOptionsPage, raw.runtime),
      getURL: (path) => raw.runtime.getURL(path),
      onMessage: raw.runtime?.onMessage,
      onInstalled: raw.runtime?.onInstalled,
      onStartup: raw.runtime?.onStartup,
    },
  };
}

/**
 * Creates a deterministic in-memory MV3 API harness supporting service worker restart tests.
 */
export function createMockBrowserApi({
  localMap = new Map(),
  sessionMap = new Map(),
  grantedOrigins = new Set(),
  tabs = [{ id: 1, active: true, currentWindow: true, url: "https://docs.example/page" }],
  redirectUrl = "https://mockext.chromiumapp.org/oauth2",
  launchWebAuthFlowHandler = null,
} = {}) {
  const registeredScripts = new Map();
  const messageListeners = new Set();
  const sentTabMessages = [];
  const executedInjections = [];

  function readMap(store, keys) {
    const out = {};
    if (keys === null || keys === undefined) {
      for (const [k, v] of store.entries()) {
        out[k] = structuredClone(v);
      }
      return out;
    }
    const list = Array.isArray(keys) ? keys : typeof keys === "string" ? [keys] : Object.keys(keys);
    for (const k of list) {
      if (store.has(k)) {
        out[k] = structuredClone(store.get(k));
      } else if (keys && !Array.isArray(keys) && typeof keys === "object" && k in keys) {
        out[k] = structuredClone(keys[k]);
      }
    }
    return out;
  }

  return {
    _localMap: localMap,
    _sessionMap: sessionMap,
    _grantedOrigins: grantedOrigins,
    _registeredScripts: registeredScripts,
    _sentTabMessages: sentTabMessages,
    _executedInjections: executedInjections,

    storage: {
      local: {
        async get(keys) {
          return readMap(localMap, keys);
        },
        async set(items) {
          for (const [k, v] of Object.entries(items || {})) {
            localMap.set(k, structuredClone(v));
          }
        },
        async remove(keys) {
          for (const k of Array.isArray(keys) ? keys : [keys]) {
            localMap.delete(k);
          }
        },
      },
      session: {
        async get(keys) {
          return readMap(sessionMap, keys);
        },
        async set(items) {
          for (const [k, v] of Object.entries(items || {})) {
            sessionMap.set(k, structuredClone(v));
          }
        },
        async remove(keys) {
          for (const k of Array.isArray(keys) ? keys : [keys]) {
            sessionMap.delete(k);
          }
        },
      },
    },
    identity: {
      getRedirectURL() {
        return redirectUrl;
      },
      async launchWebAuthFlow(details) {
        if (!launchWebAuthFlowHandler) {
          throw new Error("No mock launchWebAuthFlowHandler configured");
        }
        return launchWebAuthFlowHandler(details);
      },
    },
    permissions: {
      async contains({ origins = [] }) {
        return origins.every((o) => grantedOrigins.has(o));
      },
      async request({ origins = [] }) {
        for (const o of origins) {
          grantedOrigins.add(o);
        }
        return true;
      },
      async remove({ origins = [] }) {
        for (const o of origins) {
          grantedOrigins.delete(o);
        }
        return true;
      },
      async getAll() {
        return {
          permissions: ["storage", "identity", "activeTab", "scripting"],
          origins: Array.from(grantedOrigins),
        };
      },
      onAdded: { addListener() {} },
      onRemoved: { addListener() {} },
    },
    scripting: {
      async registerContentScripts(scripts) {
        for (const s of scripts) {
          if (registeredScripts.has(s.id)) {
            throw new Error(`Duplicate content script ID: ${s.id}`);
          }
          registeredScripts.set(s.id, structuredClone(s));
        }
      },
      async unregisterContentScripts({ ids = [] } = {}) {
        if (!ids || ids.length === 0) {
          registeredScripts.clear();
          return;
        }
        for (const id of ids) {
          registeredScripts.delete(id);
        }
      },
      async getRegisteredContentScripts() {
        return Array.from(registeredScripts.values(), (s) => structuredClone(s));
      },
      async executeScript(injection) {
        executedInjections.push(structuredClone(injection));
        return [{ result: true }];
      },
    },
    tabs: {
      async query(queryInfo = {}) {
        return tabs.filter((t) => {
          if (queryInfo.active !== undefined && t.active !== queryInfo.active) {
            return false;
          }
          return true;
        });
      },
      async sendMessage(tabId, msg) {
        sentTabMessages.push({ tabId, msg });
        return { ok: true };
      },
    },
    runtime: {
      async sendMessage(msg) {
        let lastResult;
        for (const fn of messageListeners) {
          lastResult = await new Promise((resolve) => {
            const ret = fn(msg, { tab: tabs[0] }, resolve);
            if (ret !== true && !(ret && typeof ret.then === "function")) {
              resolve(undefined);
            } else if (ret && typeof ret.then === "function") {
              ret.then(resolve);
            }
          });
        }
        return lastResult;
      },
      async openOptionsPage() {},
      getURL: (path) => `chrome-extension://mock-extension/${path}`,
      onMessage: {
        addListener(fn) {
          messageListeners.add(fn);
        },
      },
      onInstalled: { addListener() {} },
      onStartup: { addListener() {} },
    },
  };
}
