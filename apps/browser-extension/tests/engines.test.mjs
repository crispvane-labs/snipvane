// Types into a simulated text field through each of the three JavaScript engines, which have to behave alike.
import assert from "node:assert/strict";
import test from "node:test";

import { createChromeOsEngine } from "../../chromeos/src/chromeos-engine.js";
import { createTriggerAdapter } from "../../web-pwa/src/engine-adapter.js";
import { createExtensionEngine, splitGraphemes } from "../src/engine.js";

const ENGINES = {
  Extension: createExtensionEngine,
  PWA: createTriggerAdapter,
  ChromeOS: createChromeOsEngine,
};

/** A text field in which Backspace removes one grapheme cluster, as the engine's counts assume. */
class Typist {
  before = "";
  after = "";
  expansions = 0;

  constructor(createEngine, snippets) {
    this.engine = createEngine();
    this.engine.loadSnippets(
      snippets.map(([trigger, replacement, boundary, case_mode], index) => ({
        id: `snippet-${index}`,
        trigger,
        replacement,
        boundary,
        case_mode,
      })),
    );
  }

  deleteBackward(count) {
    const graphemes = splitGraphemes(this.before);
    const deleted = graphemes.splice(Math.max(0, graphemes.length - count)).join("");
    this.before = graphemes.join("");
    return deleted;
  }

  /** Text that arrives in one event, as from a suggestion, an emoji picker or an input method. */
  insert(text, options) {
    this.before += text;
    const action = this.engine.processChar(text, options);
    if (action) {
      const deleted = this.deleteBackward(action.delete_graphemes);
      assert.ok(
        deleted.toLowerCase().startsWith(action.trigger.toLowerCase()),
        `expanding ${action.trigger} deleted ${JSON.stringify(deleted)}`,
      );
      this.before += action.insert_text;
      this.after = this.deleteBackward(action.cursor_back_graphemes) + this.after;
      this.expansions += 1;
    }
    return this.content;
  }

  /** Types key by key, where `⌫` is the Backspace key. */
  type(text, options) {
    for (const key of splitGraphemes(text)) {
      if (key !== "⌫") {
        this.insert(key, options);
        continue;
      }
      this.deleteBackward(1);
      const undo = this.engine.processBackspace();
      if (undo) {
        this.deleteBackward(undo.delete_graphemes);
        this.before += undo.restore_text;
      }
    }
    return this.content;
  }

  /** The text with the caret as `‸`. */
  get content() {
    return `${this.before}‸${this.after}`;
  }
}

for (const [name, createEngine] of Object.entries(ENGINES)) {
  test(`${name}: the caret is right when a delimiter completed the trigger`, () => {
    const typed = (replacement) =>
      new Typist(createEngine, [[";n", replacement, "WordBoundary", "Exact"]]).type(";n ");
    assert.equal(typed("Item: $| tail"), "Item: ‸ tail ");
    assert.equal(typed("Dear $|"), "Dear ‸ ");
    assert.equal(typed("$|end"), "‸end ");
  });

  test(`${name}: the caret is right when changing case changes the length`, () => {
    const typed = (replacement, keys) =>
      new Typist(createEngine, [[";st", replacement, "Immediate", "PropagateCase"]]).type(keys);
    assert.equal(typed("straße $|groß", ";ST"), "STRASSE ‸GROSS");
    assert.equal(typed("$|ßa", ";St"), "‸SSa");
  });

  test(`${name}: a caret marker in the clipboard is ordinary text`, () => {
    const clipboard = { clipboardText: "cost: $|5" };
    const quote = new Typist(createEngine, [[";q", "> {{clipboard}}", "Immediate", "Exact"]]);
    assert.equal(quote.type(";q", clipboard), "> cost: $|5‸");
    const marked = new Typist(createEngine, [[";r", "{{clipboard}} $|end", "Immediate", "Exact"]]);
    assert.equal(marked.type(";r", clipboard), "cost: $|5 ‸end");
  });

  test(`${name}: only the first caret marker counts, even across nested snippets`, () => {
    const typist = new Typist(createEngine, [
      [";in", "[$|]", "Immediate", "Exact"],
      [";out", "a{{snippet:;in}}b$|c", "Immediate", "Exact"],
    ]);
    assert.equal(typist.type(";out"), "a[‸]bc");
  });

  test(`${name}: snippets that multiply each other are refused`, () => {
    // Four levels with 12 references each would insert the innermost text 20,736 times.
    const snippets = [[";x0", "0123456789", "Immediate", "Exact"]];
    for (let level = 1; level <= 4; level += 1) {
      snippets.push([`;x${level}`, `{{snippet:;x${level - 1}}}`.repeat(12), "Immediate", "Exact"]);
    }
    snippets.push([";many", "{{clipboard}}".repeat(900), "Immediate", "Exact"]);
    const { engine } = new Typist(createEngine, snippets);
    assert.throws(() => engine.expandByTrigger(";x4"));
    assert.equal(engine.expandByTrigger(";x1").text.length, 120);
    assert.throws(() => engine.expandByTrigger(";many", { clipboardText: "x".repeat(100_000) }));
  });

  test(`${name}: the trigger spelled exactly as typed wins`, () => {
    for (const [exact, other] of [
      [";hi", ";HI"],
      [";HI", ";hi"],
    ]) {
      const snippets = [
        [other, "ignores case", "Immediate", "CaseInsensitive"],
        [exact, "exact", "Immediate", "Exact"],
      ];
      assert.equal(new Typist(createEngine, snippets).type(exact), "exact‸");
      assert.equal(new Typist(createEngine, snippets).type(other), "ignores case‸");
      assert.equal(new Typist(createEngine, snippets).type(";Hi"), "ignores case‸");
      assert.equal(new Typist(createEngine, snippets).engine.expandByTrigger(exact).text, "exact");
    }
  });

  test(`${name}: text that arrives in one event can complete a trigger`, () => {
    const snippets = [
      [";sig", "Regards", "WordBoundary", "Exact"],
      ["👋🏽", "Hello", "Immediate", "Exact"],
      ["签名", "Signature", "Immediate", "Exact"],
    ];
    const typist = () => new Typist(createEngine, snippets);
    assert.equal(typist().insert(";sig "), "Regards ‸");
    assert.equal(typist().insert("👋🏽"), "Hello‸");
    assert.equal(typist().insert("我的签名"), "我的Signature‸");
    assert.equal(typist().insert(";sig and more"), ";sig and more‸");
  });

  test(`${name}: every engine ends words at the same characters`, () => {
    for (const delimiter of " \t\n.,;:!?()[]{}\"'/") {
      const typist = new Typist(createEngine, [["sig", "Regards", "WordBoundary", "Exact"]]);
      assert.equal(typist.type(`sig${delimiter}`), `Regards${delimiter}‸`);
    }
  });

  test(`${name}: bursts of random typing only ever replace the trigger`, () => {
    const snippets = [
      [";a", "Alpha", "Immediate", "Exact"],
      [";ab", "Alpha $|Beta", "WordBoundary", "PropagateCase"],
      ["b", "bee", "Delimiter", "CaseInsensitive"],
      ["é👋🏽", "{{date}} ok", "WordBoundary", "CaseInsensitive"],
      ["签名", "line one\nline two", "Immediate", "Exact"],
    ];
    const keys = [";", ";", "a", "a", "A", "b", "B", "é", "👋🏽", "签", "名", " ", " ", ".", "⌫"];
    let seed = 42;
    const random = (limit) => {
      seed = (seed * 1_103_515_245 + 12_345) % 2_147_483_648;
      return Math.floor((seed / 2_147_483_648) * limit);
    };
    let expansions = 0;
    for (let round = 0; round < 200; round += 1) {
      const typist = new Typist(createEngine, snippets);
      for (let count = 0; count < 60; count += 1) {
        typist.type(keys[random(keys.length)]);
      }
      expansions += typist.expansions;
    }
    assert.ok(expansions > 500, `only ${expansions} expansions`);
  });

  test(`${name}: the Wasm engine gets the preferences it is created with`, () => {
    const received = [];
    class WasmTriggerEngine {
      set_preferences_json(json) {
        received.push(JSON.parse(json));
      }
    }
    const preferences = { undo_on_backspace: false, global_app_exclusions: ["bank.example"] };
    createEngine({ wasmModule: { WasmTriggerEngine }, preferences });
    assert.deepEqual(received, [preferences]);
  });
}
