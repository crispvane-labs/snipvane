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

  /**
   * Moves the caret back over the text after `$|`. The keys are sent once the key event has been answered, because
   * ChromeOS only inserts committed text when the key event is done, and would otherwise move the caret first.
   */
  function moveCaretBack(graphemes) {
    const count = Number(graphemes) || 0;
    if (count <= 0 || typeof imeApi.sendKeyEvents !== "function") {
      return;
    }
    const contextID = activeContextId;
    const arrow = { key: "ArrowLeft", code: "ArrowLeft", keyCode: 37 };
    const keyData = [];
    for (let i = 0; i < count; i += 1) {
      keyData.push({ type: "keydown", ...arrow }, { type: "keyup", ...arrow });
    }
    setTimeout(() => {
      try {
        Promise.resolve(imeApi.sendKeyEvents({ contextID, keyData })).catch(() => {});
      } catch {
        // Then the caret stays after the snippet.
      }
    }, 0);
  }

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
      const effectiveEngineId = engineID || activeEngineId || "snipvane_chromeos_ime";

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
      let action;
      try {
        action = engine.processChar(ch, {
          nowMs,
          dateStr: dtCtx?.dateStr,
          timeStr: dtCtx?.timeStr,
          clipboardText: null,
        });
      } catch {
        // A snippet that cannot be expanded, such as one that includes itself: the key is typed as it is.
        engine.resetContext();
        return finish(false);
      }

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

      const handled = finish(true);
      moveCaretBack(action.cursor_back_graphemes);
      return handled;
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
    sendKeyEvents({ contextID, keyData }) {
      calls.push({ op: "sendKeyEvents", contextID, keyData });
      for (const key of keyData) {
        if (key.type === "keydown" && key.key === "ArrowLeft" && cursorUtf16 > 0) {
          const before = Array.from(new Intl.Segmenter().segment(buffer.slice(0, cursorUtf16)), (part) => part.segment);
          cursorUtf16 -= before.at(-1).length;
        }
      }
    },
  };
}
