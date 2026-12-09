// Runs the real `app.js` with a stand-in for the browser.
import assert from "node:assert/strict";
import test from "node:test";

import { createVaultStore } from "../src/storage.js";
import { installGlobals, loadDocument, waitUntil } from "./fake-dom.mjs";
import { createFakeIndexedDb } from "./fake-indexeddb.mjs";

const ID_TOKEN = `header.${Buffer.from(JSON.stringify({ sub: "user-1" })).toString("base64url")}.signature`;

/** Google's servers. The file list is empty, or not available. */
function createGoogle({ idToken = ID_TOKEN, isDriveAvailable = true } = {}) {
  const google = { isDriveAvailable, requests: [] };
  google.fetch = async (url, { method = "GET", body = "" } = {}) => {
    const { pathname } = new URL(url);
    google.requests.push(`${method} ${pathname}`);
    if (pathname === "/token") {
      assert.equal(new URLSearchParams(body).get("code"), "the-code");
      return Response.json({ access_token: "access", id_token: idToken });
    }
    if (pathname === "/revoke") {
      return new Response(null, { status: 200 });
    }
    return google.isDriveAvailable ? Response.json({ files: [] }) : new Response("down", { status: 503 });
  };
  return google;
}

let starts = 0;

/** Opens the app, either at its own address or with what Google adds to it after a sign-in. */
async function openApp({ search = "", google = createGoogle(), indexedDB = createFakeIndexedDb() } = {}) {
  const location = new URL(`https://snippets.example/app/${search}`);
  const values = new Map([
    ["txp_pkce_state", "the-state"],
    ["txp_pkce_verifier", "the-verifier"],
    ["txp_oauth_client_id", "the-client"],
  ]);
  const document = loadDocument(new URL("../index.html", import.meta.url));
  installGlobals({
    document,
    indexedDB,
    navigator: { clipboard: { writeText: async () => {} } },
    sessionStorage: {
      getItem: (key) => values.get(key) ?? null,
      setItem: (key, value) => values.set(key, value),
      removeItem: (key) => values.delete(key),
    },
    window: {
      location,
      fetch: google.fetch,
      history: { replaceState: (_state, _title, url) => (location.href = new URL(url, location).href) },
    },
  });
  starts += 1;
  await import(`../src/app.js?start=${starts}`);
  const element = (id) => document.getElementById(id);
  await waitUntil(() => element("sync-meta-readout").textContent.includes("device_id"));
  return {
    element,
    location,
    banner: () => element("status-banner").textContent,
    isSignedIn: () => element("sync-status-badge").textContent === "Sync: Signed In",
    async addSnippet(trigger, replacement, boundary = "WordBoundary") {
      element("snippet-trigger").value = trigger;
      element("snippet-replacement").value = replacement;
      element("snippet-boundary").value = boundary;
      await element("snippet-form").dispatch("submit");
    },
    async importSnippets(snippets) {
      element("import-json-input").files = [{ text: async () => JSON.stringify({ snippets }) }];
      await element("import-json-input").dispatch("change");
    },
    triggers: () => element("sandbox-trigger-select").children.map((option) => option.value),
  };
}

const signedInApp = (google) => openApp({ search: "?code=the-code&state=the-state", google });

test("Coming back from Google's page signs the user in", async () => {
  const app = await signedInApp();
  assert.equal(app.isSignedIn(), true, app.banner());
  // The code must not stay in the address, where it could be copied or bookmarked.
  assert.equal(app.location.search, "");
});

test("A sign-in with a wrong state, or without an ID token, is refused", async () => {
  const forged = await openApp({ search: "?code=the-code&state=something-else" });
  assert.equal(forged.isSignedIn(), false);
  assert.match(forged.banner(), /state mismatch/);
  const noIdToken = await signedInApp(createGoogle({ idToken: null }));
  assert.equal(noIdToken.isSignedIn(), false);
  assert.match(noIdToken.banner(), /ID token/);
});

test("A deletion that fails at Google can be repeated", async () => {
  const google = createGoogle({ isDriveAvailable: false });
  const app = await signedInApp(google);
  await app.element("confirm-delete-btn").click();
  assert.match(app.banner(), /error/);
  assert.equal(app.isSignedIn(), true);
  assert.deepEqual(app.triggers(), [";date", ";hello", ";meet"]);

  google.isDriveAvailable = true;
  await app.element("confirm-delete-btn").click();
  assert.deepEqual(google.requests.slice(-2), ["GET /drive/v3/files", "POST /revoke"]);
  assert.match(app.banner(), /Google Drive/);
  assert.equal(app.isSignedIn(), false);
  assert.deepEqual(app.triggers(), []);
});

test("The message after a deletion does not claim more than was deleted", async () => {
  const app = await openApp();
  await app.element("confirm-delete-btn").click();
  assert.deepEqual(app.triggers(), []);
  assert.match(app.banner(), /Not signed in/);
});

test("The sandbox expands what is typed, and Backspace brings the trigger back", async () => {
  const app = await openApp();
  await app.addSnippet(";sig", "Regards");
  const input = app.element("sandbox-input");
  await input.type("Hi ;sig ");
  assert.equal(input.value, "Hi Regards ");
  await input.pressBackspace();
  assert.equal(input.value, "Hi ;sig ");
});

test("The sandbox counts a line break once", async () => {
  const app = await openApp();
  // Other programs can write a line break as two characters into a file.
  await app.importSnippets([{ trigger: ";adr", replacement: "1 Main St\r\nSydney$|, NSW", boundary: "Immediate" }]);
  const input = app.element("sandbox-input");
  await input.type(";adr!");
  assert.equal(input.value, "1 Main St\nSydney!, NSW");
});

test("Text that arrives in one piece only expands if it ends with the trigger", async () => {
  const app = await openApp();
  await app.addSnippet(";sig", "Regards");
  const input = app.element("sandbox-input");
  await input.insertAtOnce("Hi ;sig ");
  assert.equal(input.value, "Hi Regards ");
  await input.insertAtOnce(";sig and more");
  assert.equal(input.value, "Hi Regards ;sig and more");
});

test("The sandbox notices that the caret was moved", async () => {
  const app = await openApp();
  await app.addSnippet(";sig", "Regards");
  const input = app.element("sandbox-input");
  await input.type("important ;si");
  input.moveCaret(5);
  await input.type("g ");
  assert.equal(input.value, "imporg tant ;si");

  input.value = "";
  await input.type("important ;sig ");
  input.moveCaret(9);
  await input.pressBackspace();
  assert.equal(input.value, "importan Regards ");
});

test("A snippet that contains itself is explained, and does not stop the app", async () => {
  const app = await openApp();
  await app.addSnippet(";loop", "{{snippet:;loop}}", "Immediate");
  app.element("vault-search").value = ";loop";
  await app.element("vault-search").dispatch("input");
  app.element("sandbox-trigger-select").value = ";loop";
  const input = app.element("sandbox-input");
  for (const action of [
    () => input.type("a;loop b"),
    () => app.element("snippet-list").button("Copy Expanded").click(),
    () => app.element("sandbox-direct-expand-btn").click(),
  ]) {
    app.element("status-banner").textContent = "";
    await action();
    assert.match(app.banner(), /cannot be expanded/, String(action));
    assert.equal(input.value, "a;loop b");
  }
});

test("The undo setting is kept, and other devices can see that it is new", async () => {
  const indexedDB = createFakeIndexedDb();
  const app = await openApp({ indexedDB });
  const before = await (await createVaultStore()).getPreferences();
  app.element("sandbox-undo-enabled").checked = false;
  await app.element("sandbox-undo-enabled").dispatch("change");
  const after = await (await createVaultStore()).getPreferences();
  assert.equal(after.undo_on_backspace, false);
  assert.ok(after.updated_at.wall_ms > before.updated_at.wall_ms);

  const reopened = await openApp({ indexedDB });
  assert.equal(reopened.element("sandbox-undo-enabled").checked, false);
});

test("A trigger of spaces is refused", async () => {
  const app = await openApp();
  await app.addSnippet("   ", "text");
  assert.deepEqual(app.triggers(), [";date", ";hello", ";meet"]);
  assert.match(app.banner(), /trigger/i);
});
