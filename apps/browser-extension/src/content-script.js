(function () {
  if (globalThis.__TXP_CONTENT_INSTALLED__) {
    return;
  }
  if (typeof window === "undefined" || window.top !== window.self) {
    return;
  }
  globalThis.__TXP_CONTENT_INSTALLED__ = true;

  var runtimeApi = (globalThis.browser || globalThis.chrome).runtime;
  var BLOCKED_TYPES = {
    password: true,
    hidden: true,
    file: true,
    checkbox: true,
    radio: true,
    submit: true,
    button: true,
    reset: true,
    image: true,
  };
  var SENSITIVE_AC_RE = /\b(password|new-password|current-password|one-time-code|cc-[a-z-]+)\b/i;
  var SENSITIVE_ATTR_RE =
    /(password|passcode|passphrase|otp|2fa|mfa|cvv|cvc|card.?number|pin\b|secret|token|api.?key|private.?key|client.?secret|iban|routing.?number|bank.?account|tax.?id|\babn\b|\btfn\b)/i;
  var PROTECTED_CONTAINER_SELECTOR =
    "ins.adsbygoogle, [data-ad-client], [data-ad-slot], [id^='google_ads_'], ytd-ad-slot-renderer, ytd-promoted-sparkles-web-renderer, .video-ads, .ytp-ad-module";
  var segmenter =
    typeof Intl !== "undefined" && typeof Intl.Segmenter === "function"
      ? new Intl.Segmenter(undefined, { granularity: "grapheme" })
      : null;

  var isComposing = false;
  var suppressInput = false;

  function splitGraphemes(text) {
    if (!text) {
      return [];
    }
    if (segmenter) {
      return Array.from(segmenter.segment(text), function (part) {
        return part.segment;
      });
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
      insideProtectedContainer:
        typeof el.closest === "function" ? Boolean(el.closest(PROTECTED_CONTAINER_SELECTOR)) : false,
      readOnly: Boolean(el.readOnly),
      disabled: Boolean(el.disabled),
    };
  }

  function isSensitive(desc) {
    if (!desc) {
      return true;
    }
    var tag = String(desc.tagName || "").toUpperCase();
    var inputType = String(desc.type || "text").toLowerCase();
    if (tag === "INPUT" && BLOCKED_TYPES[inputType]) {
      return true;
    }
    if (SENSITIVE_AC_RE.test(desc.autocomplete || "")) {
      return true;
    }
    var combined = [desc.name, desc.id, desc.ariaLabel, desc.placeholder].join(" ");
    return SENSITIVE_ATTR_RE.test(combined);
  }

  function isSupported(el) {
    var desc = describeElement(el);
    if (!desc || desc.insideProtectedContainer || desc.disabled || desc.readOnly || isSensitive(desc)) {
      return false;
    }
    var tag = String(desc.tagName || "").toUpperCase();
    return tag === "INPUT" || tag === "TEXTAREA" || desc.isContentEditable;
  }

  function sendMessage(payload) {
    return new Promise(function (resolve) {
      try {
        var res = runtimeApi.sendMessage(payload, function (reply) {
          resolve(reply || null);
        });
        if (res && typeof res.then === "function") {
          res.then(resolve, function () {
            resolve(null);
          });
        }
      } catch (_err) {
        resolve(null);
      }
    });
  }

  function applyToInputElement(el, deleteGraphemes, insertText, cursorBackGraphemes) {
    var caret = typeof el.selectionStart === "number" ? el.selectionStart : el.value.length;
    var before = el.value.slice(0, caret);
    var after = el.value.slice(caret);
    var beforeGraphemes = splitGraphemes(before);
    var keptBefore = beforeGraphemes
      .slice(0, Math.max(0, beforeGraphemes.length - Math.max(0, deleteGraphemes)))
      .join("");
    var insertedGraphemes = splitGraphemes(insertText);
    var tailCount = Math.max(0, Math.min(insertedGraphemes.length, cursorBackGraphemes || 0));
    var tailLen = insertedGraphemes.slice(insertedGraphemes.length - tailCount).join("").length;

    suppressInput = true;
    try {
      el.value = keptBefore + insertText + after;
      var nextPos = keptBefore.length + insertText.length - tailLen;
      if (typeof el.setSelectionRange === "function") {
        el.setSelectionRange(nextPos, nextPos);
      }
      el.dispatchEvent(new Event("input", { bubbles: true }));
    } finally {
      suppressInput = false;
    }
  }

  function applyToContentEditable(deleteGraphemes, insertText) {
    var sel = window.getSelection();
    if (!sel || sel.rangeCount === 0) {
      return;
    }
    suppressInput = true;
    try {
      for (var i = 0; i < deleteGraphemes; i += 1) {
        sel.modify("extend", "backward", "character");
      }
      if (!sel.isCollapsed) {
        sel.deleteFromDocument();
      }
      if (typeof document.execCommand === "function") {
        document.execCommand("insertText", false, insertText);
      } else {
        var range = sel.getRangeAt(0);
        var node = document.createTextNode(insertText);
        range.insertNode(node);
        range.setStartAfter(node);
        range.collapse(true);
        sel.removeAllRanges();
        sel.addRange(range);
      }
    } finally {
      suppressInput = false;
    }
  }

  function applyAction(el, action) {
    if (!action) {
      return;
    }
    if (el.tagName === "INPUT" || el.tagName === "TEXTAREA") {
      applyToInputElement(
        el,
        action.delete_graphemes || 0,
        action.insert_text || "",
        action.cursor_back_graphemes || 0,
      );
    } else if (el.isContentEditable) {
      applyToContentEditable(action.delete_graphemes || 0, action.insert_text || "");
    }
  }

  async function processInsertedText(el, text) {
    var host = window.location.hostname || "";
    var chars = Array.from(text);
    for (var i = 0; i < chars.length; i += 1) {
      var reply = await sendMessage({
        type: "PROCESS_CHAR",
        ch: chars[i],
        hostname: host,
      });
      if (reply && reply.action) {
        applyAction(el, reply.action);
      }
    }
  }

  document.addEventListener(
    "focusin",
    function (event) {
      var desc = describeElement(event.target);
      sendMessage({
        type: "RESET_CONTEXT",
        hostname: window.location.hostname || "",
        secureField: isSensitive(desc),
      });
    },
    true,
  );

  document.addEventListener(
    "focusout",
    function () {
      sendMessage({
        type: "RESET_CONTEXT",
        hostname: window.location.hostname || "",
        secureField: false,
      });
    },
    true,
  );

  document.addEventListener(
    "keydown",
    function (event) {
      if (event.key === "Escape") {
        sendMessage({
          type: "RESET_CONTEXT",
          hostname: window.location.hostname || "",
          secureField: false,
        });
      }
    },
    true,
  );

  document.addEventListener(
    "compositionstart",
    function () {
      isComposing = true;
    },
    true,
  );

  document.addEventListener(
    "compositionend",
    function (event) {
      isComposing = false;
      var el = event.target;
      if (!isSupported(el) || !event.data) {
        return;
      }
      processInsertedText(el, event.data);
    },
    true,
  );

  document.addEventListener(
    "input",
    function (event) {
      if (suppressInput || isComposing || event.isComposing) {
        return;
      }
      var el = event.target;
      if (!isSupported(el)) {
        var desc = describeElement(el);
        if (isSensitive(desc)) {
          sendMessage({
            type: "RESET_CONTEXT",
            hostname: window.location.hostname || "",
            secureField: true,
          });
        }
        return;
      }

      if (event.inputType === "deleteContentBackward") {
        sendMessage({
          type: "PROCESS_BACKSPACE",
          hostname: window.location.hostname || "",
        }).then(function (reply) {
          if (reply && reply.undo) {
            applyAction(el, {
              delete_graphemes: reply.undo.delete_graphemes,
              insert_text: reply.undo.restore_text,
              cursor_back_graphemes: 0,
            });
          }
        });
        return;
      }

      var text =
        event.inputType === "insertLineBreak"
          ? "\n"
          : typeof event.data === "string"
            ? event.data
            : "";
      if (!text) {
        sendMessage({
          type: "RESET_CONTEXT",
          hostname: window.location.hostname || "",
          secureField: false,
        });
        return;
      }
      processInsertedText(el, text);
    },
    true,
  );

  if (runtimeApi && runtimeApi.onMessage) {
    runtimeApi.onMessage.addListener(function (msg, _sender, sendResponse) {
      if (!msg || msg.type !== "TXP_INSERT_TEXT") {
        return false;
      }
      var el = document.activeElement;
      if (!isSupported(el)) {
        sendResponse({ inserted: false, reason: "No supported non-sensitive field focused" });
        return false;
      }
      applyAction(el, {
        delete_graphemes: 0,
        insert_text: msg.text || "",
        cursor_back_graphemes: msg.cursor_back_graphemes || 0,
      });
      sendResponse({ inserted: true });
      return false;
    });
  }
})();
