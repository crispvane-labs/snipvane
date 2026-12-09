// Content scripts cannot be modules. This makes the functions of the plain script available to modules, such as the tests.
import "./field-editing.js";

export const {
  PROTECTED_ECOSYSTEM_CONTAINER_SELECTOR,
  applyTextReplacement,
  isSensitiveEditableElement,
  isSupportedEditable,
  splitGraphemes,
} = globalThis.snipVaneFields;
