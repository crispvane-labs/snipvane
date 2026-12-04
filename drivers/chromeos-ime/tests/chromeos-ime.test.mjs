import assert from "node:assert/strict";
import test from "node:test";

import { createChromeOsEngine } from "../../../apps/chromeos/src/chromeos-engine.js";
import {
  createChromeOsImeDriver,
  createMockChromeImeApi,
  isModifierShortcut,
  isSensitiveChromeOsContext,
} from "../src/ime-driver.js";

function dispatchChromeOsTyping(driver, imeApi, engineID, keyEvents, startMs = 100) {
  keyEvents.forEach((evt, idx) => {
    const keyData =
      typeof evt === "string"
        ? { type: "keydown", key: evt, requestId: `req_${startMs}_${idx}` }
        : { type: "keydown", requestId: `req_${startMs}_${idx}`, ...evt };

    const handled = driver.onKeyEvent(engineID, keyData);
    assert.equal(imeApi.handledRequests.get(keyData.requestId), handled);

    if (!handled && !isModifierShortcut(keyData)) {
      if (keyData.key === "Backspace") {
        imeApi.nativeBackspace();
      } else if (keyData.key === "Enter") {
        imeApi.typeNativeChar("\n");
      } else if (keyData.key === "Tab") {
        imeApi.typeNativeChar("\t");
      } else if (Array.from(keyData.key).length === 1) {
        imeApi.typeNativeChar(keyData.key);
      }
    }
  });
}

function makeSampleSnippets() {
  return [
    {
      id: "s1",
      trigger: ";btw",
      replacement: "by the way",
      boundary: "WordBoundary",
      case_mode: "PropagateCase",
      folder: "ChromeOS",
      tags: [],
      app_exclusions: [],
      platform_exclusions: [],
      enabled: true,
      deleted: false,
    },
    {
      id: "s2",
      trigger: ":ok",
      replacement: "Confirmed",
      boundary: "Immediate",
      case_mode: "Exact",
      folder: "ChromeOS",
      tags: [],
      app_exclusions: [],
      platform_exclusions: [],
      enabled: true,
      deleted: false,
    },
    {
      id: "s3",
      trigger: ";day",
      replacement: "Today {{date}} at {{time}}",
      boundary: "WordBoundary",
      case_mode: "Exact",
      folder: "ChromeOS",
      tags: [],
      app_exclusions: [],
      platform_exclusions: [],
      enabled: true,
      deleted: false,
    },
    {
      id: "s4",
      trigger: ";🚀",
      replacement: "Launched",
      boundary: "WordBoundary",
      case_mode: "Exact",
      folder: "ChromeOS",
      tags: [],
      app_exclusions: [],
      platform_exclusions: [],
      enabled: true,
      deleted: false,
    },
    {
      id: "s5",
      trigger: ";nochromeos",
      replacement: "Should never expand on ChromeOS",
      boundary: "WordBoundary",
      case_mode: "Exact",
      folder: "ChromeOS",
      tags: [],
      app_exclusions: [],
      platform_exclusions: ["ChromeOs"],
      enabled: true,
      deleted: false,
    },
  ];
}

test("ChromeOS IME driver handles WordBoundary, Immediate, PropagateCase, macros, emojis, and Undo", () => {
  const imeApi = createMockChromeImeApi();
  const engine = createChromeOsEngine({ platform: "ChromeOs" });
  engine.loadSnippets(makeSampleSnippets());

  let tick = 1000;
  const driver = createChromeOsImeDriver({
    imeApi,
    engine,
    nowFn: () => (tick += 20),
    dateTimeFn: () => ({ dateStr: "2026-12-04", timeStr: "14:25" }),
  });

  const engineId = "text_expander_chromeos_ime";
  driver.onActivate(engineId);
  driver.onFocus({ contextID: 42, type: "text" });

  // WordBoundary `;btw ` -> `by the way `, then immediate Backspace restores `;btw `.
  dispatchChromeOsTyping(driver, imeApi, engineId, [";", "b", "t", "w", " "], 100);
  assert.equal(imeApi.getText(), "by the way ");

  dispatchChromeOsTyping(driver, imeApi, engineId, ["Backspace"], 200);
  assert.equal(imeApi.getText(), ";btw ");

  // Reset field and check PropagateCase (`;Btw ` -> `By the way `).
  imeApi.setText("");
  driver.onReset(engineId);
  dispatchChromeOsTyping(driver, imeApi, engineId, [";", "B", "t", "w", " "], 300);
  assert.equal(imeApi.getText(), "By the way ");

  // Immediate trigger (`:ok`) expands on 'k' without requiring a trailing delimiter.
  imeApi.setText("");
  dispatchChromeOsTyping(driver, imeApi, engineId, [":", "o", "k"], 400);
  assert.equal(imeApi.getText(), "Confirmed");

  // Date/time macros expand cleanly.
  imeApi.setText("");
  dispatchChromeOsTyping(driver, imeApi, engineId, [" ", ";", "d", "a", "y", " "], 500);
  assert.equal(imeApi.getText(), " Today 2026-12-04 at 14:25 ");

  // UTF-16 surrogate pair emoji trigger (`;🚀 `) computes exact UTF-16 delete length (3 before space).
  imeApi.setText("");
  dispatchChromeOsTyping(driver, imeApi, engineId, [";", "🚀", " "], 600);
  assert.equal(imeApi.getText(), "Launched ");

  // ChromeOs platform exclusion is ignored.
  imeApi.setText("");
  dispatchChromeOsTyping(
    driver,
    imeApi,
    engineId,
    [";", "n", "o", "c", "h", "r", "o", "m", "e", "o", "s", " "],
    700,
  );
  assert.equal(imeApi.getText(), ";nochromeos ");
});

test("ChromeOS IME driver suppresses password/number/tel inputs, modifier shortcuts, and pauses cleanly", () => {
  assert.equal(isSensitiveChromeOsContext({ contextID: 1, type: "password" }), true);
  assert.equal(isSensitiveChromeOsContext({ contextID: 2, type: "number" }), true);
  assert.equal(isSensitiveChromeOsContext({ contextID: 3, type: "tel" }), true);
  assert.equal(isSensitiveChromeOsContext({ contextID: 4, type: "text" }), false);
  assert.equal(isSensitiveChromeOsContext(null), true);

  const imeApi = createMockChromeImeApi();
  const engine = createChromeOsEngine({ platform: "ChromeOs" });
  engine.loadSnippets(makeSampleSnippets());
  const driver = createChromeOsImeDriver({ imeApi, engine });

  const engineId = "text_expander_chromeos_ime";
  driver.onActivate(engineId);

  // Focus in password field disables expansion even if the user types `;btw `.
  driver.onFocus({ contextID: 9, type: "password", shouldDoLearning: false });
  dispatchChromeOsTyping(driver, imeApi, engineId, [";", "b", "t", "w", " "], 100);
  assert.equal(imeApi.getText(), ";btw ");

  // Switching to text field works; modifier shortcuts (`Ctrl+c`) reset buffer and pass through (`false`).
  imeApi.setText("");
  driver.onFocus({ contextID: 10, type: "text" });
  dispatchChromeOsTyping(
    driver,
    imeApi,
    engineId,
    [";", "b", { key: "c", ctrlKey: true }, "t", "w", " "],
    200,
  );
  assert.equal(imeApi.getText(), ";btw ");

  // ArrowLeft navigation resets buffer so staggered edits never stitch false triggers.
  imeApi.setText("");
  dispatchChromeOsTyping(
    driver,
    imeApi,
    engineId,
    [";", "b", "ArrowLeft", "t", "w", " "],
    300,
  );
  assert.equal(imeApi.getText(), ";btw ");

  // Pausing suppresses expansion and blurs clear context.
  imeApi.setText("");
  driver.setPaused(true);
  dispatchChromeOsTyping(driver, imeApi, engineId, [":", "o", "k"], 400);
  assert.equal(imeApi.getText(), ":ok");
  driver.onBlur(10);
  assert.equal(driver.getState().activeContextId, null);
});
