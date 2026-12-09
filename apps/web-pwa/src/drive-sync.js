import { createDefaultKdfParams, hashAccountSub } from "./crypto.js";
import { nextHlc, normalizeSnippet } from "./storage.js";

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

  // Two syncs at once would upload everything twice, and on a new account they would create two vaults with different keys.
  let lastOperation = Promise.resolve();
  function oneAtATime(operation) {
    const result = lastOperation.then(operation);
    lastOperation = result.catch(() => {});
    return result;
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

  async function openRemoteVault(
    accessToken,
    accountSub,
    { passphrase, keyBytes, allowPlaintextForTests },
  ) {
    const subHash = await hashAccountSub(accountSub);
    const allFiles = await transport.listAppDataFiles(accessToken);
    const manifestFile = allFiles.find((f) => f.name === MANIFEST_FILE_NAME);

    if (!manifestFile) {
      const vault = { subHash, allFiles, manifest: null, manifestFile: null };
      if (keyBytes) {
        return { ...vault, key: keyBytes, kdfParams: null };
      }
      if (passphrase) {
        if (!cryptoProvider.hasWasmDriveE2ee) {
          throw new Error("Rust Wasm E2EE module is required to initialize encrypted Drive sync");
        }
        const kdfParams = createDefaultKdfParams();
        return { ...vault, key: cryptoProvider.deriveDriveKey(passphrase, kdfParams), kdfParams };
      }
      if (!allowPlaintextForTests) {
        throw new Error("E2EE passphrase is required to initialize Google Drive sync");
      }
      return { ...vault, key: null, kdfParams: null };
    }

    const dl = await transport.downloadFile(accessToken, manifestFile.id);
    const manifest = JSON.parse(new TextDecoder().decode(dl.bytes));
    if (manifest.account_sub_hash !== subHash) {
      throw new Error("Signed-in Google account does not match cloud vault manifest");
    }

    let key = keyBytes;
    if (manifest.e2ee_enabled && !key) {
      if (!passphrase) {
        throw new Error("E2EE passphrase required to unlock encrypted cloud vault");
      }
      if (!manifest.kdf_params) {
        throw new Error("Cloud manifest is missing Argon2id KDF parameters");
      }
      key = cryptoProvider.deriveDriveKey(passphrase, manifest.kdf_params);
    }
    if (!manifest.e2ee_enabled && (passphrase || keyBytes)) {
      throw new Error("A passphrase was given, but the data on Google Drive is not encrypted");
    }

    return {
      key,
      subHash,
      allFiles,
      manifest,
      manifestFile: { ...manifestFile, etag: dl.etag || manifestFile.etag },
    };
  }

  async function performSync({
    accessToken,
    accountSub,
    passphrase = null,
    keyBytes = null,
    allowPlaintextForTests = false,
    nowMs = Date.now(),
    deviceLabel = "Web PWA",
    alwaysCompact = false,
  }) {
    const report = {
      pushedDeltas: 0,
      pulledDeltas: 0,
      mergedSnippets: 0,
      conflictsRecorded: 0,
      compacted: false,
      syncEpoch: 0,
    };
    const deviceId = await store.getOrCreateDeviceId();
    const remote = await openRemoteVault(accessToken, accountSub, {
      passphrase,
      keyBytes,
      allowPlaintextForTests,
    });
    if (!remote.manifest && alwaysCompact) {
      return report;
    }
    const manifest = remote.manifest ?? {
      schema_version: 1,
      account_sub_hash: remote.subHash,
      active_snapshot_id: null,
      sync_epoch: 1,
      e2ee_enabled: Boolean(remote.key),
      kdf_params: remote.kdfParams,
      updated_at_ms: Math.trunc(nowMs),
    };
    report.syncEpoch = manifest.sync_epoch;

    // 1. Merge what the other devices have uploaded. This device's own files count too: after a restored backup, they can
    // be newer than the vault.
    const syncMeta = await store.getSyncMeta();
    const mergedDeltaIds = new Set(syncMeta.seen_delta_ids ?? []);
    const deltaFiles = remote.allFiles
      .filter((f) => f.name.startsWith("delta_") && f.name.endsWith(".enc"))
      .sort((a, b) => a.name.localeCompare(b.name));
    const accountPrefsFiles = remote.allFiles.filter((f) => f.name === ACCOUNT_PREFS_FILE_NAME);
    const pendingIds = new Set((await store.getPendingOutbox()).ids);

    // Another device can compact the files meanwhile. What is missing then is in its snapshot, for the next sync to merge.
    let isUpToDate = true;
    async function download(fileId) {
      try {
        const { bytes } = await transport.downloadFile(accessToken, fileId);
        return decodeJsonPayload(bytes, remote.key);
      } catch (err) {
        if (err?.status !== 404) {
          throw err;
        }
        isUpToDate = false;
        return null;
      }
    }
    async function merge(batch) {
      const { mergedCount, recordedConflicts } = await store.importSnippetsMerge(
        Array.isArray(batch?.snippets) ? batch.snippets : [],
        nowMs,
        { recordOutbox: false, pendingIds },
      );
      report.mergedSnippets += mergedCount;
      report.conflictsRecorded += recordedConflicts.length;
      await store.mergePreferences(batch?.account_prefs?.preferences);
    }

    if (manifest.active_snapshot_id) {
      await merge(await download(manifest.active_snapshot_id));
    }
    for (const file of accountPrefsFiles) {
      await merge({ account_prefs: await download(file.id) });
    }
    for (const file of deltaFiles) {
      if (mergedDeltaIds.has(file.id)) {
        continue;
      }
      const batch = await download(file.id);
      if (batch) {
        await merge(batch);
        mergedDeltaIds.add(file.id);
        report.pulledDeltas += 1;
      }
    }

    // A missing manifest is only replaced once the files that are there could be read. Another device may still know the
    // key parameters they were encrypted with.
    const manifestFile =
      remote.manifestFile ??
      (await transport.createAppDataFile(
        accessToken,
        MANIFEST_FILE_NAME,
        "application/json",
        new TextEncoder().encode(JSON.stringify(manifest)),
      ));

    // 2. Upload what was changed on this device.
    const outbox = await store.getPendingOutbox();
    const preferences = await store.getPreferences();
    const accountPrefs = {
      account: {
        account_sub_hash: remote.subHash,
        device_id: deviceId,
        device_label: deviceLabel,
        platform: "WebPwa",
        schema_version: 1,
        e2ee_enabled: Boolean(remote.key),
        updated_at: nextHlc(preferences.updated_at, nowMs, deviceId),
      },
      preferences,
    };
    // Even without changes, the first device uploads this file. Others notice a mistyped passphrase when they cannot read it.
    if (outbox.prefsDirty || accountPrefsFiles.length === 0) {
      await uploadAccountPrefs(accessToken, accountPrefsFiles[0], accountPrefs, remote.key);
    }

    const deltaIds = deltaFiles.map((f) => f.id);
    let deltaCounter = Number(syncMeta.delta_counter || 0);
    if (outbox.snippets.length > 0 || outbox.prefsDirty) {
      deltaCounter += 1;
      const batch = {
        device_id: deviceId,
        created_at_ms: Math.trunc(nowMs),
        snippets: outbox.snippets.map((s) => normalizeSnippet(s, deviceId, nowMs)),
        account_prefs: outbox.prefsDirty ? accountPrefs : null,
      };
      const deltaFile = await transport.createAppDataFile(
        accessToken,
        `delta_${deviceId}_${Math.trunc(nowMs)}_${deltaCounter}.enc`,
        "application/octet-stream",
        encodeJsonPayload(batch, remote.key),
      );
      deltaIds.push(deltaFile.id);
      mergedDeltaIds.add(deltaFile.id);
      await store.markUploaded({
        snippets: outbox.snippets,
        preferences: outbox.prefsDirty ? preferences : null,
      });
      report.pushedDeltas += 1;
    }

    // 3. Replace many deltas by one snapshot. Only those that are in this vault may go: others can arrive at any time.
    if (isUpToDate && (alwaysCompact || deltaIds.length > compactionThreshold)) {
      const snapshot = {
        sync_epoch: Number(manifest.sync_epoch || 1) + 1,
        created_at_ms: Math.trunc(nowMs),
        snippets: await store.listSnippets({ includeDeleted: true }),
        account_prefs: { ...accountPrefs, preferences: await store.getPreferences() },
      };
      report.compacted = await compact(accessToken, {
        manifest,
        manifestFile,
        snapshot,
        deltaIds,
        key: remote.key,
      });
      if (report.compacted) {
        report.syncEpoch = snapshot.sync_epoch;
        deltaIds.length = 0;
      }
    }

    await store.saveSyncMeta({
      sync_epoch: report.syncEpoch,
      delta_counter: deltaCounter,
      seen_delta_ids: deltaIds.filter((id) => mergedDeltaIds.has(id)),
      account_sub_hash: remote.subHash,
      e2ee_enabled: Boolean(remote.key),
      kdf_params: manifest.kdf_params || null,
      last_synced_at_ms: Math.trunc(nowMs),
    });
    return report;
  }

  async function uploadAccountPrefs(accessToken, existingFile, accountPrefs, key) {
    const bytes = encodeJsonPayload(accountPrefs, key);
    const mimeType = "application/octet-stream";
    if (!existingFile) {
      await transport.createAppDataFile(accessToken, ACCOUNT_PREFS_FILE_NAME, mimeType, bytes);
      return;
    }
    try {
      const { id, etag } = existingFile;
      await transport.updateFileIfMatch(accessToken, id, etag, mimeType, bytes);
    } catch (err) {
      // Another device has just changed the file. The delta contains the preferences too, so none of the two are lost.
      if (err?.status !== 412) {
        throw err;
      }
    }
  }

  /** Returns false if another device compacted first. Its snapshot counts, and the deltas stay for the next time. */
  async function compact(accessToken, { manifest, manifestFile, snapshot, deltaIds, key }) {
    const snapshotFile = await transport.createAppDataFile(
      accessToken,
      `snapshot_${snapshot.sync_epoch}.enc`,
      "application/octet-stream",
      encodeJsonPayload(snapshot, key),
    );
    const nextManifest = {
      ...manifest,
      sync_epoch: snapshot.sync_epoch,
      active_snapshot_id: snapshotFile.id,
      updated_at_ms: snapshot.created_at_ms,
    };
    let isCommitted = true;
    try {
      await transport.updateFileIfMatch(
        accessToken,
        manifestFile.id,
        manifestFile.etag,
        "application/json",
        new TextEncoder().encode(JSON.stringify(nextManifest)),
      );
    } catch (err) {
      if (err?.status !== 412) {
        throw err;
      }
      isCommitted = false;
    }
    const obsoleteIds = isCommitted ? [...deltaIds, manifest.active_snapshot_id] : [snapshotFile.id];
    for (const id of obsoleteIds.filter(Boolean)) {
      // A file that stays behind does no harm, because merging it again changes nothing.
      await transport.deleteFile(accessToken, id).catch(() => {});
    }
    return isCommitted;
  }

  return {
    syncOnce(options) {
      return oneAtATime(() => performSync(options));
    },

    /** Syncs, and then replaces the deltas by a snapshot however few there are. */
    compactNow(options) {
      return oneAtATime(async () => {
        const { compacted, syncEpoch } = await performSync({ ...options, alwaysCompact: true });
        return { compacted, syncEpoch };
      });
    },

    /**
     * Deletes the files on Google Drive, revokes the token and clears this device. If the files cannot be deleted, this
     * device keeps its data, so that the user can try again.
     */
    deleteAccountAndCloudData({ accessToken = null, revokeFn = null } = {}) {
      return oneAtATime(async () => {
        let revokedToken = false;
        if (accessToken) {
          const files = await transport.listAppDataFiles(accessToken);
          // Without the manifest, what is left after an interruption could not be decrypted any more, so it goes last.
          const isManifest = (f) => f.name === MANIFEST_FILE_NAME;
          for (const f of [...files.filter((f) => !isManifest(f)), ...files.filter(isManifest)]) {
            await transport.deleteFile(accessToken, f.id);
          }
          revokedToken = Boolean(await Promise.resolve(revokeFn?.(accessToken)).catch(() => false));
        }
        await store.wipeAllLocalData();
        return { deletedCloudFiles: Boolean(accessToken), revokedToken, wipedLocalStore: true };
      });
    },
  };
}
