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

const SENSITIVE_AUTOCOMPLETE_RE = /\b(password|new-password|current-password|one-time-code|cc-[a-z-]+)\b/i;
const SENSITIVE_FIELD_ATTR_RE =
  /(password|passcode|passphrase|otp|2fa|mfa|cvv|cvc|card.?number|pin\b|secret|token|api.?key|private.?key|client.?secret|iban|routing.?number|bank.?account|tax.?id|\babn\b|\btfn\b)/i;

export const PROTECTED_ECOSYSTEM_CONTAINER_SELECTOR =
  "ins.adsbygoogle, [data-ad-client], [data-ad-slot], [id^='google_ads_'], ytd-ad-slot-renderer, ytd-promoted-sparkles-web-renderer, .video-ads, .ytp-ad-module";

const graphemeSegmenter =
  typeof Intl !== "undefined" && typeof Intl.Segmenter === "function"
    ? new Intl.Segmenter(undefined, { granularity: "grapheme" })
    : null;

export function splitGraphemes(text) {
  if (!text) {
    return [];
  }
  if (graphemeSegmenter) {
    return Array.from(graphemeSegmenter.segment(text), (p) => p.segment);
  }
  return Array.from(text);
}

/**
 * Returns `true` when an element appears to handle passwords, OTP codes, payment cards, or secrets.
 */
export function isSensitiveEditableElement(elDesc) {
  if (!elDesc) {
    return true;
  }
  const tag = String(elDesc.tagName || "").toUpperCase();
  const inputType = String(elDesc.type || "text").toLowerCase();
  if (tag === "INPUT" && BLOCKED_INPUT_TYPES.has(inputType)) {
    return true;
  }
  const autoComplete = String(elDesc.autocomplete || "");
  if (SENSITIVE_AUTOCOMPLETE_RE.test(autoComplete)) {
    return true;
  }
  const combinedAttrs = [
    elDesc.name || "",
    elDesc.id || "",
    elDesc.ariaLabel || "",
    elDesc.placeholder || "",
  ].join(" ");
  if (SENSITIVE_FIELD_ATTR_RE.test(combinedAttrs)) {
    return true;
  }
  return false;
}

/**
 * Allows only top-frame non-readonly editable inputs, textareas, and contenteditable regions.
 */
export function isSupportedEditable(elDesc) {
  if (
    !elDesc ||
    elDesc.isTopFrame === false ||
    elDesc.insideProtectedContainer === true ||
    elDesc.disabled ||
    elDesc.readOnly
  ) {
    return false;
  }
  if (isSensitiveEditableElement(elDesc)) {
    return false;
  }
  const tag = String(elDesc.tagName || "").toUpperCase();
  if (tag === "TEXTAREA" || tag === "INPUT") {
    return true;
  }
  return Boolean(elDesc.isContentEditable);
}

/**
 * Replaces `deleteGraphemes` before `caretPos` with `insertText` and computes the updated caret index.
 */
export function applyTextReplacement(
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
