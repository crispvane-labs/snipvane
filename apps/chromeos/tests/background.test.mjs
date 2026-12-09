import assert from "node:assert/strict";
import fs from "node:fs";
import test from "node:test";

import { createChromeOsBackgroundController } from "../src/background.js";
import { createStorageArea } from "./fake-storage.mjs";

async function controllerWithSnippet() {
  const controller = createChromeOsBackgroundController({
    api: { storage: { local: createStorageArea(), session: createStorageArea() } },
  });
  await controller.handleRpc({ type: "upsertSnippet", snippet: { trigger: ";sig", replacement: "Regards" } });
  return controller;
}

async function activeTriggers(controller) {
  const snippets = await controller.handleRpc({ type: "listSnippets" });
  return snippets.filter((s) => !s.deleted).map((s) => s.trigger);
}

test("An import that is not a list of snippets keeps the snippets", async () => {
  const controller = await controllerWithSnippet();
  await assert.rejects(controller.handleRpc({ type: "importJson", snippets: { schema_version: 1 } }), /list of snippets/);
  assert.deepEqual(await activeTriggers(controller), [";sig"]);
});

test("An import with a snippet without a trigger keeps the snippets", async () => {
  const controller = await controllerWithSnippet();
  await assert.rejects(controller.handleRpc({ type: "importJson", snippets: [{ replacement: "Hello" }] }), /Trigger/);
  assert.deepEqual(await activeTriggers(controller), [";sig"]);
});

test("An imported snippet can be deleted", async () => {
  const controller = await controllerWithSnippet();
  await controller.handleRpc({ type: "importJson", snippets: [{ trigger: ";hi", replacement: "Hello" }] });
  const [imported] = await controller.handleRpc({ type: "listSnippets" });
  await controller.handleRpc({ type: "deleteSnippet", id: imported.id });
  assert.deepEqual(await activeTriggers(controller), []);
});

test("The store description does not promise sync, which this version does not have", () => {
  const manifest = JSON.parse(fs.readFileSync(new URL("../manifest.json", import.meta.url), "utf8"));
  assert.doesNotMatch(manifest.description, /sync/i);
  assert.ok(manifest.description.length <= 132);
});
