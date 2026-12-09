export const DEFAULT_DELIMITER_CHARS = " \t\n.,;:!?()[]{}\"'/";

const IDB_NAME = "text-expander-vault-v1";
const IDB_VERSION = 1;
const STORE_SNIPPETS = "snippets";
const STORE_CONFLICTS = "conflicts";
const STORE_META = "meta";

function generateUuid() {
  if (globalThis.crypto && typeof globalThis.crypto.randomUUID === "function") {
    return globalThis.crypto.randomUUID();
  }
  const bytes = new Uint8Array(16);
  if (globalThis.crypto && typeof globalThis.crypto.getRandomValues === "function") {
    globalThis.crypto.getRandomValues(bytes);
  } else {
    for (let i = 0; i < bytes.length; i += 1) {
      bytes[i] = Math.floor(Math.random() * 256);
    }
  }
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  const hex = Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
}

function deepClone(value) {
  return JSON.parse(JSON.stringify(value));
}

/**
 * Total deterministic ordering for Hybrid Logical Clocks:
 * `wall_ms` -> `counter` -> lexicographical `device_id`.
 * @param {object} a
 * @param {object} b
 * @returns {number} -1 if a < b, 0 if equal, 1 if a > b
 */
export function compareHlc(a, b) {
  const wallA = Number(a?.wall_ms ?? 0);
  const wallB = Number(b?.wall_ms ?? 0);
  if (wallA !== wallB) {
    return wallA < wallB ? -1 : 1;
  }
  const cntA = Number(a?.counter ?? 0);
  const cntB = Number(b?.counter ?? 0);
  if (cntA !== cntB) {
    return cntA < cntB ? -1 : 1;
  }
  const devA = String(a?.device_id ?? "");
  const devB = String(b?.device_id ?? "");
  if (devA === devB) {
    return 0;
  }
  return devA < devB ? -1 : 1;
}

/**
 * Advances an HLC timestamp monotonically for a mutation on `deviceId`.
 */
export function nextHlc(prevHlc, nowMs, deviceId) {
  const wallNow = Math.max(0, Math.trunc(nowMs));
  if (!prevHlc || wallNow > Number(prevHlc.wall_ms ?? 0)) {
    return {
      wall_ms: wallNow,
      counter: 0,
      device_id: String(deviceId),
    };
  }
  return {
    wall_ms: Number(prevHlc.wall_ms),
    counter: Number(prevHlc.counter ?? 0) + 1,
    device_id: String(deviceId),
  };
}

/**
 * Normalizes a raw snippet object to match the cross-platform `Snippet` schema in `core/engine`.
 */
export function normalizeSnippet(raw, fallbackDeviceId = "pwa-device", fallbackNowMs = Date.now()) {
  const updatedAt = raw?.updated_at
    ? {
        wall_ms: Number(raw.updated_at.wall_ms ?? fallbackNowMs),
        counter: Number(raw.updated_at.counter ?? 0),
        device_id: String(raw.updated_at.device_id ?? fallbackDeviceId),
      }
    : {
        wall_ms: Math.trunc(fallbackNowMs),
        counter: 0,
        device_id: String(fallbackDeviceId),
      };

  return {
    id: String(raw?.id || generateUuid()),
    trigger: String(raw?.trigger ?? ""),
    replacement: String(raw?.replacement ?? ""),
    boundary: raw?.boundary || "WordBoundary",
    case_mode: raw?.case_mode || "Exact",
    folder: raw?.folder ? String(raw.folder) : null,
    tags: Array.isArray(raw?.tags) ? raw.tags.map((t) => String(t)).filter(Boolean) : [],
    app_exclusions: Array.isArray(raw?.app_exclusions)
      ? raw.app_exclusions.map((a) => String(a)).filter(Boolean)
      : [],
    platform_exclusions: Array.isArray(raw?.platform_exclusions)
      ? raw.platform_exclusions.map((p) => String(p)).filter(Boolean)
      : [],
    enabled: raw?.enabled !== false,
    updated_at: updatedAt,
    deleted: Boolean(raw?.deleted),
  };
}

/** Imported files can contain anything. */
function isSnippet(raw) {
  return Boolean(raw) && typeof raw === "object" && Boolean(raw.trigger || raw.deleted);
}

/**
 * Creates canonical `UserPreferences` matching `core/engine/src/model.rs`.
 */
export function createDefaultPreferences(hlc = { wall_ms: 0, counter: 0, device_id: "default" }) {
  return {
    default_boundary: "WordBoundary",
    default_case_mode: "Exact",
    undo_on_backspace: true,
    clipboard_restore_delay_ms: 500,
    global_app_exclusions: [],
    delimiter_chars: DEFAULT_DELIMITER_CHARS,
    sync_interval_minutes: 5,
    updated_at: { ...hlc },
  };
}

/**
 * Resolves a snippet upsert using HLC Last-Write-Wins, returning `{ winner, conflict }`
 * so superseded phrases are always preserved in `conflict_history`.
 */
export function resolveSnippetLww(existing, incoming, detectedAtMs = Date.now()) {
  if (!existing) {
    return { winner: deepClone(incoming), changed: true, conflict: null };
  }

  const cmp = compareHlc(incoming.updated_at, existing.updated_at);
  if (cmp === 0) {
    return { winner: deepClone(existing), changed: false, conflict: null };
  }

  const incomingWins = cmp > 0;
  const winner = incomingWins ? incoming : existing;
  const loser = incomingWins ? existing : incoming;

  let conflict = null;
  if (
    existing.replacement !== incoming.replacement ||
    existing.deleted !== incoming.deleted ||
    existing.trigger !== incoming.trigger
  ) {
    conflict = {
      snippet_id: winner.id,
      trigger: winner.trigger || loser.trigger,
      winning_replacement: winner.deleted ? "[deleted]" : winner.replacement,
      superseded_replacement: loser.deleted ? "[deleted]" : loser.replacement,
      winning_hlc: deepClone(winner.updated_at),
      superseded_hlc: deepClone(loser.updated_at),
      detected_at_ms: Math.trunc(detectedAtMs),
    };
  }

  return {
    winner: deepClone(winner),
    changed: incomingWins,
    conflict,
  };
}

function attachSharedVaultMethods(backend) {
  // A change reads the stored value and writes the changed one back. Without taking turns, one of two changes made at the
  // same time could be lost.
  let lastChange = Promise.resolve();
  function takeTurns(change) {
    const result = lastChange.then(change);
    lastChange = result.catch(() => {});
    return result;
  }

  return {
    backendKind: backend.kind,

    async init() {
      await backend.init();
    },

    async getOrCreateDeviceId() {
      return takeTurns(async () => {
        const existing = await backend.getMeta("device_id");
        if (typeof existing === "string" && existing.length >= 8) {
          return existing;
        }
        const created = generateUuid();
        await backend.setMeta("device_id", created);
        return created;
      });
    },

    async listSnippets({ includeDeleted = false } = {}) {
      const all = await backend.getAllSnippets();
      const filtered = includeDeleted ? all : all.filter((s) => !s.deleted);
      filtered.sort((a, b) => a.trigger.localeCompare(b.trigger));
      return filtered;
    },

    async getSnippet(id) {
      return backend.getSnippet(id);
    },

    async upsertSnippet(rawSnippet, { recordOutbox = true, nowMs = Date.now() } = {}) {
      const deviceId = await this.getOrCreateDeviceId();
      return takeTurns(async () => {
        const normalized = normalizeSnippet(rawSnippet, deviceId, nowMs);
        const existing = await backend.getSnippet(normalized.id);
        if (existing && compareHlc(normalized.updated_at, existing.updated_at) < 0) {
          return { snippet: existing, changed: false, conflict: null };
        }
        await backend.putSnippet(normalized);
        if (recordOutbox) {
          await backend.queueOutboxSnippet(normalized.id);
        }
        return { snippet: normalized, changed: true, conflict: null };
      });
    },

    async softDeleteSnippet(id, nowMs = Date.now()) {
      const deviceId = await this.getOrCreateDeviceId();
      return takeTurns(async () => {
        const existing = await backend.getSnippet(id);
        if (!existing) {
          return null;
        }
        const next = {
          ...existing,
          deleted: true,
          updated_at: nextHlc(existing.updated_at, nowMs, deviceId),
        };
        await backend.putSnippet(next);
        await backend.queueOutboxSnippet(next.id);
        return next;
      });
    },

    async listConflicts() {
      const conflicts = await backend.getAllConflicts();
      conflicts.sort((a, b) => Number(b.detected_at_ms) - Number(a.detected_at_ms));
      return conflicts;
    },

    async appendConflict(conflict) {
      await backend.appendConflict(deepClone(conflict));
    },

    async restoreConflict(conflictIndexOrRecord, nowMs = Date.now()) {
      const deviceId = await this.getOrCreateDeviceId();
      const record =
        typeof conflictIndexOrRecord === "number"
          ? (await this.listConflicts())[conflictIndexOrRecord]
          : conflictIndexOrRecord;
      if (!record) {
        throw new Error("Conflict record not found");
      }
      const existing = await backend.getSnippet(record.snippet_id);
      if (!existing) {
        throw new Error("Target snippet no longer exists in vault");
      }
      const restored = {
        ...existing,
        deleted: record.superseded_replacement === "[deleted]",
        replacement:
          record.superseded_replacement === "[deleted]"
            ? existing.replacement
            : record.superseded_replacement,
        updated_at: nextHlc(existing.updated_at, nowMs, deviceId),
      };
      await backend.putSnippet(restored);
      await backend.queueOutboxSnippet(restored.id);
      return restored;
    },

    async getPreferences() {
      const prefs = await backend.getMeta("preferences");
      if (prefs) {
        return prefs;
      }
      const deviceId = await this.getOrCreateDeviceId();
      const created = createDefaultPreferences({ wall_ms: 0, counter: 0, device_id: deviceId });
      await backend.setMeta("preferences", created);
      return created;
    },

    async savePreferences(nextPrefs, { recordOutbox = true } = {}) {
      return takeTurns(async () => {
        await backend.setMeta("preferences", deepClone(nextPrefs));
        if (recordOutbox) {
          await backend.setMeta("prefs_dirty", true);
        }
        return nextPrefs;
      });
    },

    async getSyncMeta() {
      const state = await backend.getMeta("sync_meta");
      return (
        state || {
          sync_epoch: 0,
          delta_counter: 0,
          account_sub_hash: null,
          e2ee_enabled: false,
          kdf_params: null,
          last_synced_at_ms: null,
          pending_outbox_ids: [],
          prefs_dirty: false,
        }
      );
    },

    async saveSyncMeta(patch) {
      return takeTurns(async () => {
        const current = await this.getSyncMeta();
        const merged = { ...current, ...deepClone(patch) };
        await backend.setMeta("sync_meta", merged);
        return merged;
      });
    },

    async getPendingOutbox() {
      const ids = (await backend.getMeta("outbox_ids")) || [];
      const snippets = [];
      for (const id of ids) {
        const s = await backend.getSnippet(id);
        if (s) {
          snippets.push(s);
        }
      }
      const prefsDirty = Boolean(await backend.getMeta("prefs_dirty"));
      return { ids, snippets, prefsDirty };
    },

    /** Removes what was uploaded from the outbox, unless it has been changed again since. */
    async markUploaded({ snippets, preferences }) {
      return takeTurns(async () => {
        const uploadedIds = new Set();
        for (const uploaded of snippets) {
          const current = await backend.getSnippet(uploaded.id);
          if (compareHlc(uploaded.updated_at, current?.updated_at) === 0) {
            uploadedIds.add(uploaded.id);
          }
        }
        const ids = (await backend.getMeta("outbox_ids")) || [];
        await backend.setMeta(
          "outbox_ids",
          ids.filter((id) => !uploadedIds.has(id)),
        );
        const currentPreferences = await backend.getMeta("preferences");
        if (
          preferences &&
          compareHlc(preferences.updated_at, currentPreferences?.updated_at) === 0
        ) {
          await backend.setMeta("prefs_dirty", false);
        }
      });
    },

    /** Takes over preferences from another device if they are newer. */
    async mergePreferences(incoming) {
      const current = await this.getPreferences();
      if (incoming && compareHlc(incoming.updated_at, current.updated_at) > 0) {
        await this.savePreferences({ ...current, ...incoming }, { recordOutbox: false });
      }
    },

    async exportVaultJson() {
      const snippets = await this.listSnippets({ includeDeleted: true });
      const preferences = await this.getPreferences();
      return {
        schema_version: 1,
        exported_at_ms: Date.now(),
        snippets,
        preferences,
      };
    },

    async importSnippetsMerge(
      incomingList,
      nowMs = Date.now(),
      { recordOutbox = true, pendingIds = null } = {},
    ) {
      const deviceId = await this.getOrCreateDeviceId();
      return takeTurns(async () => {
        let mergedCount = 0;
        const recordedConflicts = [];
        for (const raw of incomingList) {
          if (!isSnippet(raw)) {
            continue;
          }
          const normalized = normalizeSnippet(raw, deviceId, nowMs);
          const existing = await backend.getSnippet(normalized.id);
          if (recordOutbox && existing?.deleted && !normalized.deleted) {
            // Somebody who imports a backup wants the snippets in it back, even those deleted since.
            normalized.updated_at = nextHlc(existing.updated_at, nowMs, deviceId);
          }
          const { winner, changed, conflict } = resolveSnippetLww(existing, normalized, nowMs);
          const isConcurrentCrossDeviceConflict =
            conflict &&
            existing &&
            existing.updated_at?.device_id !== normalized.updated_at?.device_id &&
            (pendingIds === null || pendingIds.has(normalized.id));

          if (changed || !existing) {
            await backend.putSnippet(winner);
            mergedCount += 1;
            if (recordOutbox) {
              await backend.queueOutboxSnippet(winner.id);
            }
          }
          if (isConcurrentCrossDeviceConflict) {
            await backend.appendConflict(conflict);
            recordedConflicts.push(conflict);
          }
        }
        return { mergedCount, recordedConflicts };
      });
    },

    async wipeAllLocalData() {
      return takeTurns(async () => {
        await backend.wipeAll();
      });
    },
  };
}

/**
 * Pure in-memory VaultStore backend (ideal for Node unit tests and restricted browser sessions).
 */
export function createMemoryVaultStore() {
  const snippets = new Map();
  const conflicts = [];
  const meta = new Map();

  const backend = {
    kind: "Memory",
    async init() {},
    async getAllSnippets() {
      return Array.from(snippets.values(), deepClone);
    },
    async getSnippet(id) {
      const found = snippets.get(id);
      return found ? deepClone(found) : null;
    },
    async putSnippet(snippet) {
      snippets.set(snippet.id, deepClone(snippet));
    },
    async getAllConflicts() {
      return conflicts.map(deepClone);
    },
    async appendConflict(conflict) {
      conflicts.push(deepClone(conflict));
    },
    async getMeta(key) {
      return meta.has(key) ? deepClone(meta.get(key)) : null;
    },
    async setMeta(key, value) {
      meta.set(key, deepClone(value));
    },
    async queueOutboxSnippet(id) {
      const ids = meta.get("outbox_ids") || [];
      if (!ids.includes(id)) {
        ids.push(id);
      }
      meta.set("outbox_ids", ids);
    },
    async wipeAll() {
      snippets.clear();
      conflicts.length = 0;
      meta.clear();
    },
  };

  return attachSharedVaultMethods(backend);
}

/**
 * Browser IndexedDB VaultStore backend persisting snippets, conflicts, and sync metadata locally.
 */
export function createIndexedDbVaultStore(idbFactory = globalThis.indexedDB) {
  let dbPromise = null;

  function openDb() {
    if (dbPromise) {
      return dbPromise;
    }
    dbPromise = new Promise((resolve, reject) => {
      const req = idbFactory.open(IDB_NAME, IDB_VERSION);
      req.onupgradeneeded = () => {
        const db = req.result;
        if (!db.objectStoreNames.contains(STORE_SNIPPETS)) {
          db.createObjectStore(STORE_SNIPPETS, { keyPath: "id" });
        }
        if (!db.objectStoreNames.contains(STORE_CONFLICTS)) {
          db.createObjectStore(STORE_CONFLICTS, { autoIncrement: true });
        }
        if (!db.objectStoreNames.contains(STORE_META)) {
          db.createObjectStore(STORE_META, { keyPath: "key" });
        }
      };
      req.onsuccess = () => resolve(req.result);
      req.onerror = () => reject(req.error || new Error("IndexedDB open failed"));
    });
    return dbPromise;
  }

  async function withStore(storeName, mode, fn) {
    const db = await openDb();
    return new Promise((resolve, reject) => {
      const tx = db.transaction(storeName, mode);
      let request;
      try {
        request = fn(tx.objectStore(storeName));
      } catch (err) {
        reject(err);
        return;
      }
      tx.oncomplete = () => resolve(request.result);
      tx.onerror = () => reject(tx.error || new Error("IndexedDB transaction failed"));
      tx.onabort = () => reject(tx.error || new Error("IndexedDB transaction aborted"));
    });
  }

  const backend = {
    kind: "IndexedDB",
    async init() {
      await openDb();
    },
    async getAllSnippets() {
      return withStore(STORE_SNIPPETS, "readonly", (store) => store.getAll());
    },
    async getSnippet(id) {
      const row = await withStore(STORE_SNIPPETS, "readonly", (store) => store.get(id));
      return row || null;
    },
    async putSnippet(snippet) {
      await withStore(STORE_SNIPPETS, "readwrite", (store) => store.put(deepClone(snippet)));
    },
    async getAllConflicts() {
      return withStore(STORE_CONFLICTS, "readonly", (store) => store.getAll());
    },
    async appendConflict(conflict) {
      await withStore(STORE_CONFLICTS, "readwrite", (store) => store.add(deepClone(conflict)));
    },
    async getMeta(key) {
      const row = await withStore(STORE_META, "readonly", (store) => store.get(key));
      return row ? row.value : null;
    },
    async setMeta(key, value) {
      await withStore(STORE_META, "readwrite", (store) =>
        store.put({ key, value: deepClone(value) }),
      );
    },
    async queueOutboxSnippet(id) {
      const db = await openDb();
      return new Promise((resolve, reject) => {
        const tx = db.transaction(STORE_META, "readwrite");
        const store = tx.objectStore(STORE_META);
        const req = store.get("outbox_ids");
        req.onsuccess = () => {
          const ids = req.result?.value || [];
          if (!ids.includes(id)) {
            ids.push(id);
          }
          store.put({ key: "outbox_ids", value: ids });
        };
        tx.oncomplete = () => resolve();
        tx.onerror = () => reject(tx.error || new Error("Failed updating outbox"));
      });
    },
    async wipeAll() {
      const db = await openDb();
      await new Promise((resolve, reject) => {
        const tx = db.transaction([STORE_SNIPPETS, STORE_CONFLICTS, STORE_META], "readwrite");
        tx.objectStore(STORE_SNIPPETS).clear();
        tx.objectStore(STORE_CONFLICTS).clear();
        tx.objectStore(STORE_META).clear();
        tx.oncomplete = () => resolve();
        tx.onerror = () => reject(tx.error || new Error("IndexedDB clear failed"));
      });
    },
  };

  return attachSharedVaultMethods(backend);
}

/**
 * Selects IndexedDB automatically in capable browsers and falls back cleanly to MemoryVaultStore.
 */
export async function createVaultStore() {
  if (globalThis.indexedDB) {
    try {
      const store = createIndexedDbVaultStore(globalThis.indexedDB);
      await store.init();
      return store;
    } catch {
      // Restricted browser modes (e.g., strict private windows) fall back gracefully.
    }
  }
  const mem = createMemoryVaultStore();
  await mem.init();
  return mem;
}
