import fs from "node:fs";

/** An element of a web page, as far as the apps use it. */
class FakeElement {
  attributes = {};
  children = [];
  dataset = {};
  value = "";
  checked = false;
  disabled = false;
  className = "";
  #listeners = new Map();
  #text = "";

  constructor(tagName) {
    this.tagName = tagName.toUpperCase();
  }

  get id() {
    return this.attributes.id ?? "";
  }

  get textContent() {
    return this.#text + this.children.map((child) => child.textContent).join("");
  }

  set textContent(text) {
    this.children = [];
    this.#text = String(text);
  }

  get classList() {
    const classes = new Set(this.className.split(/\s+/).filter(Boolean));
    const change = (update) => {
      update();
      this.className = [...classes].join(" ");
    };
    return {
      contains: (name) => classes.has(name),
      add: (name) => change(() => classes.add(name)),
      remove: (name) => change(() => classes.delete(name)),
      toggle: (name, isOn) => change(() => (isOn ? classes.add(name) : classes.delete(name))),
    };
  }

  get lastChild() {
    return this.children.at(-1);
  }

  replaceChildren(...elements) {
    this.children = [];
    this.append(...elements);
  }

  append(...elements) {
    for (const element of elements) {
      element.parent = this;
      this.children.push(element);
    }
  }

  appendChild(element) {
    this.append(element);
    return element;
  }

  prepend(element) {
    element.parent = this;
    this.children.unshift(element);
  }

  remove() {
    this.parent.children = this.parent.children.filter((child) => child !== this);
  }

  setAttribute(name, value) {
    this.attributes[name] = value;
  }

  addEventListener(type, listener) {
    this.#listeners.set(type, [...(this.#listeners.get(type) ?? []), listener]);
  }

  focus() {}

  /** Waits until the app has dealt with the event. */
  async dispatch(type, details = {}) {
    const event = { type, target: this, isComposing: false, preventDefault() {}, ...details };
    await Promise.all((this.#listeners.get(type) ?? []).map((listener) => listener(event)));
  }

  click() {
    return this.dispatch("click");
  }

  /** The first button with this text inside this element. */
  button(text) {
    for (const child of this.children) {
      const found = child.tagName === "BUTTON" && child.textContent === text ? child : child.button(text);
      if (found) {
        return found;
      }
    }
    return null;
  }
}

/** A text area that can be typed into. Browsers only keep `\n` as a line break, and put the caret behind a new value. */
class FakeTextArea extends FakeElement {
  #value = "";

  constructor(tagName) {
    super(tagName);
    Object.defineProperty(this, "value", {
      get: () => this.#value,
      set: (text) => {
        this.#value = String(text).replace(/\r\n?/g, "\n");
        this.moveCaret(this.#value.length);
      },
    });
    this.value = "";
  }

  moveCaret(position) {
    this.selectionStart = position;
    this.selectionEnd = position;
  }

  #edit(before, details) {
    const after = this.value.slice(this.selectionEnd);
    this.value = before + after;
    this.moveCaret(before.length);
    return this.dispatch("input", details);
  }

  insertAtOnce(text) {
    const before = this.value.slice(0, this.selectionStart) + text;
    return this.#edit(before, { inputType: "insertText", data: text });
  }

  async type(text) {
    for (const character of text) {
      await this.insertAtOnce(character);
    }
  }

  pressBackspace() {
    const before = this.value.slice(0, this.selectionStart - 1);
    return this.#edit(before, { inputType: "deleteContentBackward", data: null });
  }
}

const createElement = (tagName) =>
  tagName === "textarea" ? new FakeTextArea(tagName) : new FakeElement(tagName);

/** A document with an element for every tag in an HTML file. They are not nested. */
export function loadDocument(file) {
  const tags = fs.readFileSync(file, "utf8").matchAll(/<([a-z]\w*)((?:\s+[\w-]+(?:="[^"]*")?)*)\s*\/?>/g);
  const elements = Array.from(tags, ([, tagName, attributes]) => {
    const element = createElement(tagName);
    for (const [, name, value = ""] of attributes.matchAll(/([\w-]+)(?:="([^"]*)")?/g)) {
      element.setAttribute(name, value);
      if (name.startsWith("data-")) {
        element.dataset[name.slice("data-".length)] = value;
      }
    }
    element.className = element.attributes.class ?? "";
    element.checked = "checked" in element.attributes;
    element.disabled = "disabled" in element.attributes;
    element.value = element.attributes.value ?? "";
    return element;
  });
  const page = createElement("#document");
  return {
    title: "",
    addEventListener: (type, listener) => page.addEventListener(type, listener),
    dispatch: (type, details) => page.dispatch(type, details),
    body: createElement("body"),
    createElement,
    getElementById: (id) => elements.find((element) => element.id === id) ?? null,
    querySelectorAll: (selector) =>
      elements.filter((element) => element.classList.contains(selector.slice(".".length))),
  };
}

/** Makes a page's objects global, as they are in a browser. */
export function installGlobals(values) {
  for (const [name, value] of Object.entries(values)) {
    Object.defineProperty(globalThis, name, { value, configurable: true, writable: true });
  }
}

export async function waitUntil(check) {
  const deadline = Date.now() + 5000;
  while (!check()) {
    if (Date.now() > deadline) {
      throw new Error("The page did not get ready");
    }
    await new Promise((resolve) => setTimeout(resolve, 1));
  }
}
