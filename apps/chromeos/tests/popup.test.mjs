// Runs the real popup with a stand-in for the browser, and the real background.
import assert from "node:assert/strict";
import test from "node:test";

import { installGlobals, loadDocument, waitUntil } from "../../web-pwa/tests/fake-dom.mjs";
import { createChromeOsBackgroundController } from "../src/background.js";
import { createStorageArea } from "./fake-storage.mjs";

test("Copy says so if a snippet cannot be expanded, and copies nothing", async () => {
  const background = createChromeOsBackgroundController({
    api: { storage: { local: createStorageArea(), session: createStorageArea() } },
  });
  await background.handleRpc({ type: "upsertSnippet", snippet: { trigger: ";loop", replacement: "{{snippet:;loop}}" } });
  const copied = [];
  const document = loadDocument(new URL("../popup.html", import.meta.url));
  installGlobals({
    document,
    navigator: { clipboard: { writeText: async (text) => copied.push(text) } },
    chrome: {
      runtime: {
        openOptionsPage() {},
        sendMessage(message, reply) {
          background.handleRpc(message).then(
            (data) => reply({ ok: true, data }),
            (err) => reply({ ok: false, error: err.message }),
          );
        },
      },
    },
  });
  await import("../src/popup.js");
  await document.dispatch("DOMContentLoaded");
  const list = document.getElementById("chromeos-snippet-list");
  const status = document.getElementById("chromeos-popup-status");
  await waitUntil(() => list.children.length === 1 || status.textContent).catch(() => {});
  assert.equal(list.children.length, 1, status.textContent);
  await list.children[0].button("Copy").click();
  assert.deepEqual(copied, []);
  assert.match(document.getElementById("chromeos-popup-status").textContent, /cannot be expanded/);
});
