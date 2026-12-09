import fs from "node:fs";
import vm from "node:vm";

import { createBackgroundController } from "../src/background.js";
import { createMockBrowserApi } from "../src/browser-api.js";

/** Types in which a browser does not tell where the caret is, and refuses to move it. */
const TYPES_WITHOUT_SELECTION = new Set(["email", "number", "date"]);

/** An `<input>` or `<textarea>`, as far as the content script uses it. */
class Field {
  nodeType = 1;
  isContentEditable = false;
  #value = "";
  #selection = [0, 0];

  constructor(page, { tagName = "TEXTAREA", type, value = "", readOnly = false, ...attributes }) {
    Object.assign(this, { page, tagName, readOnly, attributes, disabled: false });
    this.type = type ?? (tagName === "INPUT" ? "text" : "textarea");
    this.id = attributes.id ?? "";
    this.value = value;
  }

  get value() {
    return this.#value;
  }

  set value(text) {
    const normalized = String(text).replace(/\r\n?/g, "\n");
    this.#value = this.tagName === "INPUT" ? normalized.replace(/\n/g, "") : normalized;
    this.#selection = [this.#value.length, this.#value.length];
  }

  get selectionStart() {
    return TYPES_WITHOUT_SELECTION.has(this.type) ? null : this.#selection[0];
  }

  get selectionEnd() {
    return TYPES_WITHOUT_SELECTION.has(this.type) ? null : this.#selection[1];
  }

  setSelectionRange(start, end) {
    if (TYPES_WITHOUT_SELECTION.has(this.type)) {
      throw new Error(`InvalidStateError: input type ${this.type} does not support selection`);
    }
    this.#selection = [start, end].map((position) => Math.min(position, this.#value.length));
  }

  getAttribute(name) {
    return this.attributes[name] ?? null;
  }

  closest() {
    return null;
  }

  dispatchEvent(event) {
    this.page.dispatch(event.type, this);
  }

  /** Changes the text as typing does, which leaves the caret behind the new text. */
  edit(deleteBefore, text) {
    const [start, end] = this.#selection;
    const before = this.#value.slice(0, start === end ? start - deleteBefore : start) + text;
    this.#value = before + this.#value.slice(end);
    this.#selection = [before.length, before.length];
  }
}

/**
 * A web page with the given snippets in the extension. It runs the real content script, connected to the real background
 * controller. On a site that is not approved, there is no content script.
 */
export async function createPage({ snippets = {}, isApproved = true, preferences = null } = {}) {
  const api = createMockBrowserApi({
    grantedOrigins: new Set(isApproved ? ["https://docs.example/*"] : []),
  });
  const background = createBackgroundController({ api, wasmModule: null });
  for (const [trigger, snippet] of Object.entries(snippets)) {
    const details = typeof snippet === "string" ? { replacement: snippet } : snippet;
    await background.handleMessage({ type: "UPSERT_SNIPPET", snippet: { trigger, ...details } });
  }
  if (preferences) {
    await background.handleMessage({ type: "SAVE_PREFERENCES", preferences });
  }

  const listeners = new Map();
  const messageListeners = [];
  const sentMessages = [];
  let unanswered = 0;
  const page = {
    api,
    background,
    sentMessages,
    /** What the page itself gets to know: the value of a field at its last `input` event. */
    seenByPage: new Map(),

    addField(options = {}) {
      return new Field(page, options);
    },

    focus(field) {
      if (context.document.activeElement !== context.document.body) {
        page.dispatch("focusout", context.document.activeElement);
      }
      context.document.activeElement = field;
      page.dispatch("focusin", field);
    },

    dispatch(type, target, details = {}) {
      if (type === "input") {
        page.seenByPage.set(target, target.value);
      }
      for (const listener of listeners.get(type) ?? []) {
        listener({ type, target, isComposing: false, ...details });
      }
    },

    /** Types, and waits for the extension after every key unless told otherwise. */
    async type(text, { waitForExtension = true } = {}) {
      const field = context.document.activeElement;
      for (const key of text) {
        page.dispatch("keydown", field, { key });
        field.edit(0, key);
        const isLineBreak = key === "\n";
        page.dispatch("input", field, {
          inputType: isLineBreak ? "insertLineBreak" : "insertText",
          data: isLineBreak ? null : key,
        });
        if (waitForExtension) {
          await page.settled();
        }
      }
      await page.settled();
    },

    /** Inserts text in one piece, as a suggestion or an emoji picker does. */
    async insertAtOnce(text) {
      const field = context.document.activeElement;
      field.edit(0, text);
      page.dispatch("input", field, { inputType: "insertText", data: text });
      await page.settled();
    },

    pressBackspace() {
      const field = context.document.activeElement;
      page.dispatch("keydown", field, { key: "Backspace" });
      field.edit(1, "");
      page.dispatch("input", field, { inputType: "deleteContentBackward", data: null });
      return page.settled();
    },

    /** Puts the caret somewhere with the mouse. */
    click(position) {
      const field = context.document.activeElement;
      page.dispatch("pointerdown", field);
      page.dispatch("mousedown", field);
      field.setSelectionRange(position, position);
      return page.settled();
    },

    /** Presses Insert in the popup. Opening the popup takes the focus from the page, but the field stays the active one. */
    async insertFromPopup(trigger) {
      page.dispatch("focusout", context.document.activeElement);
      await page.settled();
      const message = { type: "INSERT_INTO_ACTIVE_TAB", trigger, hostname: "docs.example" };
      return background.handleMessage(message);
    },

    async settled() {
      do {
        await new Promise((resolve) => setImmediate(resolve));
      } while (unanswered > 0);
      await new Promise((resolve) => setImmediate(resolve));
    },
  };

  const body = { nodeType: 1, tagName: "BODY", id: "", getAttribute: () => null, closest: () => null };
  // The original background had no checks of who sends a message.
  const sender = { url: "https://docs.example/page", tab: { id: 1 } };
  const answer = (message) =>
    background.handleRequest ? background.handleRequest(message, sender) : background.handleMessage(message);
  const runtime = {
    sendMessage(message, callback) {
      unanswered += 1;
      sentMessages.push(message);
      const reply = answer(message).finally(() => (unanswered -= 1));
      if (callback) {
        reply.then(callback);
        return undefined;
      }
      return reply;
    },
    onMessage: { addListener: (listener) => messageListeners.push(listener) },
  };
  const context = vm.createContext({
    Event,
    Intl,
    chrome: { runtime },
    document: {
      body,
      activeElement: body,
      addEventListener(type, listener) {
        listeners.set(type, [...(listeners.get(type) ?? []), listener]);
      },
    },
  });
  context.window = Object.assign(context, { location: { hostname: "docs.example" } });
  context.top = context.self = context.window;

  const run = (file) =>
    vm.runInContext(fs.readFileSync(new URL(`../${file}`, import.meta.url), "utf8"), context, {
      filename: file,
    });
  api.scripting.executeScript = async ({ files = [], func, args = [] }) => {
    files.forEach(run);
    const result = func && vm.runInContext(`(${func})`, context)(...args);
    return [{ result }];
  };
  api.tabs.sendMessage = async (_tabId, message) => {
    if (messageListeners.length === 0) {
      throw new Error("Could not establish connection. Receiving end does not exist.");
    }
    return new Promise((resolve) => {
      messageListeners.forEach((listener) => listener(message, {}, resolve));
    });
  };

  await background.handleMessage({ type: "SYNC_CONTENT_SCRIPTS" });
  for (const script of api._registeredScripts.values()) {
    script.js.forEach(run);
  }
  return page;
}
