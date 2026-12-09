export const DEFAULT_DELIMITER_CHARS = " \t\n.,;:!?()[]{}\"'/";

const KEY_SNIPPETS = "txp_snippets";
const KEY_CONFLICTS = "txp_conflicts";
const KEY_PREFERENCES = "txp_preferences";
const KEY_SYNC_META = "txp_sync_meta";
const KEY_OUTBOX_IDS = "txp_outbox_ids";
const KEY_PREFS_DIRTY = "txp_prefs_dirty";
const KEY_PAUSED = "txp_paused";
const KEY_DEVICE_ID = "txp_device_id";
const KEY_OAUTH_CLIENT_ID = "txp_oauth_client_id";
const SESSION_KEY_AUTH = "txp_session_auth";

const ALL_LOCAL_KEYS = [
  KEY_SNIPPETS,
  KEY_CONFLICTS,
  KEY_PREFERENCES,
  KEY_SYNC_META,
  KEY_OUTBOX_IDS,
  KEY_PREFS_DIRTY,
  KEY_PAUSED,
  KEY_DEVICE_ID,
  KEY_OAUTH_CLIENT_ID,
];

function generateUuid() {
  if (globalThis.crypto && typeof globalThis.crypto.randomUUID === "function") {
    return globalThis.crypto.randomUUID();
  }
  const bytes = new Uint8Array(16);
  globalThis.crypto.getRandomValues(bytes);
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  const hex = Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
}

function deepClone(val) {
  return val === undefined ? undefined : JSON.parse(JSON.stringify(val));
}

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

export function normalizeSnippet(raw, fallbackDeviceId = "ext-device", fallbackNowMs = Date.now()) {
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

/**
 * MV3 storage wrapper storing snippet vault data in batched `storage.local` keys
 * and volatile OAuth tokens strictly in `storage.session`.
 */
export function createExtensionVaultStore(api) {
  const local = api.storage.local;
  const session = api.storage.session;

  async function readSnippetMap() {
    const res = await local.get(KEY_SNIPPETS);
    const arr = Array.isArray(res?.[KEY_SNIPPETS]) ? res[KEY_SNIPPETS] : [];
    const map = new Map();
    for (const item of arr) {
      map.set(item.id, item);
    }
    return map;
  }

  async function writeSnippetMap(map, extraUpdates = {}) {
    await local.set({
      [KEY_SNIPPETS]: Array.from(map.values(), deepClone),
      ...extraUpdates,
    });
  }

  // A change reads the stored value and writes the changed one back. Without taking turns, one of two changes made at the
  // same time would be lost.
  let lastChange = Promise.resolve();
  function takeTurns(change) {
    const result = lastChange.then(change);
    lastChange = result.catch(() => {});
    return result;
  }

  return {
    getOrCreateDeviceId() {
      return takeTurns(async () => {
        const res = await local.get(KEY_DEVICE_ID);
        if (typeof res?.[KEY_DEVICE_ID] === "string" && res[KEY_DEVICE_ID].length >= 8) {
          return res[KEY_DEVICE_ID];
        }
        const created = generateUuid();
        await local.set({ [KEY_DEVICE_ID]: created });
        return created;
      });
    },

    async isPaused() {
      const res = await local.get(KEY_PAUSED);
      return Boolean(res?.[KEY_PAUSED]);
    },

    async setPaused(paused) {
      await local.set({ [KEY_PAUSED]: Boolean(paused) });
    },

    async getOAuthClientId() {
      const res = await local.get(KEY_OAUTH_CLIENT_ID);
      return typeof res?.[KEY_OAUTH_CLIENT_ID] === "string" ? res[KEY_OAUTH_CLIENT_ID] : "";
    },

    async setOAuthClientId(clientId) {
      await local.set({ [KEY_OAUTH_CLIENT_ID]: String(clientId || "").trim() });
    },

    async getSessionAuth() {
      const res = await session.get(SESSION_KEY_AUTH);
      return res?.[SESSION_KEY_AUTH] || null;
    },

    async setSessionAuth(authObj) {
      await session.set({ [SESSION_KEY_AUTH]: deepClone(authObj) });
    },

    async clearSessionAuth() {
      await session.remove(SESSION_KEY_AUTH);
    },

    async listSnippets({ includeDeleted = false } = {}) {
      const map = await readSnippetMap();
      const list = Array.from(map.values(), deepClone).filter((s) =>
        includeDeleted ? true : !s.deleted,
      );
      list.sort((a, b) => a.trigger.localeCompare(b.trigger));
      return list;
    },

    async getSnippet(id) {
      const map = await readSnippetMap();
      return map.has(id) ? deepClone(map.get(id)) : null;
    },

    async upsertSnippet(rawSnippet, { recordOutbox = true, nowMs = Date.now() } = {}) {
      const deviceId = await this.getOrCreateDeviceId();
      return takeTurns(async () => {
        const normalized = normalizeSnippet(rawSnippet, deviceId, nowMs);
        const res = await local.get([KEY_SNIPPETS, KEY_OUTBOX_IDS]);
        const map = new Map();
        for (const item of Array.isArray(res?.[KEY_SNIPPETS]) ? res[KEY_SNIPPETS] : []) {
          map.set(item.id, item);
        }
        const existing = map.get(normalized.id);
        if (existing && compareHlc(normalized.updated_at, existing.updated_at) < 0) {
          return { snippet: deepClone(existing), changed: false };
        }

        map.set(normalized.id, normalized);
        const updates = {};
        if (recordOutbox) {
          const ids = Array.isArray(res?.[KEY_OUTBOX_IDS]) ? [...res[KEY_OUTBOX_IDS]] : [];
          if (!ids.includes(normalized.id)) {
            ids.push(normalized.id);
          }
          updates[KEY_OUTBOX_IDS] = ids;
        }
        await writeSnippetMap(map, updates);
        return { snippet: deepClone(normalized), changed: true };
      });
    },

    async softDeleteSnippet(id, nowMs = Date.now()) {
      const deviceId = await this.getOrCreateDeviceId();
      return takeTurns(async () => {
        const res = await local.get([KEY_SNIPPETS, KEY_OUTBOX_IDS]);
        const map = new Map();
        for (const item of Array.isArray(res?.[KEY_SNIPPETS]) ? res[KEY_SNIPPETS] : []) {
          map.set(item.id, item);
        }
        const existing = map.get(id);
        if (!existing) {
          return null;
        }
        const next = {
          ...existing,
          deleted: true,
          updated_at: nextHlc(existing.updated_at, nowMs, deviceId),
        };
        map.set(id, next);
        const ids = Array.isArray(res?.[KEY_OUTBOX_IDS]) ? [...res[KEY_OUTBOX_IDS]] : [];
        if (!ids.includes(id)) {
          ids.push(id);
        }
        await writeSnippetMap(map, { [KEY_OUTBOX_IDS]: ids });
        return deepClone(next);
      });
    },

    async listConflicts() {
      const res = await local.get(KEY_CONFLICTS);
      const list = Array.isArray(res?.[KEY_CONFLICTS]) ? res[KEY_CONFLICTS] : [];
      const cloned = list.map(deepClone);
      cloned.sort((a, b) => Number(b.detected_at_ms) - Number(a.detected_at_ms));
      return cloned;
    },

    async restoreConflict(conflictIndexOrRecord, nowMs = Date.now()) {
      const record =
        typeof conflictIndexOrRecord === "number"
          ? (await this.listConflicts())[conflictIndexOrRecord]
          : conflictIndexOrRecord;
      if (!record) {
        throw new Error("Conflict record not found");
      }
      const existing = await this.getSnippet(record.snippet_id);
      if (!existing) {
        throw new Error("Target snippet no longer exists in vault");
      }
      const deviceId = await this.getOrCreateDeviceId();
      const restored = {
        ...existing,
        deleted: record.superseded_replacement === "[deleted]",
        replacement:
          record.superseded_replacement === "[deleted]"
            ? existing.replacement
            : record.superseded_replacement,
        updated_at: nextHlc(existing.updated_at, nowMs, deviceId),
      };
      await this.upsertSnippet(restored, { recordOutbox: true, nowMs });
      return restored;
    },

    async getPreferences() {
      const res = await local.get(KEY_PREFERENCES);
      if (res?.[KEY_PREFERENCES]) {
        return deepClone(res[KEY_PREFERENCES]);
      }
      const deviceId = await this.getOrCreateDeviceId();
      const created = createDefaultPreferences({ wall_ms: 0, counter: 0, device_id: deviceId });
      await local.set({ [KEY_PREFERENCES]: created });
      return created;
    },

    async savePreferences(prefs, { recordOutbox = true } = {}) {
      return takeTurns(async () => {
        const payload = { [KEY_PREFERENCES]: deepClone(prefs) };
        if (recordOutbox) {
          payload[KEY_PREFS_DIRTY] = true;
        }
        await local.set(payload);
        return deepClone(prefs);
      });
    },

    async getSyncMeta() {
      const res = await local.get(KEY_SYNC_META);
      return (
        deepClone(res?.[KEY_SYNC_META]) || {
          sync_epoch: 0,
          delta_counter: 0,
          account_sub_hash: null,
          e2ee_enabled: false,
          kdf_params: null,
          last_synced_at_ms: null,
          seen_delta_ids: [],
        }
      );
    },

    async saveSyncMeta(patch) {
      return takeTurns(async () => {
        const current = await this.getSyncMeta();
        const merged = { ...current, ...deepClone(patch) };
        await local.set({ [KEY_SYNC_META]: merged });
        return merged;
      });
    },

    async getPendingOutbox() {
      const res = await local.get([KEY_SNIPPETS, KEY_OUTBOX_IDS, KEY_PREFS_DIRTY]);
      const map = new Map();
      for (const item of Array.isArray(res?.[KEY_SNIPPETS]) ? res[KEY_SNIPPETS] : []) {
        map.set(item.id, item);
      }
      const ids = Array.isArray(res?.[KEY_OUTBOX_IDS]) ? res[KEY_OUTBOX_IDS] : [];
      const snippets = ids.map((id) => map.get(id)).filter(Boolean);
      return { ids, snippets, prefsDirty: Boolean(res?.[KEY_PREFS_DIRTY]) };
    },

    /** Removes what was uploaded from the outbox, unless it has been changed again since. */
    async markUploaded({ snippets, preferences }) {
      return takeTurns(async () => {
        const res = await local.get([KEY_SNIPPETS, KEY_OUTBOX_IDS, KEY_PREFERENCES, KEY_PREFS_DIRTY]);
        const current = new Map((res?.[KEY_SNIPPETS] ?? []).map((s) => [s.id, s.updated_at]));
        const uploaded = new Map(snippets.map((s) => [s.id, s.updated_at]));
        const isUploaded = (id) =>
          uploaded.has(id) && compareHlc(uploaded.get(id), current.get(id)) === 0;
        const arePrefsUploaded =
          preferences &&
          compareHlc(preferences.updated_at, res?.[KEY_PREFERENCES]?.updated_at) === 0;
        await local.set({
          [KEY_OUTBOX_IDS]: (res?.[KEY_OUTBOX_IDS] ?? []).filter((id) => !isUploaded(id)),
          [KEY_PREFS_DIRTY]: Boolean(res?.[KEY_PREFS_DIRTY]) && !arePrefsUploaded,
        });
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
      return {
        schema_version: 1,
        exported_at_ms: Date.now(),
        snippets: await this.listSnippets({ includeDeleted: true }),
        preferences: await this.getPreferences(),
      };
    },

    async importSnippetsMerge(
      incomingList,
      nowMs = Date.now(),
      { recordOutbox = true, pendingIds = null } = {},
    ) {
      const deviceId = await this.getOrCreateDeviceId();
      return takeTurns(async () => {
        const res = await local.get([KEY_SNIPPETS, KEY_CONFLICTS, KEY_OUTBOX_IDS]);
        const map = new Map();
        for (const item of Array.isArray(res?.[KEY_SNIPPETS]) ? res[KEY_SNIPPETS] : []) {
          map.set(item.id, item);
        }
        const conflicts = Array.isArray(res?.[KEY_CONFLICTS]) ? [...res[KEY_CONFLICTS]] : [];
        const outboxIds = Array.isArray(res?.[KEY_OUTBOX_IDS]) ? [...res[KEY_OUTBOX_IDS]] : [];

        let mergedCount = 0;
        const recordedConflicts = [];

        for (const raw of incomingList) {
          if (!isSnippet(raw)) {
            continue;
          }
          const normalized = normalizeSnippet(raw, deviceId, nowMs);
          const existing = map.get(normalized.id);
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
            map.set(winner.id, winner);
            mergedCount += 1;
            if (recordOutbox && !outboxIds.includes(winner.id)) {
              outboxIds.push(winner.id);
            }
          }
          if (isConcurrentCrossDeviceConflict) {
            conflicts.push(conflict);
            recordedConflicts.push(conflict);
          }
        }

        await writeSnippetMap(map, {
          [KEY_CONFLICTS]: conflicts,
          [KEY_OUTBOX_IDS]: outboxIds,
        });

        return { mergedCount, recordedConflicts };
      });
    },

    async wipeAllLocalData() {
      return takeTurns(async () => {
        await local.remove(ALL_LOCAL_KEYS);
        await session.remove(SESSION_KEY_AUTH);
      });
    },
  };
}
