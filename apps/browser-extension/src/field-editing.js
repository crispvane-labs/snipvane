/**
 * Decides which fields of a web page snippets may go into, and edits them. The content script uses this, and so does the
 * popup's Insert button, which runs only this file on sites that are not approved.
 */
(function () {
  const BLOCKED_INPUT_TYPES = new Set([
    "password",
    "hidden",
    "file",
    "checkbox",
    "radio",
    "submit",
    "button",
    "reset",
    "image",
  ]);
  /** The value of any other input has a format of its own, such as a number or a date. */
  const TEXT_INPUT_TYPES = new Set(["text", "search", "url", "tel", "email"]);

  const SENSITIVE_AUTOCOMPLETE_RE =
    /\b(password|new-password|current-password|one-time-code|cc-[a-z-]+)\b/i;
  const SENSITIVE_FIELD_ATTR_RE =
    /(password|passcode|passphrase|otp|2fa|mfa|cvv|cvc|card.?number|pin\b|secret|token|api.?key|private.?key|client.?secret|iban|routing.?number|bank.?account|tax.?id|\babn\b|\btfn\b)/i;

  const PROTECTED_ECOSYSTEM_CONTAINER_SELECTOR =
    "ins.adsbygoogle, [data-ad-client], [data-ad-slot], [id^='google_ads_'], ytd-ad-slot-renderer, ytd-promoted-sparkles-web-renderer, .video-ads, .ytp-ad-module";

  const graphemeSegmenter =
    typeof Intl !== "undefined" && typeof Intl.Segmenter === "function"
      ? new Intl.Segmenter(undefined, { granularity: "grapheme" })
      : null;

  /** True while this script changes a field itself, which also causes `input` events. */
  let isEditing = false;

  function splitGraphemes(text) {
    if (!text) {
      return [];
    }
    if (graphemeSegmenter) {
      return Array.from(graphemeSegmenter.segment(text), (part) => part.segment);
    }
    return Array.from(text);
  }

  function describeElement(el) {
    if (!el || el.nodeType !== 1) {
      return null;
    }
    return {
      tagName: el.tagName,
      type: el.type || "text",
      autocomplete: el.getAttribute("autocomplete") || "",
      name: el.getAttribute("name") || "",
      id: el.id || "",
      ariaLabel: el.getAttribute("aria-label") || "",
      placeholder: el.getAttribute("placeholder") || "",
      isContentEditable: Boolean(el.isContentEditable),
      insideProtectedContainer: Boolean(el.closest?.(PROTECTED_ECOSYSTEM_CONTAINER_SELECTOR)),
      readOnly: Boolean(el.readOnly),
      disabled: Boolean(el.disabled),
    };
  }

  /**
   * Returns `true` when an element appears to handle passwords, OTP codes, payment cards, or secrets.
   */
  function isSensitiveEditableElement(elDesc) {
    if (!elDesc) {
      return true;
    }
    const tag = String(elDesc.tagName || "").toUpperCase();
    const inputType = String(elDesc.type || "text").toLowerCase();
    if (tag === "INPUT" && BLOCKED_INPUT_TYPES.has(inputType)) {
      return true;
    }
    if (SENSITIVE_AUTOCOMPLETE_RE.test(String(elDesc.autocomplete || ""))) {
      return true;
    }
    const combinedAttrs = [
      elDesc.name || "",
      elDesc.id || "",
      elDesc.ariaLabel || "",
      elDesc.placeholder || "",
    ].join(" ");
    return SENSITIVE_FIELD_ATTR_RE.test(combinedAttrs);
  }

  /**
   * Allows only top-frame non-readonly text inputs, textareas, and contenteditable regions.
   */
  function isSupportedEditable(elDesc) {
    if (
      !elDesc ||
      elDesc.isTopFrame === false ||
      elDesc.insideProtectedContainer === true ||
      elDesc.disabled ||
      elDesc.readOnly ||
      isSensitiveEditableElement(elDesc)
    ) {
      return false;
    }
    const tag = String(elDesc.tagName || "").toUpperCase();
    if (tag === "INPUT") {
      return TEXT_INPUT_TYPES.has(String(elDesc.type || "text").toLowerCase());
    }
    return tag === "TEXTAREA" || Boolean(elDesc.isContentEditable);
  }

  /**
   * Replaces `deleteGraphemes` before `caretPos` with `insertText` and computes the updated caret index.
   */
  function applyTextReplacement(
    currentValue,
    caretPos,
    deleteGraphemes,
    insertText,
    cursorBackGraphemes = 0,
  ) {
    const safeValue = String(currentValue || "");
    const safeCaret = Math.max(0, Math.min(safeValue.length, Number(caretPos ?? safeValue.length)));
    const before = safeValue.slice(0, safeCaret);
    const after = safeValue.slice(safeCaret);

    const beforeGraphemes = splitGraphemes(before);
    const keptBefore = beforeGraphemes
      .slice(0, Math.max(0, beforeGraphemes.length - Math.max(0, deleteGraphemes)))
      .join("");

    const replacement = String(insertText || "");
    const insertedGraphemes = splitGraphemes(replacement);
    const tailCount = Math.max(0, Math.min(insertedGraphemes.length, cursorBackGraphemes));
    const tailTextLen = insertedGraphemes
      .slice(insertedGraphemes.length - tailCount)
      .join("").length;

    return {
      value: keptBefore + replacement + after,
      caretPos: keptBefore.length + replacement.length - tailTextLen,
    };
  }

  const isTextControl = (el) => el.tagName === "INPUT" || el.tagName === "TEXTAREA";

  /** Browsers keep a line break as a single character, and an input with a single line drops it. */
  function adaptLineBreaks(el, text) {
    return text.split(/\r\n?|\n/).join(el.tagName === "INPUT" ? " " : "\n");
  }

  function edit(change) {
    isEditing = true;
    try {
      change();
    } finally {
      isEditing = false;
    }
  }

  function writeTextControl(el, value, caretPos) {
    edit(() => {
      el.value = value;
      // Email fields neither say where the caret is nor let it be moved.
      if (el.selectionStart !== null) {
        el.setSelectionRange(caretPos, caretPos);
      }
      el.dispatchEvent(new Event("input", { bubbles: true }));
    });
  }

  function select(range) {
    const selection = window.getSelection();
    selection.removeAllRanges();
    selection.addRange(range.cloneRange());
  }

  /** Replaces the selection in a rich-text field, in a way that the editor of the page notices and can undo. */
  function writeRichText(text) {
    if (text) {
      document.execCommand("insertText", false, text);
    } else if (!window.getSelection().isCollapsed) {
      document.execCommand("delete");
    }
  }

  function moveBack(graphemes) {
    for (let i = 0; i < graphemes; i += 1) {
      window.getSelection().modify("move", "backward", "character");
    }
  }

  /** Remembers where the caret is now. When the answer of the extension arrives, there can be more text behind it. */
  function captureCaret(el) {
    if (isTextControl(el)) {
      return { el, before: el.value.slice(0, el.selectionStart ?? el.value.length) };
    }
    const selection = window.getSelection();
    return { el, range: selection?.rangeCount ? selection.getRangeAt(0).cloneRange() : null };
  }

  /**
   * Replaces the text before a caret, unless `isExpected` does not recognise it: the caret or the page may have changed
   * without the extension knowing. Returns whether it was replaced.
   */
  function replaceBefore(caret, { deleteGraphemes, isExpected, insertText, cursorBack = 0 }) {
    const { el, before, range } = caret;
    const text = adaptLineBreaks(el, insertText);
    if (isTextControl(el)) {
      const { value, selectionStart } = el;
      const graphemes = splitGraphemes(before);
      const typed = graphemes.slice(Math.max(0, graphemes.length - deleteGraphemes)).join("");
      if (!value.startsWith(before) || !isExpected(typed)) {
        return false;
      }
      const result = applyTextReplacement(value, before.length, deleteGraphemes, text, cursorBack);
      const hasTypedOn = selectionStart > before.length;
      writeTextControl(
        el,
        result.value,
        hasTypedOn ? selectionStart + result.value.length - value.length : result.caretPos,
      );
      return true;
    }

    const selection = window.getSelection();
    if (!range || !selection?.rangeCount) {
      return false;
    }
    let isReplaced = false;
    edit(() => {
      const current = selection.getRangeAt(0).cloneRange();
      const hasTypedOn = current.compareBoundaryPoints(Range.START_TO_START, range) > 0;
      select(range);
      for (let i = 0; i < deleteGraphemes; i += 1) {
        selection.modify("extend", "backward", "character");
      }
      isReplaced = isExpected(selection.toString());
      if (isReplaced) {
        writeRichText(text);
      }
      if (hasTypedOn || !isReplaced) {
        select(current);
      } else {
        moveBack(cursorBack);
      }
    });
    return isReplaced;
  }

  function insertAtSelection(el, insertText, cursorBack) {
    const text = adaptLineBreaks(el, insertText);
    if (isTextControl(el)) {
      const start = el.selectionStart ?? el.value.length;
      const rest = el.value.slice(0, start) + el.value.slice(el.selectionEnd ?? start);
      const result = applyTextReplacement(rest, start, 0, text, cursorBack);
      writeTextControl(el, result.value, result.caretPos);
    } else {
      edit(() => {
        writeRichText(text);
        moveBack(cursorBack);
      });
    }
  }

  const isSupportedField = (el) => isSupportedEditable(describeElement(el));
  const isSensitiveField = (el) => isSensitiveEditableElement(describeElement(el));

  (globalThis.browser ?? globalThis.chrome)?.runtime?.onMessage?.addListener(
    (message, _sender, sendResponse) => {
      if (message?.type !== "TXP_INSERT_TEXT") {
        return false;
      }
      const el = document.activeElement;
      if (isSupportedField(el)) {
        insertAtSelection(el, message.text || "", message.cursor_back_graphemes || 0);
        sendResponse({ inserted: true });
      } else {
        const reason = isSensitiveField(el)
          ? "Snippets are not inserted into fields for passwords, codes or payment details."
          : "Click into a text field on the page first.";
        sendResponse({ inserted: false, reason });
      }
      return false;
    },
  );

  globalThis.snipVaneFields = {
    PROTECTED_ECOSYSTEM_CONTAINER_SELECTOR,
    applyTextReplacement,
    captureCaret,
    isEditing: () => isEditing,
    isSensitiveEditableElement,
    isSensitiveField,
    isSupportedEditable,
    isSupportedField,
    replaceBefore,
    splitGraphemes,
  };
})();
