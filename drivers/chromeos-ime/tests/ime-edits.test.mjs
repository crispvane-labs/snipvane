// Runs the same checks against both copies of the input method driver, which have to stay the same.
import assert from "node:assert/strict";
import test from "node:test";

import { createChromeOsEngine } from "../../../apps/chromeos/src/chromeos-engine.js";
import * as driverInApp from "../../../apps/chromeos/src/ime-driver.js";
import * as driverHere from "../src/ime-driver.js";

const SNIPPETS = [
  { id: "box", trigger: ";box", replacement: "[$|]", boundary: "Immediate" },
  { id: "sig", trigger: ";sig", replacement: "Regards", boundary: "WordBoundary" },
  { id: "loop", trigger: ";loop", replacement: "{{snippet:;loop}}", boundary: "WordBoundary" },
];

function setUp(driverModule) {
  const ime = driverModule.createMockChromeImeApi();
  const engine = createChromeOsEngine({ platform: "ChromeOs" });
  engine.loadSnippets(SNIPPETS);
  const driver = driverModule.createChromeOsImeDriver({ imeApi: ime, engine });
  driver.onActivate("snipvane_chromeos_ime");
  driver.onFocus({ contextID: 1, type: "text" });
  let requests = 0;
  // As in ChromeOS: a key that the input method does not handle is typed by the system.
  async function type(text) {
    for (const key of Array.from(text)) {
      const requestId = `r${(requests += 1)}`;
      const handled = driver.onKeyEvent("snipvane_chromeos_ime", { type: "keydown", key, requestId });
      assert.equal(ime.handledRequests.get(requestId), handled, `the answer for "${key}"`);
      if (!handled) {
        ime.typeNativeChar(key);
      }
      await new Promise((resolve) => setTimeout(resolve, 1));
    }
  }
  return { ime, type };
}

for (const [copy, driverModule] of [
  ["apps/chromeos", driverInApp],
  ["drivers/chromeos-ime", driverHere],
]) {
  test(`${copy}: $| leaves the caret where the snippet says`, async () => {
    const { ime, type } = setUp(driverModule);
    await type("a;box");
    await type("X");
    assert.equal(ime.getText(), "a[X]");
  });

  test(`${copy}: a snippet that cannot be expanded lets the key through, and typing goes on`, async () => {
    const { ime, type } = setUp(driverModule);
    await type(";loop ");
    assert.equal(ime.getText(), ";loop ");
    await type(";sig ");
    assert.equal(ime.getText(), ";loop Regards ");
  });
}
