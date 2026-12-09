export const DEFAULT_DELIMITER_CHARS = " \t\n.,;:!?()[]{}\"'/";
export const MAX_MACRO_DEPTH = 5;
// Snippets that contain each other several times grow quickly, and the text is built while the user is typing.
const MAX_NESTED_REFERENCES = 1000;
const MAX_EXPANDED_LENGTH = 4 * 1024 * 1024;
const MAX_RING_BUFFER_GRAPHEMES = 64;
const CURSOR_TOKEN = "$|";

const graphemeSegmenter =
  typeof Intl !== "undefined" && typeof Intl.Segmenter === "function"
    ? new Intl.Segmenter(undefined, { granularity: "grapheme" })
    : null;

export function splitGraphemes(text) {
  if (!text) {
    return [];
  }
  if (graphemeSegmenter) {
    return Array.from(graphemeSegmenter.segment(text), (part) => part.segment);
  }
  return Array.from(text);
}

function normalizePlatformKey(name) {
  return String(name || "Unknown")
    .trim()
    .replace(/[\s_-]/g, "")
    .toLowerCase();
}

function isLetter(ch) {
  return /\p{L}/u.test(ch);
}

function isWhitespaceChar(ch) {
  return /\s/u.test(ch);
}

function isPrecededByBoundary(prefix, delimiterChars) {
  const graphemes = splitGraphemes(prefix);
  if (graphemes.length === 0) {
    return true;
  }
  const prev = graphemes[graphemes.length - 1];
  return isWhitespaceChar(prev) || delimiterChars.includes(prev);
}

function isPrecededByWhitespaceOrStart(prefix) {
  const graphemes = splitGraphemes(prefix);
  if (graphemes.length === 0) {
    return true;
  }
  return isWhitespaceChar(graphemes[graphemes.length - 1]);
}

function matchSuffix(haystack, trigger, caseMode) {
  if (caseMode === "Exact") {
    if (!haystack.endsWith(trigger)) {
      return null;
    }
    return {
      prefix: haystack.slice(0, haystack.length - trigger.length),
      matchedRaw: trigger,
    };
  }

  const trigChars = Array.from(trigger);
  const hayChars = Array.from(haystack);
  if (hayChars.length < trigChars.length) {
    return null;
  }
  const splitIdx = hayChars.length - trigChars.length;
  const candidate = hayChars.slice(splitIdx).join("");
  if (candidate.toLowerCase() !== trigger.toLowerCase()) {
    return null;
  }
  return {
    prefix: hayChars.slice(0, splitIdx).join(""),
    matchedRaw: candidate,
  };
}

function applyCaseMode(rendered, typedTrigger, caseMode) {
  if (caseMode !== "PropagateCase") {
    return;
  }
  const letters = Array.from(typedTrigger).filter(isLetter);
  const isUpper = (ch) => ch === ch.toUpperCase() && ch !== ch.toLowerCase();
  if (letters.length > 1 && letters.every(isUpper)) {
    rendered.beforeCaret = rendered.beforeCaret.toUpperCase();
    rendered.afterCaret = rendered.afterCaret?.toUpperCase() ?? null;
  } else if (letters.length > 0 && isUpper(letters[0])) {
    const part = rendered.beforeCaret || !rendered.afterCaret ? "beforeCaret" : "afterCaret";
    const [first = ""] = rendered[part];
    rendered[part] = first.toUpperCase() + rendered[part].slice(first.length);
  }
}

export function formatLocalDate(now = new Date()) {
  const year = now.getFullYear();
  const month = String(now.getMonth() + 1).padStart(2, "0");
  const day = String(now.getDate()).padStart(2, "0");
  return `${year}-${month}-${day}`;
}

export function formatLocalTime(now = new Date()) {
  const hours = String(now.getHours()).padStart(2, "0");
  const minutes = String(now.getMinutes()).padStart(2, "0");
  return `${hours}:${minutes}`;
}

/**
 * Fills in the macros of a replacement. The result is split where `$|` puts the caret. Without one, `afterCaret` is null
 * and the caret stays at the end.
 */
function renderReplacement(template, ctx, snippetsByTrigger) {
  const rendered = { beforeCaret: "", afterCaret: null };
  const openTriggers = [];
  let nestedReferences = 0;

  /** Adds text as it is. In text from the clipboard, `$|` means nothing. */
  function push(text) {
    const length = rendered.beforeCaret.length + (rendered.afterCaret?.length ?? 0) + text.length;
    if (length > MAX_EXPANDED_LENGTH) {
      throw new Error("The expanded text is too large");
    }
    rendered[rendered.afterCaret === null ? "beforeCaret" : "afterCaret"] += text;
  }

  /** Adds text written in a snippet. The first `$|` places the caret, and any others are dropped. */
  function pushTemplateText(text) {
    text.split(CURSOR_TOKEN).forEach((part, index) => {
      if (index > 0) {
        rendered.afterCaret ??= "";
      }
      push(part);
    });
  }

  function expandNested(trigger, tag) {
    if (openTriggers.length >= MAX_MACRO_DEPTH || openTriggers.includes(trigger)) {
      throw new Error(`Macro recursion limit (${MAX_MACRO_DEPTH}) hit for '${trigger}'`);
    }
    nestedReferences += 1;
    if (nestedReferences > MAX_NESTED_REFERENCES) {
      throw new Error("The expanded text is too large");
    }
    if (!snippetsByTrigger.has(trigger)) {
      pushTemplateText(tag);
      return;
    }
    openTriggers.push(trigger);
    expand(snippetsByTrigger.get(trigger));
    openTriggers.pop();
  }

  function expand(input) {
    let cursor = 0;
    while (true) {
      const start = input.indexOf("{{", cursor);
      const end = start === -1 ? -1 : input.indexOf("}}", start + 2);
      if (end === -1) {
        pushTemplateText(input.slice(cursor));
        return;
      }
      pushTemplateText(input.slice(cursor, start));
      cursor = end + 2;

      const token = input.slice(start + 2, end).trim();
      if (token === "date") {
        push(ctx.dateStr);
      } else if (token === "time") {
        push(ctx.timeStr);
      } else if (token === "clipboard") {
        push(ctx.clipboardText ?? "");
      } else if (token.startsWith("snippet:")) {
        expandNested(token.slice("snippet:".length).trim(), input.slice(start, cursor));
      } else {
        pushTemplateText(input.slice(start, cursor));
      }
    }
  }

  expand(template);
  return rendered;
}

function toExpandedOutput({ beforeCaret, afterCaret }) {
  return {
    text: beforeCaret + (afterCaret ?? ""),
    cursor_back_graphemes: splitGraphemes(afterCaret).length,
  };
}

/**
 * ChromeOS `TriggerEngine` adapter supporting compiled Rust `WasmTriggerEngine("ChromeOs")`
 * with a deterministic JS parity fallback and exact UTF-16 lengths for `deleteSurroundingText`.
 */
export function createChromeOsEngine({
  wasmModule = null,
  platform = "ChromeOs",
  preferences = null,
} = {}) {
  const wasmEngine =
    wasmModule && typeof wasmModule.WasmTriggerEngine === "function"
      ? new wasmModule.WasmTriggerEngine(platform)
      : null;

  let currentPlatform = normalizePlatformKey(platform);
  let activeApp = null;
  let paused = false;
  let secureField = false;
  let currentPrefs = preferences || {
    undo_on_backspace: true,
    global_app_exclusions: [],
    delimiter_chars: DEFAULT_DELIMITER_CHARS,
  };
  if (preferences && typeof wasmEngine?.set_preferences_json === "function") {
    wasmEngine.set_preferences_json(JSON.stringify(preferences));
  }
  let snippets = [];
  let snippetsByTrigger = new Map();
  let ringBuffer = [];
  let lastUndo = null;

  function isGlobalAppExcluded() {
    if (!activeApp) {
      return false;
    }
    const target = activeApp.toLowerCase();
    return (currentPrefs.global_app_exclusions || []).some(
      (entry) => String(entry).toLowerCase() === target,
    );
  }

  function isSnippetExcluded(snippet) {
    if (currentPlatform && currentPlatform !== "unknown") {
      const excludedPlatforms = (snippet.platform_exclusions || []).map(normalizePlatformKey);
      if (excludedPlatforms.includes(currentPlatform)) {
        return true;
      }
    }
    if (activeApp) {
      const target = activeApp.toLowerCase();
      if ((snippet.app_exclusions || []).some((app) => String(app).toLowerCase() === target)) {
        return true;
      }
    }
    return false;
  }

  function isAvailable(snippet) {
    return snippet.enabled !== false && !snippet.deleted && !isSnippetExcluded(snippet);
  }

  /**
   * Finds the snippet completed by the last character. The longest trigger wins. Between triggers of the same length, the
   * one spelled exactly as typed beats one that only matches when case is ignored.
   */
  function findMatch() {
    const delimiters = currentPrefs.delimiter_chars ?? DEFAULT_DELIMITER_CHARS;
    const last = ringBuffer[ringBuffer.length - 1];
    const typed = ringBuffer.join("");
    const typedBeforeLast = typed.slice(0, typed.length - last.length);

    let best = null;
    for (const snippet of snippets) {
      if (best && Array.from(snippet.trigger).length < Array.from(best.snippet.trigger).length) {
        break;
      }
      if (!snippet.trigger || !isAvailable(snippet)) {
        continue;
      }
      const isCompletedByDelimiter = !["Immediate", "Delimiter"].includes(snippet.boundary);
      if (isCompletedByDelimiter && !delimiters.includes(last)) {
        continue;
      }
      const hit = matchSuffix(
        isCompletedByDelimiter ? typedBeforeLast : typed,
        snippet.trigger,
        snippet.case_mode,
      );
      if (!hit) {
        continue;
      }
      if (snippet.boundary === "Delimiter") {
        // Strict whitespace/start only — punctuation must not arm Delimiter.
        if (!isPrecededByWhitespaceOrStart(hit.prefix)) {
          continue;
        }
      } else if (snippet.boundary !== "Immediate" && !isPrecededByBoundary(hit.prefix, delimiters)) {
        continue;
      }
      const match = {
        snippet,
        matchedRaw: hit.matchedRaw,
        trailingDelim: isCompletedByDelimiter ? last : "",
      };
      if (hit.matchedRaw === snippet.trigger) {
        return match;
      }
      best ??= match;
    }
    return best;
  }

  function resetLocalBuffer() {
    ringBuffer = [];
    lastUndo = null;
  }

  function pushRingChar(ch) {
    ringBuffer.push(...splitGraphemes(ch));
    if (ringBuffer.length > MAX_RING_BUFFER_GRAPHEMES) {
      ringBuffer = ringBuffer.slice(ringBuffer.length - MAX_RING_BUFFER_GRAPHEMES);
    }
  }

  return {
    mode: wasmEngine ? "rust-wasm" : "js-fallback",

    loadSnippets(rawSnippets) {
      snippetsByTrigger = new Map();
      const sorted = [];
      for (const s of rawSnippets || []) {
        if (s.enabled !== false && !s.deleted && s.trigger) {
          snippetsByTrigger.set(s.trigger, s.replacement);
        }
        sorted.push(s);
      }
      sorted.sort((a, b) => {
        const diff = Array.from(b.trigger || "").length - Array.from(a.trigger || "").length;
        return diff !== 0 ? diff : String(a.trigger || "").localeCompare(String(b.trigger || ""));
      });
      snippets = sorted;
      if (wasmEngine) {
        wasmEngine.load_snippets_json(JSON.stringify(sorted));
      }
    },

    setPreferences(nextPrefs) {
      currentPrefs = nextPrefs || currentPrefs;
      if (wasmEngine && typeof wasmEngine.set_preferences_json === "function") {
        wasmEngine.set_preferences_json(JSON.stringify(currentPrefs));
      }
    },

    setPaused(flag) {
      paused = Boolean(flag);
      if (paused) {
        resetLocalBuffer();
      }
      if (wasmEngine) {
        wasmEngine.set_paused(paused);
      }
    },

    setSecureField(flag) {
      secureField = Boolean(flag);
      if (secureField) {
        resetLocalBuffer();
      }
      if (wasmEngine) {
        wasmEngine.set_secure_field(secureField);
      }
    },

    setActiveApp(appId) {
      const normalized = appId ? String(appId).trim().toLowerCase() : null;
      if (activeApp !== normalized) {
        activeApp = normalized;
        resetLocalBuffer();
      }
      if (wasmEngine) {
        wasmEngine.set_active_app(normalized);
      }
    },

    setActivePlatform(platformName) {
      const normalized = normalizePlatformKey(platformName);
      if (currentPlatform !== normalized) {
        currentPlatform = normalized;
        resetLocalBuffer();
      }
      if (wasmEngine) {
        wasmEngine.set_active_platform(String(platformName || "ChromeOs"));
      }
    },

    resetContext() {
      resetLocalBuffer();
      if (wasmEngine) {
        wasmEngine.reset_context();
      }
    },

    processChar(ch, { nowMs = Date.now(), dateStr, timeStr, clipboardText = null } = {}) {
      const dStr = dateStr ?? formatLocalDate(new Date(nowMs));
      const tStr = timeStr ?? formatLocalTime(new Date(nowMs));

      if (paused || secureField || isGlobalAppExcluded()) {
        resetLocalBuffer();
        return null;
      }
      if (!ch) {
        return null;
      }

      lastUndo = null;
      pushRingChar(ch);

      if (wasmEngine) {
        const raw = wasmEngine.process_char_json(ch, nowMs, dStr, tStr, clipboardText);
        if (!raw) {
          return null;
        }
        const action = JSON.parse(raw);
        const startIdx = Math.max(0, ringBuffer.length - Number(action.delete_graphemes || 0));
        const originalTyped = ringBuffer.slice(startIdx).join("");
        const deleteUtf16 = originalTyped.length;
        const insertedUtf16 = String(action.insert_text || "").length;
        ringBuffer = [];
        if (currentPrefs.undo_on_backspace !== false && action.cursor_back_graphemes === 0) {
          lastUndo = {
            insertedGraphemes: splitGraphemes(action.insert_text).length,
            insertedUtf16,
            originalTyped,
          };
        }
        return {
          ...action,
          delete_utf16: deleteUtf16,
          inserted_utf16: insertedUtf16,
        };
      }

      const matched = findMatch();
      if (!matched) {
        return null;
      }

      const rendered = renderReplacement(
        matched.snippet.replacement,
        { dateStr: dStr, timeStr: tStr, clipboardText },
        snippetsByTrigger,
      );
      applyCaseMode(rendered, matched.matchedRaw, matched.snippet.case_mode);
      // The delimiter goes to the end, so the caret has to move back over it too.
      rendered[rendered.afterCaret === null ? "beforeCaret" : "afterCaret"] += matched.trailingDelim;
      const { text: insertText, cursor_back_graphemes } = toExpandedOutput(rendered);
      const originalTyped = matched.matchedRaw + matched.trailingDelim;

      const action = {
        snippet_id: matched.snippet.id,
        trigger: matched.snippet.trigger,
        delete_graphemes: splitGraphemes(originalTyped).length,
        delete_utf16: originalTyped.length,
        insert_text: insertText,
        inserted_utf16: insertText.length,
        cursor_back_graphemes,
      };

      // Seed buffer with post-expansion caret context so Delimiter does not re-fire mid-phrase.
      const dropCount = splitGraphemes(originalTyped).length;
      const prefixBeforeMatch = ringBuffer.slice(0, Math.max(0, ringBuffer.length - dropCount)).join("");
      const insertGraphemes = splitGraphemes(insertText);
      const keep = Math.max(0, insertGraphemes.length - cursor_back_graphemes);
      const combined = prefixBeforeMatch + insertGraphemes.slice(0, keep).join("");
      ringBuffer = splitGraphemes(combined).slice(-MAX_RING_BUFFER_GRAPHEMES);
      if (currentPrefs.undo_on_backspace !== false && action.cursor_back_graphemes === 0) {
        lastUndo = {
          insertedGraphemes: splitGraphemes(insertText).length,
          insertedUtf16: insertText.length,
          originalTyped,
        };
      }
      return action;
    },

    processBackspace() {
      if (paused || secureField) {
        resetLocalBuffer();
        return null;
      }

      if (wasmEngine) {
        const raw = wasmEngine.process_backspace_json();
        if (!raw) {
          ringBuffer.pop();
          return null;
        }
        const parsed = JSON.parse(raw);
        const fullDeleteUtf16 = lastUndo ? lastUndo.insertedUtf16 : parsed.delete_graphemes + 1;
        lastUndo = null;
        ringBuffer = [];
        return {
          ...parsed,
          full_delete_utf16: fullDeleteUtf16,
        };
      }

      if (lastUndo) {
        const undo = lastUndo;
        lastUndo = null;
        ringBuffer = [];
        return {
          delete_graphemes: Math.max(0, undo.insertedGraphemes - 1),
          full_delete_utf16: undo.insertedUtf16,
          restore_text: undo.originalTyped,
        };
      }
      ringBuffer.pop();
      return null;
    },

    expandByTrigger(trigger, { nowMs = Date.now(), dateStr, timeStr, clipboardText = null } = {}) {
      const dStr = dateStr ?? formatLocalDate(new Date(nowMs));
      const tStr = timeStr ?? formatLocalTime(new Date(nowMs));

      if (wasmEngine) {
        const raw = wasmEngine.expand_by_trigger_json(trigger, dStr, tStr, clipboardText);
        return raw ? JSON.parse(raw) : null;
      }

      if (!trigger || secureField || isGlobalAppExcluded()) {
        return null;
      }
      const available = snippets.filter((s) => s.trigger && isAvailable(s));
      const found =
        available.find((s) => s.trigger === trigger) ??
        available.find(
          (s) => s.case_mode !== "Exact" && s.trigger.toLowerCase() === trigger.toLowerCase(),
        );
      if (!found) {
        return null;
      }
      return toExpandedOutput(
        renderReplacement(
          found.replacement,
          { dateStr: dStr, timeStr: tStr, clipboardText },
          snippetsByTrigger,
        ),
      );
    },
  };
}
