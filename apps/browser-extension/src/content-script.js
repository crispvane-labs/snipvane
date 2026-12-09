/** Reports what is typed on approved sites to the background, and carries out the expansions that it answers with. */
(function () {
  if (globalThis.__TXP_CONTENT_INSTALLED__) {
    return;
  }
  if (typeof window === "undefined" || window.top !== window.self) {
    return;
  }
  globalThis.__TXP_CONTENT_INSTALLED__ = true;

  const { runtime } = globalThis.browser ?? globalThis.chrome;
  const fields = globalThis.snipVaneFields;

  /** Keys that move the caret, or that people press to start over. */
  const RESET_KEYS = new Set([
    "ArrowDown",
    "ArrowLeft",
    "ArrowRight",
    "ArrowUp",
    "End",
    "Escape",
    "Home",
    "PageDown",
    "PageUp",
  ]);

  let isComposing = false;
  /** Set when the site is switched off in the popup, which takes effect without reloading the page. */
  let isSwitchedOff = false;
  /** Whether the background knows something that was typed here. */
  let hasContext = false;
  /** The text of the last expansion, for Backspace to undo. */
  let lastExpansion = null;

  async function send(type, details = {}) {
    if (isSwitchedOff) {
      return null;
    }
    try {
      const reply = await runtime.sendMessage({
        type,
        hostname: window.location.hostname || "",
        ...details,
      });
      isSwitchedOff = reply?.isApproved === false;
      return reply;
    } catch {
      // The extension was updated or removed. The page has to be reloaded to use the new version.
      return null;
    }
  }

  function resetContext(secureField) {
    hasContext = false;
    send("RESET_CONTEXT", { secureField });
  }

  function forgetTyping() {
    if (hasContext) {
      resetContext(fields.isSensitiveField(document.activeElement));
    }
  }

  /** Triggers can be typed in another letter case, and rich-text fields keep spaces and line breaks in their own way. */
  function simplify(text) {
    return text.replace(/\s+/g, "").toLowerCase();
  }

  async function processText(el, text) {
    const caret = fields.captureCaret(el);
    hasContext = true;
    const reply = await send("PROCESS_CHAR", { ch: text });
    const action = reply?.action;
    if (!action) {
      return;
    }
    const isReplaced = fields.replaceBefore(caret, {
      deleteGraphemes: action.delete_graphemes,
      isExpected: (typed) => simplify(typed).startsWith(simplify(action.trigger)),
      insertText: action.insert_text,
      cursorBack: action.cursor_back_graphemes,
    });
    lastExpansion = isReplaced ? action.insert_text : null;
    if (!isReplaced) {
      forgetTyping();
    }
  }

  async function processBackspace(el) {
    const caret = fields.captureCaret(el);
    const reply = await send("PROCESS_BACKSPACE");
    const undo = reply?.undo;
    if (undo && lastExpansion !== null) {
      const remaining = fields.splitGraphemes(lastExpansion).slice(0, -1).join("");
      fields.replaceBefore(caret, {
        deleteGraphemes: undo.delete_graphemes,
        isExpected: (text) => simplify(text) === simplify(remaining),
        insertText: undo.restore_text,
      });
    }
    lastExpansion = null;
  }

  const listen = (type, listener) => document.addEventListener(type, listener, true);

  listen("focusin", (event) => resetContext(fields.isSensitiveField(event.target)));
  listen("focusout", () => resetContext(false));
  listen("pointerdown", forgetTyping);
  listen("keydown", (event) => {
    if (RESET_KEYS.has(event.key)) {
      forgetTyping();
    }
  });

  listen("compositionstart", () => {
    isComposing = true;
  });
  listen("compositionend", (event) => {
    isComposing = false;
    if (event.data && fields.isSupportedField(event.target)) {
      processText(event.target, event.data);
    }
  });

  listen("input", (event) => {
    if (fields.isEditing() || isComposing || event.isComposing) {
      return;
    }
    const el = event.target;
    if (!fields.isSupportedField(el)) {
      forgetTyping();
    } else if (event.inputType === "deleteContentBackward") {
      processBackspace(el);
    } else if (event.inputType === "insertLineBreak") {
      processText(el, "\n");
    } else if (event.inputType === "insertText" && event.data) {
      processText(el, event.data);
    } else if (event.inputType !== "insertCompositionText") {
      // Pasted or restored text was not typed. Firefox repeats the text of a composition here, which is already reported.
      forgetTyping();
    }
  });
})();
