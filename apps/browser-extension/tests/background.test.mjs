import assert from "node:assert/strict";
import fs from "node:fs";
import test from "node:test";

import { createBackgroundController } from "../src/background.js";
import { createMockBrowserApi } from "../src/browser-api.js";
import { createInMemoryDriveTransport } from "../src/drive-sync.js";
import { runLaunchWebAuthFlow } from "../src/oauth-flow.js";

const read = (path) => fs.readFileSync(new URL(`../${path}`, import.meta.url), "utf8");

test("Chrome and Firefox both find the background script", () => {
  const manifest = JSON.parse(read("manifest.json"));
  // Firefox has no service workers for extensions, and Chrome has accepted both entries together since version 121.
  assert.deepEqual(manifest.background.scripts, [manifest.background.service_worker]);
  assert.equal(manifest.minimum_chrome_version, "121");
  // The first version that knows `optional_host_permissions`.
  assert.equal(manifest.browser_specific_settings.gecko.strict_min_version, "128.0");
});

test("The service worker imports nothing while it runs, because browsers refuse that", () => {
  const seen = new Set();
  const visit = (file) => {
    if (seen.has(file)) {
      return;
    }
    seen.add(file);
    const source = read(file);
    assert.doesNotMatch(source, /\bimport\s*\(/, `${file} uses import()`);
    for (const [, path] of source.matchAll(/^import[^;]*? from "(\.[^"]+)";$/gms)) {
      visit(new URL(path, `file:///${file}`).pathname.slice(1));
    }
  };
  visit("src/background.js");
  assert.ok(seen.has("wasm/text_expander_wasm.js"), "The compiled module has to be among the imports");
});

test("An approved web page can report typing, but not read, change or delete the vault", async () => {
  const listeners = [];
  globalThis.browser = {
    ...createMockBrowserApi({ grantedOrigins: new Set(["https://docs.example/*"]) }),
    runtime: {
      getURL: (path) => `chrome-extension://snipvane/${path}`,
      onMessage: { addListener: (listener) => listeners.push(listener) },
    },
  };
  try {
    await import("../src/background.js?with-listeners");
  } finally {
    delete globalThis.browser;
  }
  const send = (message, url) =>
    new Promise((resolve) => listeners[0](message, { url, tab: { id: 1 } }, resolve));

  const webPage = "https://docs.example/";
  for (const type of ["GET_STATE", "EXPORT_VAULT", "EXPAND_TRIGGER", "DELETE_ACCOUNT_AND_DATA"]) {
    assert.equal((await send({ type, trigger: ";date" }, webPage)).ok, false, type);
  }
  for (const type of ["PROCESS_CHAR", "PROCESS_BACKSPACE", "RESET_CONTEXT"]) {
    assert.equal((await send({ type, ch: "a" }, webPage)).ok, true, type);
    assert.equal((await send({ type, ch: "a" }, "https://other.example/")).ok, false, type);
  }
  const ownPage = "chrome-extension://snipvane/options.html";
  assert.equal((await send({ type: "EXPORT_VAULT" }, ownPage)).ok, true);
});

test("Registering the content script several times at once ends with the approved sites", async () => {
  const grantedOrigins = new Set(["https://one.example/*"]);
  const api = createMockBrowserApi({ grantedOrigins });
  const background = createBackgroundController({ api, wasmModule: null });
  const calls = [background.syncContentScripts(), background.syncContentScripts()];
  grantedOrigins.add("https://two.example/*");
  calls.push(background.syncContentScripts());
  await Promise.all(calls);
  const [script] = await api.scripting.getRegisteredContentScripts();
  assert.deepEqual(script.matches, ["https://one.example/*", "https://two.example/*"]);
});

test("A sign-in without an ID token is refused", async () => {
  // All accounts would otherwise get the same name, and the check that a vault belongs to the account would mean nothing.
  const api = createMockBrowserApi({
    launchWebAuthFlowHandler: ({ url }) =>
      `https://mockext.chromiumapp.org/oauth2?code=c&state=${new URL(url).searchParams.get("state")}`,
  });
  const fetchImpl = async () => Response.json({ access_token: "token" });
  await assert.rejects(runLaunchWebAuthFlow({ api, clientId: "client", fetchImpl }), /ID token/);
});

test("The deletion says what it has deleted", async () => {
  const deleteEverything = async (sessionMap) => {
    const background = createBackgroundController({
      api: createMockBrowserApi({ sessionMap }),
      wasmModule: null,
      transport: createInMemoryDriveTransport(),
      fetchImpl: async () => new Response(null, { status: 400 }),
    });
    return background.handleMessage({ type: "DELETE_ACCOUNT_AND_DATA" });
  };
  const signedOut = await deleteEverything(new Map());
  assert.equal(signedOut.deletedCloudFiles, false);
  assert.equal(signedOut.revokedToken, false);

  const api = createMockBrowserApi();
  const { store } = createBackgroundController({ api, wasmModule: null });
  await store.setSessionAuth({ accessToken: "token", accountSub: "user" });
  const signedIn = await deleteEverything(api._sessionMap);
  assert.equal(signedIn.deletedCloudFiles, true);
  assert.equal(signedIn.revokedToken, false);
});
