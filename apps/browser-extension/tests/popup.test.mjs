// Runs the real popup with a stand-in for the browser, and the real background.
import assert from "node:assert/strict";
import test from "node:test";

import { installGlobals, loadDocument, waitUntil } from "../../web-pwa/tests/fake-dom.mjs";
import { createBackgroundController } from "../src/background.js";
import { createMockBrowserApi } from "../src/browser-api.js";

let opened = 0;

async function openPopup(snippets = {}) {
  const api = createMockBrowserApi();
  const background = createBackgroundController({ api, wasmModule: null });
  for (const [trigger, replacement] of Object.entries(snippets)) {
    await background.handleMessage({ type: "UPSERT_SNIPPET", snippet: { trigger, replacement } });
  }
  // As in Firefox: a permission can only be asked for while a click is handled, and not after waiting for something.
  let isHandlingClick = false;
  const request = api.permissions.request;
  api.permissions.request = (permissions) =>
    isHandlingClick
      ? request(permissions)
      : Promise.reject(new Error("permissions.request may only be called from a user input handler"));
  const sender = { url: api.runtime.getURL("popup.html") };
  const copied = [];
  const document = loadDocument(new URL("../popup.html", import.meta.url));
  installGlobals({
    document,
    navigator: { clipboard: { writeText: async (text) => copied.push(text) } },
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
  await import(`../src/popup.js?open=${opened}`);
  const element = (id) => document.getElementById(id);
  await waitUntil(() => !element("toggle-site-btn").disabled);
  return {
    api,
    copied,
    element,
    status: () => element("popup-status").textContent,
    click(button) {
      isHandlingClick = true;
      const handled = button.click();
      isHandlingClick = false;
      return handled;
    },
  };
}

test("The switch for the site works in Firefox, which only allows a permission request at once", async () => {
  const popup = await openPopup();
  await popup.click(popup.element("toggle-site-btn"));
  assert.deepEqual([...popup.api._grantedOrigins], ["https://docs.example/*"], popup.status());
  await waitUntil(() => popup.element("toggle-site-btn").textContent === "Disable Auto-Expand");
  await popup.click(popup.element("toggle-site-btn"));
  assert.deepEqual([...popup.api._grantedOrigins], []);
});

test("Copy says so if a snippet cannot be expanded, and copies nothing", async () => {
  const popup = await openPopup({ ";loop": "{{snippet:;loop}}" });
  const item = popup.element("popup-snippet-list").children.find((li) => li.textContent.startsWith(";loop"));
  const copyButton = item.button("Copy");
  await popup.click(copyButton);
  assert.deepEqual(popup.copied, []);
  assert.match(popup.status(), /cannot be expanded/);
});
