import { createDefaultKdfParams, hashAccountSub } from "./crypto.js";
import { nextHlc, normalizeSnippet, resolveSnippetLww } from "./storage.js";

export const MANIFEST_FILE_NAME = "manifest.json";
export const ACCOUNT_PREFS_FILE_NAME = "account_prefs.enc";
export const COMPACTION_DELTA_THRESHOLD = 50;

const DRIVE_FILES_API = "https://www.googleapis.com/drive/v3/files";
const DRIVE_UPLOAD_API = "https://www.googleapis.com/upload/drive/v3/files";

function sanitizeFileBytes(bytes) {
  return bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
}

/**
 * Browser / Node `fetch`-based Google Drive REST v3 transport scoped strictly to `appDataFolder`.
 */
export function createHttpDriveTransport(fetchImpl = globalThis.fetch) {
  if (typeof fetchImpl !== "function") {
    throw new Error("fetch implementation is required for HttpDriveTransport");
  }

  async function requestWithRetry(url, init, attempt = 0) {
    const response = await fetchImpl(url, init);
    if ((response.status === 429 || response.status >= 500) && attempt < 2) {
      const waitMs = 200 * 2 ** attempt;
      await new Promise((resolve) => setTimeout(resolve, waitMs));
      return requestWithRetry(url, init, attempt + 1);
    }
    return response;
  }

  return {
    async listAppDataFiles(accessToken) {
      const all = [];
      let pageToken = null;
      do {
        const url = new URL(DRIVE_FILES_API);
        url.searchParams.set("spaces", "appDataFolder");
        url.searchParams.set("fields", "nextPageToken,files(id,name,version,modifiedTime,size,trashed)");
        url.searchParams.set("pageSize", "1000");
        if (pageToken) {
          url.searchParams.set("pageToken", pageToken);
        }
        const res = await requestWithRetry(url.toString(), {
          method: "GET",
          headers: { Authorization: `Bearer ${accessToken}` },
        });
        if (!res.ok) {
          throw new Error(`Drive list files failed (${res.status})`);
        }
        const data = await res.json();
        for (const f of data.files || []) {
          if (!f.trashed) {
            all.push({
              id: f.id,
              name: f.name,
              version: f.version || "",
              modifiedTime: f.modifiedTime || "",
              size: Number(f.size || 0),
              etag: f.version || "",
            });
          }
        }
        pageToken = data.nextPageToken || null;
      } while (pageToken);

      return all;
    },

    async downloadFile(accessToken, fileId) {
      const url = `${DRIVE_FILES_API}/${encodeURIComponent(fileId)}?alt=media`;
      const res = await requestWithRetry(url, {
        method: "GET",
        headers: { Authorization: `Bearer ${accessToken}` },
      });
      if (res.status === 404) {
        const err = new Error(`Drive file not found: ${fileId}`);
        err.status = 404;
        throw err;
      }
      if (!res.ok) {
        throw new Error(`Drive download failed (${res.status})`);
      }
      const etag = res.headers?.get?.("ETag") || res.headers?.get?.("etag") || "";
      const buffer = await res.arrayBuffer();
      return { etag, bytes: new Uint8Array(buffer) };
    },

    async createAppDataFile(accessToken, name, mimeType, rawBytes) {
      const bytes = sanitizeFileBytes(rawBytes);
      const boundary = `txp_${Math.random().toString(16).slice(2)}`;
      const metaJson = JSON.stringify({
        name,
        parents: ["appDataFolder"],
        mimeType,
      });

      const head = new TextEncoder().encode(
        `--${boundary}\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n${metaJson}\r\n--${boundary}\r\nContent-Type: ${mimeType}\r\n\r\n`,
      );
      const tail = new TextEncoder().encode(`\r\n--${boundary}--\r\n`);
      const body = new Uint8Array(head.length + bytes.length + tail.length);
      body.set(head, 0);
      body.set(bytes, head.length);
      body.set(tail, head.length + bytes.length);

      const url = `${DRIVE_UPLOAD_API}?uploadType=multipart&fields=id,name,version,modifiedTime,size`;
      const res = await requestWithRetry(url, {
        method: "POST",
        headers: {
          Authorization: `Bearer ${accessToken}`,
          "Content-Type": `multipart/related; boundary=${boundary}`,
        },
        body,
      });
      if (!res.ok) {
        throw new Error(`Drive create file failed (${res.status})`);
      }
      const created = await res.json();
      const etag = res.headers?.get?.("ETag") || created.version || "";
      return {
        id: created.id,
        name: created.name,
        version: created.version || "",
        modifiedTime: created.modifiedTime || "",
        size: Number(created.size || bytes.length),
        etag,
      };
    },

    async updateFileIfMatch(accessToken, fileId, expectedEtag, mimeType, rawBytes) {
      const bytes = sanitizeFileBytes(rawBytes);
      const url = `${DRIVE_UPLOAD_API}/${encodeURIComponent(fileId)}?uploadType=media&fields=id,name,version,modifiedTime,size`;
      const headers = {
        Authorization: `Bearer ${accessToken}`,
        "Content-Type": mimeType,
      };
      if (expectedEtag) {
        headers["If-Match"] = expectedEtag;
      }
      const res = await requestWithRetry(url, {
        method: "PATCH",
        headers,
        body: bytes,
      });
      if (res.status === 412) {
        const err = new Error("Drive precondition failed (ETag conflict)");
        err.status = 412;
        throw err;
      }
      if (!res.ok) {
        throw new Error(`Drive update failed (${res.status})`);
      }
      const updated = await res.json();
      const etag = res.headers?.get?.("ETag") || updated.version || "";
      return {
        id: updated.id,
        name: updated.name,
        version: updated.version || "",
        modifiedTime: updated.modifiedTime || "",
        size: Number(updated.size || bytes.length),
        etag,
      };
    },

    async deleteFile(accessToken, fileId) {
      const url = `${DRIVE_FILES_API}/${encodeURIComponent(fileId)}`;
      const res = await requestWithRetry(url, {
        method: "DELETE",
        headers: { Authorization: `Bearer ${accessToken}` },
      });
      if (res.status === 404) {
        return;
      }
      if (!res.ok) {
        throw new Error(`Drive delete failed (${res.status})`);
      }
    },
  };
}

/**
 * In-memory Drive `appDataFolder` simulator with strict ETag enforcement for unit tests.
 */
export function createInMemoryDriveTransport() {
  const files = new Map();
  let nextId = 1;
  let nextEtag = 1;

  function makeMeta(entry) {
    return {
      id: entry.id,
      name: entry.name,
      version: String(entry.version),
      modifiedTime: entry.modifiedTime,
      size: entry.bytes.length,
      etag: entry.etag,
    };
  }

  return {
    async listAppDataFiles() {
      return Array.from(files.values(), makeMeta);
    },

    async downloadFile(_accessToken, fileId) {
      const entry = files.get(fileId);
      if (!entry) {
        const err = new Error(`File not found: ${fileId}`);
        err.status = 404;
        throw err;
      }
      return {
        etag: entry.etag,
        bytes: new Uint8Array(entry.bytes),
      };
    },

    async createAppDataFile(_accessToken, name, mimeType, rawBytes) {
      const id = `file_${nextId++}`;
      const etag = `etag_${nextEtag++}`;
      const entry = {
        id,
        name,
        mimeType,
        version: 1,
        etag,
        modifiedTime: new Date().toISOString(),
        bytes: new Uint8Array(sanitizeFileBytes(rawBytes)),
      };
      files.set(id, entry);
      return makeMeta(entry);
    },

    async updateFileIfMatch(_accessToken, fileId, expectedEtag, mimeType, rawBytes) {
      const entry = files.get(fileId);
      if (!entry) {
        const err = new Error(`File not found: ${fileId}`);
        err.status = 404;
        throw err;
      }
      if (expectedEtag && entry.etag !== expectedEtag) {
        const err = new Error("Precondition failed (stale ETag)");
        err.status = 412;
        throw err;
      }
      entry.mimeType = mimeType;
      entry.version += 1;
      entry.etag = `etag_${nextEtag++}`;
      entry.modifiedTime = new Date().toISOString();
      entry.bytes = new Uint8Array(sanitizeFileBytes(rawBytes));
      return makeMeta(entry);
    },

    async deleteFile(_accessToken, fileId) {
      files.delete(fileId);
    },
  };
}

/**
 * Multi-device E2EE Google Drive `appDataFolder` sync coordinator matching `core/sync`.
 */
export function createGoogleDriveSyncClient({
  store,
  transport,
  cryptoProvider,
  compactionThreshold = COMPACTION_DELTA_THRESHOLD,
}) {
  if (!store || !transport || !cryptoProvider) {
    throw new Error("store, transport, and cryptoProvider are required");
  }

  function decodeJsonPayload(bytes, keyBytes) {
    if (!keyBytes) {
      return JSON.parse(new TextDecoder().decode(bytes));
    }
    return cryptoProvider.decryptDriveJson(keyBytes, bytes);
  }

  function encodeJsonPayload(obj, keyBytes) {
    if (!keyBytes) {
      return new TextEncoder().encode(JSON.stringify(obj));
    }
    return cryptoProvider.encryptDriveJson(keyBytes, obj);
  }

  async function resolveKey(accessToken, accountSub, { passphrase = null, keyBytes = null, allowPlaintextForTests = false } = {}) {
    const subHash = await hashAccountSub(accountSub);
    const allFiles = await transport.listAppDataFiles(accessToken);
    const manifestMeta = allFiles.find((f) => f.name === MANIFEST_FILE_NAME) || null;

    if (!manifestMeta) {
      if (keyBytes) {
        return { key: keyBytes, kdfParams: null, subHash, allFiles, manifestMeta: null, manifest: null };
      }
      if (passphrase) {
        if (!cryptoProvider.hasWasmDriveE2ee) {
          throw new Error(
            "Rust Wasm E2EE module is required to initialize encrypted Drive sync",
          );
        }
        const kdfParams = createDefaultKdfParams();
        const derived = cryptoProvider.deriveDriveKey(passphrase, kdfParams);
        return { key: derived, kdfParams, subHash, allFiles, manifestMeta: null, manifest: null };
      }
      if (!allowPlaintextForTests) {
        throw new Error("E2EE passphrase is required to initialize Google Drive sync");
      }
      return { key: null, kdfParams: null, subHash, allFiles, manifestMeta: null, manifest: null };
    }

    const dl = await transport.downloadFile(accessToken, manifestMeta.id);
    const manifest = JSON.parse(new TextDecoder().decode(dl.bytes));
    if (manifest.account_sub_hash !== subHash) {
      throw new Error("Signed-in Google account does not match cloud vault manifest");
    }

    let resolvedKey = keyBytes;
    if (manifest.e2ee_enabled && !resolvedKey) {
      if (!passphrase) {
        throw new Error("E2EE passphrase required to unlock encrypted cloud vault");
      }
      if (!manifest.kdf_params) {
        throw new Error("Cloud manifest is missing Argon2id KDF parameters");
      }
      resolvedKey = cryptoProvider.deriveDriveKey(passphrase, manifest.kdf_params);
    }

    return {
      key: resolvedKey,
      kdfParams: manifest.kdf_params || null,
      subHash,
      allFiles,
      manifestMeta: { ...manifestMeta, etag: dl.etag || manifestMeta.etag },
      manifest,
    };
  }

  return {
    async syncOnce({
      accessToken,
      accountSub,
      passphrase = null,
      keyBytes = null,
      allowPlaintextForTests = false,
      nowMs = Date.now(),
      deviceLabel = "Web PWA",
    }) {
      const report = {
        pushedDeltas: 0,
        pulledDeltas: 0,
        mergedSnippets: 0,
        conflictsRecorded: 0,
        compacted: false,
        syncEpoch: 1,
      };

      const deviceId = await store.getOrCreateDeviceId();
      const ctx = await resolveKey(accessToken, accountSub, {
        passphrase,
        keyBytes,
        allowPlaintextForTests,
      });
      const activeKey = ctx.key;

      let manifest = ctx.manifest;
      let manifestFileId = ctx.manifestMeta?.id || null;
      let manifestEtag = ctx.manifestMeta?.etag || "";
      const isBootstrap = !manifest;

      if (isBootstrap) {
        manifest = {
          schema_version: 1,
          account_sub_hash: ctx.subHash,
          active_snapshot_id: null,
          sync_epoch: 1,
          e2ee_enabled: Boolean(activeKey),
          kdf_params: ctx.kdfParams,
          updated_at_ms: Math.trunc(nowMs),
        };
        const bytes = new TextEncoder().encode(JSON.stringify(manifest));
        const created = await transport.createAppDataFile(
          accessToken,
          MANIFEST_FILE_NAME,
          "application/json",
          bytes,
        );
        manifestFileId = created.id;
        manifestEtag = created.etag;
      }

      report.syncEpoch = manifest.sync_epoch;

      const outboxBeforePull = await store.getPendingOutbox();
      const pendingIds = new Set(outboxBeforePull.ids);

      // 1. Pull snapshot + deltas from Drive when joining or refreshing an existing vault.
      if (!isBootstrap) {
        if (manifest.active_snapshot_id) {
          try {
            const snapDl = await transport.downloadFile(accessToken, manifest.active_snapshot_id);
            const snap = decodeJsonPayload(snapDl.bytes, activeKey);
            if (Array.isArray(snap.snippets)) {
              const res = await store.importSnippetsMerge(snap.snippets, nowMs, {
                recordOutbox: false,
                pendingIds,
              });
              report.mergedSnippets += res.mergedCount;
              report.conflictsRecorded += res.recordedConflicts.length;
            }
          } catch (err) {
            if (err?.status !== 404) {
              throw err;
            }
          }
        }

        const prevMeta = await store.getSyncMeta();
        const seenDeltaIds = new Set(Array.isArray(prevMeta.seen_delta_ids) ? prevMeta.seen_delta_ids : []);
        const deltaFiles = ctx.allFiles
          .filter((f) => f.name.startsWith("delta_") && f.name.endsWith(".enc"))
          .sort((a, b) => a.name.localeCompare(b.name));

        const seenPrefix = `delta_${deviceId}_`;
        for (const df of deltaFiles) {
          if (df.name.startsWith(seenPrefix) || seenDeltaIds.has(df.id)) {
            continue;
          }
          const dl = await transport.downloadFile(accessToken, df.id);
          const batch = decodeJsonPayload(dl.bytes, activeKey);
          report.pulledDeltas += 1;
          seenDeltaIds.add(df.id);
          if (Array.isArray(batch.snippets)) {
            const res = await store.importSnippetsMerge(batch.snippets, nowMs, {
              recordOutbox: false,
              pendingIds,
            });
            report.mergedSnippets += res.mergedCount;
            report.conflictsRecorded += res.recordedConflicts.length;
          }
        }
        await store.saveSyncMeta({ seen_delta_ids: Array.from(seenDeltaIds) });
      }

      // 2. Push local outbox mutations as an encrypted immutable delta batch.
      const outbox = await store.getPendingOutbox();
      if (outbox.snippets.length > 0 || outbox.prefsDirty) {
        const prevMeta = await store.getSyncMeta();
        const counter = Number(prevMeta.delta_counter || 0) + 1;
        const prefs = await store.getPreferences();
        const accountPrefs = {
          account: {
            account_sub_hash: ctx.subHash,
            device_id: deviceId,
            device_label: deviceLabel,
            platform: "WebPwa",
            schema_version: 1,
            e2ee_enabled: Boolean(activeKey),
            updated_at: nextHlc(prefs.updated_at, nowMs, deviceId),
          },
          preferences: prefs,
        };

        const acctBytes = encodeJsonPayload(accountPrefs, activeKey);
        const existingAcct = ctx.allFiles.find((f) => f.name === ACCOUNT_PREFS_FILE_NAME);
        if (existingAcct) {
          await transport.updateFileIfMatch(
            accessToken,
            existingAcct.id,
            existingAcct.etag,
            "application/octet-stream",
            acctBytes,
          );
        } else {
          await transport.createAppDataFile(
            accessToken,
            ACCOUNT_PREFS_FILE_NAME,
            "application/octet-stream",
            acctBytes,
          );
        }

        const deltaName = `delta_${deviceId}_${Math.trunc(nowMs)}_${counter}.enc`;
        const batch = {
          device_id: deviceId,
          created_at_ms: Math.trunc(nowMs),
          snippets: outbox.snippets.map((s) => normalizeSnippet(s, deviceId, nowMs)),
          account_prefs: accountPrefs,
        };
        const deltaBytes = encodeJsonPayload(batch, activeKey);
        await transport.createAppDataFile(
          accessToken,
          deltaName,
          "application/octet-stream",
          deltaBytes,
        );
        await store.clearOutbox();
        await store.saveSyncMeta({ delta_counter: counter });
        report.pushedDeltas += 1;
      }

      // 3. Compact deltas into a fresh snapshot once threshold is reached.
      const latestFiles = await transport.listAppDataFiles(accessToken);
      const accumulatedDeltas = latestFiles.filter(
        (f) => f.name.startsWith("delta_") && f.name.endsWith(".enc"),
      );
      if (accumulatedDeltas.length > compactionThreshold) {
        await this.compactNow({
          accessToken,
          manifest,
          manifestFileId,
          manifestEtag,
          keyBytes: activeKey,
          deltaFiles: accumulatedDeltas,
          nowMs,
        });
        report.compacted = true;
        report.syncEpoch = manifest.sync_epoch;
      }

      await store.saveSyncMeta({
        sync_epoch: manifest.sync_epoch,
        account_sub_hash: ctx.subHash,
        e2ee_enabled: Boolean(activeKey),
        kdf_params: manifest.kdf_params || null,
        last_synced_at_ms: Math.trunc(nowMs),
      });

      return report;
    },

    async compactNow({
      accessToken,
      manifest = null,
      manifestFileId = null,
      manifestEtag = "",
      keyBytes = null,
      deltaFiles = null,
      accountSub = null,
      passphrase = null,
      nowMs = Date.now(),
    }) {
      let resolvedManifest = manifest;
      let resolvedManifestId = manifestFileId;
      let resolvedEtag = manifestEtag;
      let resolvedKey = keyBytes;
      let filesToCheck = deltaFiles;

      if (!resolvedManifest) {
        if (!accountSub) {
          throw new Error("accountSub is required for standalone compaction");
        }
        const ctx = await resolveKey(accessToken, accountSub, {
          passphrase,
          keyBytes,
          allowPlaintextForTests: !keyBytes && !passphrase,
        });
        resolvedManifest = ctx.manifest;
        resolvedManifestId = ctx.manifestMeta?.id;
        resolvedEtag = ctx.manifestMeta?.etag || "";
        resolvedKey = ctx.key;
        filesToCheck = ctx.allFiles.filter(
          (f) => f.name.startsWith("delta_") && f.name.endsWith(".enc"),
        );
      }

      if (!resolvedManifest || !resolvedManifestId) {
        return { compacted: false, syncEpoch: 0 };
      }

      const nextEpoch = Number(resolvedManifest.sync_epoch || 1) + 1;
      const allSnippets = await store.listSnippets({ includeDeleted: true });
      const snapshotPayload = {
        sync_epoch: nextEpoch,
        created_at_ms: Math.trunc(nowMs),
        snippets: allSnippets,
        account_prefs: null,
      };
      const snapBytes = encodeJsonPayload(snapshotPayload, resolvedKey);
      const snapFile = await transport.createAppDataFile(
        accessToken,
        `snapshot_${nextEpoch}.enc`,
        "application/octet-stream",
        snapBytes,
      );

      const previousSnapId = resolvedManifest.active_snapshot_id;
      resolvedManifest.sync_epoch = nextEpoch;
      resolvedManifest.active_snapshot_id = snapFile.id;
      resolvedManifest.updated_at_ms = Math.trunc(nowMs);

      const updatedMeta = await transport.updateFileIfMatch(
        accessToken,
        resolvedManifestId,
        resolvedEtag,
        "application/json",
        new TextEncoder().encode(JSON.stringify(resolvedManifest)),
      );

      for (const df of filesToCheck || []) {
        await transport.deleteFile(accessToken, df.id);
      }
      if (previousSnapId && previousSnapId !== snapFile.id) {
        await transport.deleteFile(accessToken, previousSnapId);
      }

      await store.saveSyncMeta({
        sync_epoch: nextEpoch,
        seen_delta_ids: [],
        last_synced_at_ms: Math.trunc(nowMs),
      });

      return { compacted: true, syncEpoch: nextEpoch, manifestEtag: updatedMeta.etag };
    },

    /**
     * Deletes all synced cloud files in `appDataFolder`, revokes OAuth tokens if supplied,
     * and wipes local IndexedDB/Memory vault state.
     */
    async deleteAccountAndCloudData({ accessToken = null, revokeFn = null } = {}) {
      if (accessToken) {
        const files = await transport.listAppDataFiles(accessToken);
        for (const f of files) {
          await transport.deleteFile(accessToken, f.id);
        }
        if (typeof revokeFn === "function") {
          await revokeFn(accessToken);
        }
      }
      await store.wipeAllLocalData();
      return { deletedCloudFiles: Boolean(accessToken), wipedLocalStore: true };
    },
  };
}
