// Syncs several devices through a simulated Google Drive, once with the extension's client and once with the PWA's. They
// have to behave alike, because the same account can use both.
import assert from "node:assert/strict";
import test from "node:test";

import * as pwaSync from "../../web-pwa/src/drive-sync.js";
import { createIndexedDbVaultStore } from "../../web-pwa/src/storage.js";
import { createFakeIndexedDb } from "../../web-pwa/tests/fake-indexeddb.mjs";
import { createMockBrowserApi } from "../src/browser-api.js";
import * as extensionSync from "../src/drive-sync.js";
import { createExtensionVaultStore, nextHlc, normalizeSnippet } from "../src/vault-store.js";

const CLIENTS = {
  Extension: {
    createDrive: extensionSync.createInMemoryDriveTransport,
    createClient: extensionSync.createExtensionDriveSyncClient,
    createStorage(localMap = new Map()) {
      return {
        store: createExtensionVaultStore(createMockBrowserApi({ localMap })),
        copy: () => this.createStorage(structuredClone(localMap)),
      };
    },
  },
  PWA: {
    createDrive: pwaSync.createInMemoryDriveTransport,
    createClient: pwaSync.createGoogleDriveSyncClient,
    createStorage(indexedDb = createFakeIndexedDb()) {
      return {
        store: createIndexedDbVaultStore(indexedDb),
        copy: () => this.createStorage(indexedDb.copy()),
      };
    },
  },
};

/** Stands in for the Wasm module. The text stays readable, but only who has the right key gets it back. */
const cryptoProvider = {
  hasWasmDriveE2ee: true,
  deriveDriveKey: (passphrase, { salt_b64 }) => `${passphrase}/${salt_b64}`,
  encryptDriveJson: (key, value) => new TextEncoder().encode(JSON.stringify({ key, value })),
  decryptDriveJson(key, bytes) {
    const box = JSON.parse(new TextDecoder().decode(bytes));
    if (box.key !== key) {
      throw new Error("Decryption failed");
    }
    return box.value;
  },
};

for (const [name, client] of Object.entries(CLIENTS)) {
  /** An installation with its own vault. The hooks run while it is syncing, to act at an inconvenient moment. */
  function createDevice(drive, { threshold = 50, storage = client.createStorage() } = {}) {
    const hooks = { afterList: null, afterUpload: null, beforeDownload: null };
    const runOnce = async (hook, ...args) => {
      const action = hooks[hook];
      hooks[hook] = null;
      await action?.(...args);
    };
    const transport = {
      ...drive,
      async listAppDataFiles(...args) {
        const files = await drive.listAppDataFiles(...args);
        await runOnce("afterList");
        return files;
      },
      async downloadFile(token, fileId) {
        if (fileId !== (await fileNamed(drive, "manifest.json"))?.id) {
          await runOnce("beforeDownload");
        }
        return drive.downloadFile(token, fileId);
      },
      async createAppDataFile(token, fileName, ...args) {
        const file = await drive.createAppDataFile(token, fileName, ...args);
        if (fileName.startsWith("delta_")) {
          await runOnce("afterUpload");
        }
        return file;
      },
    };
    const { store } = storage;
    const sync = client.createClient({
      store,
      transport,
      cryptoProvider,
      compactionThreshold: threshold,
    });
    const login = { accessToken: "token", accountSub: "user", passphrase: "secret" };
    return {
      storage,
      store,
      sync,
      hooks,
      /** Saves a snippet as the editor does. */
      async save(trigger, replacement, nowMs) {
        const deviceId = await store.getOrCreateDeviceId();
        const existing = await store.getSnippet(`id-${trigger}`);
        const updated_at = nextHlc(existing?.updated_at, nowMs, deviceId);
        await store.upsertSnippet(
          normalizeSnippet({ id: `id-${trigger}`, trigger, replacement, updated_at }, deviceId),
        );
      },
      syncNow: (nowMs, options) => sync.syncOnce({ ...login, nowMs, ...options }),
      compactNow: (nowMs) => sync.compactNow({ ...login, nowMs }),
      async content() {
        const snippets = await store.listSnippets();
        return snippets.map((s) => `${s.trigger}=${s.replacement}`).join(" ");
      },
    };
  }

  const fileNamed = async (drive, fileName) =>
    (await drive.listAppDataFiles("token")).find((file) => file.name === fileName);

  /** What somebody gets who signs in on one more device. */
  async function contentOnNewDevice(drive, nowMs) {
    const device = createDevice(drive);
    await device.syncNow(nowMs);
    return device.content();
  }

  test(`${name}: compaction keeps what another device uploads at the same time`, async () => {
    const drive = client.createDrive();
    const a = createDevice(drive, { threshold: 1 });
    const b = createDevice(drive);
    await a.save(";a", "from A", 100);
    await a.syncNow(110);
    await b.save(";b", "from B", 120);
    await a.save(";a", "from A again", 130);
    a.hooks.afterUpload = () => b.syncNow(140);
    const report = await a.syncNow(150);
    assert.equal(report.compacted, true);
    assert.equal(await contentOnNewDevice(drive, 160), ";a=from A again ;b=from B");
  });

  test(`${name}: the Compact button keeps what this device has not downloaded yet`, async () => {
    const drive = client.createDrive();
    const a = createDevice(drive);
    const b = createDevice(drive);
    await a.save(";a", "from A", 100);
    await a.syncNow(110);
    await b.save(";b", "from B", 120);
    await b.syncNow(130);
    const result = await a.compactNow(140);
    assert.equal(result.compacted, true);
    assert.equal(await contentOnNewDevice(drive, 150), ";a=from A ;b=from B");
    assert.equal(await a.content(), ";a=from A ;b=from B");
  });

  test(`${name}: an edit made during the upload is uploaded by the next sync`, async () => {
    const drive = client.createDrive();
    const a = createDevice(drive);
    await a.save(";a", "first", 100);
    a.hooks.afterUpload = async () => {
      await a.save(";a", "second", 105);
      await a.save(";b", "also new", 106);
    };
    await a.syncNow(110);
    await a.syncNow(120);
    assert.equal(await contentOnNewDevice(drive, 130), ";a=second ;b=also new");
    assert.deepEqual((await a.store.getPendingOutbox()).ids, []);
  });

  test(`${name}: preferences reach the other devices and are not overwritten by defaults`, async () => {
    const drive = client.createDrive();
    const a = createDevice(drive);
    const b = createDevice(drive);
    const c = createDevice(drive);
    const preferences = await a.store.getPreferences();
    await a.store.savePreferences({
      ...preferences,
      undo_on_backspace: false,
      updated_at: nextHlc(preferences.updated_at, 100, "device-a"),
    });
    await a.syncNow(110);
    await b.save(";b", "from B", 120);
    await b.syncNow(130);
    assert.equal((await b.store.getPreferences()).undo_on_backspace, false);
    await b.compactNow(140);
    await c.syncNow(150);
    assert.equal((await c.store.getPreferences()).undo_on_backspace, false);
  });

  test(`${name}: preferences changed on two devices at the same time do not stop the sync`, async () => {
    const drive = client.createDrive();
    const devices = [createDevice(drive), createDevice(drive)];
    const [a, b] = devices;
    const changePreferences = async ({ store }, sync_interval_minutes, nowMs) => {
      const preferences = await store.getPreferences();
      const updated_at = nextHlc(preferences.updated_at, nowMs, await store.getOrCreateDeviceId());
      await store.savePreferences({ ...preferences, sync_interval_minutes, updated_at });
    };
    await a.syncNow(100);
    await changePreferences(a, 10, 120);
    await changePreferences(b, 20, 110);
    a.hooks.afterList = () => b.syncNow(130);
    await a.syncNow(140);
    await b.syncNow(150);
    for (const device of devices) {
      assert.equal((await device.store.getPreferences()).sync_interval_minutes, 10);
    }
  });

  test(`${name}: a passphrase is refused if the synced data is not encrypted`, async () => {
    const drive = client.createDrive();
    const a = createDevice(drive);
    await a.syncNow(100, { passphrase: null, allowPlaintextForTests: true });
    const b = createDevice(drive);
    await b.save(";b", "private", 110);
    await assert.rejects(b.syncNow(120), /not encrypted/);
    for (const file of await drive.listAppDataFiles("token")) {
      const { bytes } = await drive.downloadFile("token", file.id);
      assert.ok(!new TextDecoder().decode(bytes).includes("private"));
    }
  });

  test(`${name}: a mistyped passphrase is noticed even if nothing has been synced yet`, async () => {
    const drive = client.createDrive();
    const a = createDevice(drive);
    await a.syncNow(100);
    const b = createDevice(drive);
    await b.save(";b", "from B", 110);
    await assert.rejects(b.syncNow(120, { passphrase: "secrte" }), /Decryption failed/);
    await b.syncNow(130);
    await a.syncNow(140);
    assert.equal(await a.content(), ";b=from B");
  });

  test(`${name}: a restored backup gets back what the device had uploaded since`, async () => {
    const drive = client.createDrive();
    const a = createDevice(drive);
    await a.save(";a", "old", 100);
    await a.syncNow(110);
    const backup = a.storage.copy();
    await a.save(";a", "new", 120);
    await a.syncNow(130);
    const restored = createDevice(drive, { storage: backup });
    await restored.syncNow(140);
    assert.equal(await restored.content(), ";a=new");
  });

  test(`${name}: files left without a manifest are still used, or else left alone`, async () => {
    const loseManifest = async (drive) =>
      drive.deleteFile("token", (await fileNamed(drive, "manifest.json")).id);

    const plain = client.createDrive();
    const withoutPassphrase = { passphrase: null, allowPlaintextForTests: true };
    const a = createDevice(plain);
    await a.save(";a", "from A", 100);
    await a.syncNow(110, withoutPassphrase);
    await loseManifest(plain);
    const b = createDevice(plain);
    await b.syncNow(120, withoutPassphrase);
    assert.equal(await b.content(), ";a=from A");

    // The key came from a random salt in the manifest. A new manifest would only add files that other devices cannot read.
    const encrypted = client.createDrive();
    const c = createDevice(encrypted);
    await c.save(";c", "from C", 100);
    await c.syncNow(110);
    await loseManifest(encrypted);
    await assert.rejects(createDevice(encrypted).syncNow(120), /Decryption failed/);
    assert.equal(await fileNamed(encrypted, "manifest.json"), undefined);
  });

  test(`${name}: a compaction by another device in the middle of a sync does no harm`, async () => {
    const drive = client.createDrive();
    const a = createDevice(drive);
    const b = createDevice(drive, { threshold: 0 });
    const c = createDevice(drive, { threshold: 0 });
    await a.save(";a", "from A", 100);
    await a.syncNow(110);
    await b.save(";b", "from B", 120);
    c.hooks.beforeDownload = () => b.syncNow(130);
    await c.syncNow(140);
    await c.syncNow(150);
    assert.equal(await c.content(), ";a=from A ;b=from B");
    assert.equal(await contentOnNewDevice(drive, 160), ";a=from A ;b=from B");
  });

  test(`${name}: two syncs started together do not create two vaults`, async () => {
    const drive = client.createDrive();
    const a = createDevice(drive);
    await a.save(";a", "from A", 100);
    let second;
    a.hooks.afterList = async () => {
      second = a.syncNow(111);
      await new Promise((resolve) => setTimeout(resolve, 50));
    };
    await a.syncNow(110);
    await second;
    const files = await drive.listAppDataFiles("token");
    assert.equal(files.filter((file) => file.name === "manifest.json").length, 1);
    assert.equal(files.filter((file) => file.name.startsWith("delta_")).length, 1);
    assert.equal(await contentOnNewDevice(drive, 120), ";a=from A");
  });

  test(`${name}: deleting everything clears this device even if the token cannot be revoked`, async () => {
    for (const revokeFn of [async () => false, async () => Promise.reject(new Error("offline"))]) {
      const drive = client.createDrive();
      const a = createDevice(drive);
      await a.save(";a", "from A", 100);
      await a.syncNow(110);
      const result = await a.sync.deleteAccountAndCloudData({ accessToken: "token", revokeFn });
      assert.equal(result.revokedToken, false);
      assert.equal(result.deletedCloudFiles, true);
      assert.deepEqual(await drive.listAppDataFiles("token"), []);
      assert.deepEqual(await a.store.listSnippets({ includeDeleted: true }), []);
    }
  });

  test(`${name}: an interrupted deletion leaves the manifest, so the rest can still be read`, async () => {
    const drive = client.createDrive();
    const a = createDevice(drive);
    await a.save(";a", "from A", 100);
    await a.syncNow(110);
    const { deleteFile } = drive;
    let deletions = 0;
    const failing = {
      ...drive,
      async deleteFile(...args) {
        deletions += 1;
        if (deletions > 1) {
          throw new Error("offline");
        }
        await deleteFile(...args);
      },
    };
    const sync = client.createClient({ store: a.store, transport: failing, cryptoProvider });
    await assert.rejects(sync.deleteAccountAndCloudData({ accessToken: "token" }), /offline/);
    assert.ok(await fileNamed(drive, "manifest.json"));
    assert.equal(await a.content(), ";a=from A");
  });

  test(`${name}: devices agree after any sequence of edits and syncs`, async () => {
    let seed = 7;
    const random = (limit) => {
      seed = (seed * 1_103_515_245 + 12_345) % 2_147_483_648;
      return Math.floor((seed / 2_147_483_648) * limit);
    };
    for (let round = 0; round < 25; round += 1) {
      const drive = client.createDrive();
      const devices = [1, 3, 50].map((threshold) => createDevice(drive, { threshold }));
      let nowMs = 1_000;
      const latest = new Map();
      for (let step = 0; step < 30; step += 1) {
        nowMs += 10;
        const device = devices[random(devices.length)];
        const trigger = `;${"abcd"[random(4)]}`;
        const action = random(6);
        if (action < 3) {
          await device.save(trigger, `text ${nowMs}`, nowMs);
          latest.set(trigger, `${trigger}=text ${nowMs}`);
        } else if (action === 3 && (await device.store.getSnippet(`id-${trigger}`))) {
          await device.store.softDeleteSnippet(`id-${trigger}`, nowMs);
          latest.delete(trigger);
        } else if (action === 4) {
          await device.compactNow(nowMs);
        } else {
          await device.syncNow(nowMs);
        }
      }
      const expected = [...latest.values()].sort().join(" ");
      for (const device of [...devices, ...devices]) {
        nowMs += 10;
        await device.syncNow(nowMs);
      }
      for (const device of devices) {
        assert.equal(await device.content(), expected, `round ${round}`);
      }
      assert.equal(await contentOnNewDevice(drive, nowMs + 10), expected, `round ${round}`);
    }
  });

  test(`${name}: changes made at the same time are all kept`, async () => {
    const device = createDevice(client.createDrive());
    await device.save(";a", "a", 100);
    await Promise.all([
      device.save(";b", "b", 110),
      device.save(";c", "c", 111),
      device.store.importSnippetsMerge([{ id: "d", trigger: ";d", replacement: "d" }], 112),
      device.store.softDeleteSnippet("id-;a", 113),
    ]);
    assert.equal(await device.content(), ";b=b ;c=c ;d=d");
    assert.equal((await device.store.getPendingOutbox()).snippets.length, 4);
  });

  test(`${name}: an imported backup brings back deleted snippets and skips what is not a snippet`, async () => {
    const device = createDevice(client.createDrive());
    await device.save(";a", "precious", 100);
    const backup = await device.store.exportVaultJson();
    await device.store.softDeleteSnippet("id-;a", 110);
    const result = await device.store.importSnippetsMerge([...backup.snippets, null, 5, {}], 120);
    assert.equal(result.mergedCount, 1);
    assert.equal(await device.content(), ";a=precious");
  });
}
