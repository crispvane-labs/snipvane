import { DEFAULT_DELIMITER_CHARS } from "./storage.js";

export const MAX_MACRO_DEPTH = 5;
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

function applyCaseMode(replacement, typedTrigger, caseMode) {
  if (caseMode !== "PropagateCase") {
    return replacement;
  }
  const letters = Array.from(typedTrigger).filter(isLetter);
  if (letters.length === 0) {
    return replacement;
  }
  const allUpper = letters.every((ch) => ch === ch.toUpperCase() && ch !== ch.toLowerCase());
  if (allUpper && letters.length > 1) {
    return replacement.toUpperCase();
  }
  const first = letters[0];
  if (first === first.toUpperCase() && first !== first.toLowerCase()) {
    const repChars = Array.from(replacement);
    if (repChars.length > 0) {
      return repChars[0].toUpperCase() + repChars.slice(1).join("");
    }
  }
  return replacement;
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

function expandRecursive(template, ctx, snippetsByTrigger, depth, stack) {
  let out = "";
  let cursor = 0;

  while (true) {
    const start = template.indexOf("{{", cursor);
    if (start === -1) {
      out += template.slice(cursor);
      return out;
    }
    out += template.slice(cursor, start);

    const end = template.indexOf("}}", start + 2);
    if (end === -1) {
      out += template.slice(start);
      return out;
    }

    const token = template.slice(start + 2, end).trim();
    if (token === "date") {
      out += ctx.dateStr;
    } else if (token === "time") {
      out += ctx.timeStr;
    } else if (token === "clipboard") {
      out += ctx.clipboardText ?? "";
    } else if (token.startsWith("snippet:")) {
      const nestedTrigger = token.slice("snippet:".length).trim();
      if (depth >= MAX_MACRO_DEPTH || stack.includes(nestedTrigger)) {
        throw new Error(`Macro recursion limit (${MAX_MACRO_DEPTH}) hit for '${nestedTrigger}'`);
      }
      if (snippetsByTrigger.has(nestedTrigger)) {
        stack.push(nestedTrigger);
        out += expandRecursive(
          snippetsByTrigger.get(nestedTrigger),
          ctx,
          snippetsByTrigger,
          depth + 1,
          stack,
        );
        stack.pop();
      } else {
        out += template.slice(start, end + 2);
      }
    } else {
      out += template.slice(start, end + 2);
    }

    cursor = end + 2;
  }
}

function evaluateMacros(template, ctx, snippetsByTrigger) {
  const rendered = expandRecursive(template, ctx, snippetsByTrigger, 0, []);
  const tokenIdx = rendered.indexOf(CURSOR_TOKEN);
  if (tokenIdx === -1) {
    return { text: rendered, cursor_back_graphemes: 0 };
  }
  const prefix = rendered.slice(0, tokenIdx);
  const cleanedSuffix = rendered
    .slice(tokenIdx + CURSOR_TOKEN.length)
    .split(CURSOR_TOKEN)
    .join("");
  return {
    text: prefix + cleanedSuffix,
    cursor_back_graphemes: splitGraphemes(cleanedSuffix).length,
  };
}

/**
 * Creates a unified trigger-matching adapter backed by compiled Rust Wasm (`WasmTriggerEngine`)
 * when available, with a deterministic pure-JS fallback identical to `core/engine`.
 */
export function createTriggerAdapter({ wasmModule = null, platform = "WebPwa", preferences = null } = {}) {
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

  function resetLocalBuffer() {
    ringBuffer = [];
    lastUndo = null;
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
      const normalized = appId ? String(appId).trim() : null;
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
        wasmEngine.set_active_platform(String(platformName || "WebPwa"));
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

      if (wasmEngine) {
        const raw = wasmEngine.process_char_json(ch, nowMs, dStr, tStr, clipboardText);
        return raw ? JSON.parse(raw) : null;
      }

      if (paused || secureField || isGlobalAppExcluded()) {
        resetLocalBuffer();
        return null;
      }

      lastUndo = null;
      ringBuffer.push(...splitGraphemes(ch));
      if (ringBuffer.length > MAX_RING_BUFFER_GRAPHEMES) {
        ringBuffer = ringBuffer.slice(ringBuffer.length - MAX_RING_BUFFER_GRAPHEMES);
      }

      const buf = ringBuffer.join("");
      const delimiters = currentPrefs.delimiter_chars ?? DEFAULT_DELIMITER_CHARS;
      const isDelimiter = delimiters.includes(ch);

      let matched = null;
      for (const snippet of snippets) {
        if (snippet.enabled === false || snippet.deleted || !snippet.trigger) {
          continue;
        }
        if (isSnippetExcluded(snippet)) {
          continue;
        }

        if (snippet.boundary === "Immediate") {
          const hit = matchSuffix(buf, snippet.trigger, snippet.case_mode);
          if (hit) {
            matched = { snippet, matchedRaw: hit.matchedRaw, trailingDelim: null };
            break;
          }
        } else if (snippet.boundary === "Delimiter") {
          const hit = matchSuffix(buf, snippet.trigger, snippet.case_mode);
          if (hit && isPrecededByBoundary(hit.prefix, delimiters)) {
            matched = { snippet, matchedRaw: hit.matchedRaw, trailingDelim: null };
            break;
          }
        } else {
          if (!isDelimiter) {
            continue;
          }
          const bufChars = Array.from(buf);
          const withoutDelim = bufChars.slice(0, bufChars.length - 1).join("");
          const hit = matchSuffix(withoutDelim, snippet.trigger, snippet.case_mode);
          if (hit && isPrecededByBoundary(hit.prefix, delimiters)) {
            matched = { snippet, matchedRaw: hit.matchedRaw, trailingDelim: ch };
            break;
          }
        }
      }

      if (!matched) {
        return null;
      }

      const expanded = evaluateMacros(
        matched.snippet.replacement,
        { dateStr: dStr, timeStr: tStr, clipboardText },
        snippetsByTrigger,
      );
      let insertText = applyCaseMode(expanded.text, matched.matchedRaw, matched.snippet.case_mode);
      let originalTyped = matched.matchedRaw;
      if (matched.trailingDelim !== null) {
        insertText += matched.trailingDelim;
        originalTyped += matched.trailingDelim;
      }

      const action = {
        snippet_id: matched.snippet.id,
        trigger: matched.snippet.trigger,
        delete_graphemes: splitGraphemes(originalTyped).length,
        insert_text: insertText,
        cursor_back_graphemes: expanded.cursor_back_graphemes,
      };

      ringBuffer = [];
      if (currentPrefs.undo_on_backspace !== false && action.cursor_back_graphemes === 0) {
        lastUndo = {
          insertedGraphemes: splitGraphemes(insertText).length,
          originalTyped,
        };
      }
      return action;
    },

    processBackspace() {
      if (wasmEngine) {
        const raw = wasmEngine.process_backspace_json();
        return raw ? JSON.parse(raw) : null;
      }
      if (paused || secureField) {
        resetLocalBuffer();
        return null;
      }
      if (lastUndo) {
        const undo = lastUndo;
        lastUndo = null;
        ringBuffer = [];
        return {
          delete_graphemes: Math.max(0, undo.insertedGraphemes - 1),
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
      const found = snippets.find((s) => {
        if (s.enabled === false || s.deleted || isSnippetExcluded(s)) {
          return false;
        }
        if (s.case_mode === "Exact") {
          return s.trigger === trigger;
        }
        return s.trigger.toLowerCase() === trigger.toLowerCase();
      });
      if (!found) {
        return null;
      }
      return evaluateMacros(
        found.replacement,
        { dateStr: dStr, timeStr: tStr, clipboardText },
        snippetsByTrigger,
      );
    },

    encodeCompactIndexForPlatform(platformName, rawSnippets = snippets) {
      if (wasmEngine) {
        return new Uint8Array(
          wasmEngine.encode_compact_index_for_platform(
            JSON.stringify(rawSnippets),
            String(platformName || "WebPwa"),
          ),
        );
      }
      const targetPlatform = normalizePlatformKey(platformName);
      const active = rawSnippets.filter((s) => {
        if (s.enabled === false || s.deleted || !s.trigger) {
          return false;
        }
        const excluded = (s.platform_exclusions || []).map(normalizePlatformKey);
        return !excluded.includes(targetPlatform);
      });
      return new TextEncoder().encode(
        JSON.stringify({ format: "TXP_JS_FALLBACK_V1", platform: platformName, entries: active }),
      );
    },
  };
}
