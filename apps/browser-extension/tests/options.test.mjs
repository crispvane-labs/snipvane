// Runs the real options page with a stand-in for the browser, and the real background.
import assert from "node:assert/strict";
import test from "node:test";

import { installGlobals, loadDocument, waitUntil } from "../../web-pwa/tests/fake-dom.mjs";
import { createBackgroundController } from "../src/background.js";
import { createMockBrowserApi } from "../src/browser-api.js";
import { createInMemoryDriveTransport } from "../src/drive-sync.js";

let opened = 0;

async function openOptions({ isSignedIn = false } = {}) {
  const api = createMockBrowserApi();
  const background = createBackgroundController({
    api,
    wasmModule: null,
    transport: createInMemoryDriveTransport(),
    fetchImpl: async () => new Response(null, { status: 200 }),
  });
  if (isSignedIn) {
    await background.store.setSessionAuth({ accessToken: "token", accountSub: "user" });
  }
  const sender = { url: api.runtime.getURL("options.html") };
  const document = loadDocument(new URL("../options.html", import.meta.url));
  installGlobals({
    document,
    browser: {
      ...api,
      runtime: {
        ...api.runtime,
        sendMessage: (message) =>
          background.handleRequest ? background.handleRequest(message, sender) : background.handleMessage(message),
      },
    },
  });
  opened += 1;
  await import(`../src/options.js?open=${opened}`);
  const element = (id) => document.getElementById(id);
  await waitUntil(() => element("opt-sync-readout").textContent.includes("device_id"));
  return {
    api,
    element,
    banner: () => element("opt-banner").textContent,
    triggers: () => element("opt-snippet-list").children.map((item) => item.children[0]?.children[0]?.textContent),
    async save(trigger, replacement) {
      element("opt-trigger").value = trigger;
      element("opt-replacement").value = replacement;
      await element("opt-snippet-form").dispatch("submit");
    },
  };
}

test("After a deletion, the page says what was deleted", async () => {
  const signedOut = await openOptions();
  await signedOut.element("opt-confirm-delete-btn").click();
  assert.match(signedOut.banner(), /Not signed in/);

  const signedIn = await openOptions({ isSignedIn: true });
  await signedIn.element("opt-confirm-delete-btn").click();
  assert.match(signedIn.banner(), /synced files in Google Drive/);
});

test("A snippet that cannot be saved is reported", async () => {
  const page = await openOptions();
  page.api.storage.local.set = async () => {
    throw new Error("QUOTA_BYTES quota exceeded");
  };
  await page.save(";sig", "Regards");
  assert.match(page.banner(), /QUOTA_BYTES/);
  assert.equal(page.element("opt-trigger").value, ";sig");
});

test("A trigger of spaces is refused", async () => {
  const page = await openOptions();
  const before = page.triggers();
  await page.save("   ", "text");
  assert.deepEqual(page.triggers(), before);
  assert.match(page.banner(), /trigger/i);
});

test("A file without snippets is not reported as imported", async () => {
  const page = await openOptions();
  page.element("opt-import-input").files = [{ text: async () => JSON.stringify({ something: "else" }) }];
  await page.element("opt-import-input").dispatch("change");
  assert.match(page.banner(), /Import failed/);
});
