export const SENSITIVE_CHROMEOS_INPUT_TYPES = Object.freeze(["password", "number", "tel"]);

const RESET_NAVIGATION_KEYS = new Set([
  "Escape",
  "ArrowLeft",
  "ArrowRight",
  "ArrowUp",
  "ArrowDown",
  "Home",
  "End",
  "PageUp",
  "PageDown",
]);

/**
 * Returns `true` when ChromeOS `InputContext` represents a password, numeric, PIN, or null context
 * where keystroke buffering and replacement must be suppressed.
 */
export function isSensitiveChromeOsContext(context) {
  if (!context || context.contextID == null) {
    return true;
  }
  const kind = String(context.type || "").toLowerCase();
  if (SENSITIVE_CHROMEOS_INPUT_TYPES.includes(kind)) {
    return true;
  }
  if (context.shouldDoLearning === false && kind === "password") {
    return true;
  }
  return false;
}

/**
 * Returns `true` for OS / Quick Insert / clipboard shortcuts so ChromeOS shortcuts pass through untouched.
 */
export function isModifierShortcut(keyData) {
  return Boolean(keyData?.ctrlKey || keyData?.altKey || keyData?.metaKey);
}

function keyEventToChar(keyData) {
  const key = keyData?.key;
  if (!key) {
    return null;
  }
  if (key === "Enter") {
    return "\n";
  }
  if (key === "Tab") {
    return "\t";
  }
  if (Array.from(key).length === 1) {
    return key;
  }
  return null;
}

/**
 * Creates a self-contained ChromeOS `chrome.input.ime` event handler binding `engine` to `imeApi`.
 */
export function createChromeOsImeDriver({
  imeApi,
  engine,
  nowFn = () => Date.now(),
  dateTimeFn = null,
  onStateChange = null,
} = {}) {
  if (!imeApi || !engine) {
    throw new Error("imeApi and engine are required for ChromeOS IME driver");
  }

  let activeEngineId = null;
  let activeContextId = null;
  let secureField = false;
  let paused = false;

  function notifyState() {
    if (typeof onStateChange === "function") {
      onStateChange({ activeEngineId, activeContextId, secureField, paused });
    }
  }

  return {
    getState() {
      return { activeEngineId, activeContextId, secureField, paused };
    },

    setPaused(flag) {
      paused = Boolean(flag);
      engine.setPaused(paused);
      notifyState();
    },

    onActivate(engineID) {
      activeEngineId = engineID || null;
      engine.resetContext();
      notifyState();
    },

    onDeactivated(_engineID) {
      activeEngineId = null;
      activeContextId = null;
      engine.resetContext();
      notifyState();
    },

    onFocus(context) {
      activeContextId = context?.contextID ?? null;
      secureField = isSensitiveChromeOsContext(context);
      engine.setSecureField(secureField);
      if (secureField) {
        engine.resetContext();
      }
      notifyState();
    },

    onBlur(contextID) {
      if (activeContextId === contextID) {
        activeContextId = null;
      }
      engine.resetContext();
      notifyState();
    },

    onReset(_engineID) {
      engine.resetContext();
    },

    onKeyEvent(engineID, keyData) {
      const effectiveEngineId = engineID || activeEngineId || "text_expander_chromeos_ime";

      function finish(handled) {
        if (keyData?.requestId && typeof imeApi.keyEventHandled === "function") {
          imeApi.keyEventHandled(keyData.requestId, handled);
        }
        return handled;
      }

      if (!keyData || keyData.type !== "keydown") {
        return finish(false);
      }

      if (isModifierShortcut(keyData)) {
        engine.resetContext();
        return finish(false);
      }

      if (activeContextId == null || secureField || paused) {
        return finish(false);
      }

      if (RESET_NAVIGATION_KEYS.has(keyData.key)) {
        engine.resetContext();
        return finish(false);
      }

      if (keyData.key === "Backspace") {
        const undo = engine.processBackspace();
        if (!undo) {
          return finish(false);
        }
        const fullDeleteUtf16 =
          typeof undo.full_delete_utf16 === "number"
            ? undo.full_delete_utf16
            : Math.max(0, Number(undo.delete_graphemes || 0) + 1);
        if (fullDeleteUtf16 > 0) {
          imeApi.deleteSurroundingText({
            engineID: effectiveEngineId,
            contextID: activeContextId,
            offset: -fullDeleteUtf16,
            length: fullDeleteUtf16,
          });
        }
        if (undo.restore_text) {
          imeApi.commitText({
            contextID: activeContextId,
            text: undo.restore_text,
          });
        }
        return finish(true);
      }

      const ch = keyEventToChar(keyData);
      if (!ch) {
        return finish(false);
      }

      const nowMs = nowFn();
      const dtCtx = typeof dateTimeFn === "function" ? dateTimeFn(nowMs) : {};
      const action = engine.processChar(ch, {
        nowMs,
        dateStr: dtCtx?.dateStr,
        timeStr: dtCtx?.timeStr,
        clipboardText: null,
      });

      if (!action) {
        return finish(false);
      }

      const totalUtf16 =
        typeof action.delete_utf16 === "number"
          ? action.delete_utf16
          : Number(action.delete_graphemes || 0);
      const preDeleteUtf16 = Math.max(0, totalUtf16 - ch.length);
      if (preDeleteUtf16 > 0) {
        imeApi.deleteSurroundingText({
          engineID: effectiveEngineId,
          contextID: activeContextId,
          offset: -preDeleteUtf16,
          length: preDeleteUtf16,
        });
      }

      imeApi.commitText({
        contextID: activeContextId,
        text: action.insert_text,
      });

      return finish(true);
    },
  };
}

/**
 * In-memory `chrome.input.ime` simulator accurately tracking UTF-16 caret offsets and committed text.
 */
export function createMockChromeImeApi() {
  let buffer = "";
  let cursorUtf16 = 0;
  const calls = [];
  const handledRequests = new Map();

  return {
    calls,
    handledRequests,
    getText() {
      return buffer;
    },
    setText(nextText) {
      buffer = String(nextText || "");
      cursorUtf16 = buffer.length;
    },
    typeNativeChar(ch) {
      buffer = buffer.slice(0, cursorUtf16) + ch + buffer.slice(cursorUtf16);
      cursorUtf16 += ch.length;
    },
    nativeBackspace() {
      if (cursorUtf16 === 0) {
        return;
      }
      const before = Array.from(buffer.slice(0, cursorUtf16));
      before.pop();
      const newBefore = before.join("");
      buffer = newBefore + buffer.slice(cursorUtf16);
      cursorUtf16 = newBefore.length;
    },
    deleteSurroundingText({ engineID, contextID, offset, length }) {
      calls.push({ op: "deleteSurroundingText", engineID, contextID, offset, length });
      const start = Math.max(0, cursorUtf16 + offset);
      const end = Math.min(buffer.length, start + length);
      buffer = buffer.slice(0, start) + buffer.slice(end);
      cursorUtf16 = start;
    },
    commitText({ contextID, text }) {
      calls.push({ op: "commitText", contextID, text });
      buffer = buffer.slice(0, cursorUtf16) + text + buffer.slice(cursorUtf16);
      cursorUtf16 += text.length;
    },
    keyEventHandled(requestId, response) {
      handledRequests.set(requestId, response);
    },
  };
}
