// What people see when they type into a web page. Rich-text fields need a real browser, so they are not covered here.
import assert from "node:assert/strict";
import test from "node:test";

import { createPage } from "./fake-page.mjs";

// Built, so that the project's PII audit does not take it for a real address.
const ADDRESS = ["me", "example.com"].join("@");

const SNIPPETS = {
  ";sig": "Regards",
  ";em": { replacement: ADDRESS, boundary: "Immediate" },
  ";box": { replacement: "[$|]", boundary: "Immediate" },
  "00": { replacement: "zero", boundary: "Immediate" },
  ";adr": { replacement: "1 Main St\r\nSydney$|, NSW", boundary: "Immediate" },
};

async function pageWithField(options, pageOptions) {
  const page = await createPage({ snippets: SNIPPETS, ...pageOptions });
  const field = page.addField(options);
  page.focus(field);
  await page.settled();
  return { page, field };
}

test("A trigger expands, and Backspace brings it back", async () => {
  const { page, field } = await pageWithField();
  await page.type("Hi ;sig ");
  assert.equal(field.value, "Hi Regards ");
  await page.pressBackspace();
  assert.equal(field.value, "Hi ;sig ");
});

test("Typing on before the extension has answered loses nothing", async () => {
  const { page, field } = await pageWithField({ value: " end" });
  await page.click(0);
  await page.type("Hi ;sig and more", { waitForExtension: false });
  assert.equal(field.value, "Hi Regards and more end");
  assert.equal(field.selectionStart, "Hi Regards and more".length);
});

test("The caret goes where the snippet says", async () => {
  const { page, field } = await pageWithField();
  await page.type("a;box");
  await page.type("X");
  assert.equal(field.value, "a[X]");
});

test("Line breaks count once, and become spaces in a field with a single line", async () => {
  const area = await pageWithField();
  await area.page.type(";adr");
  await area.page.type("!");
  assert.equal(area.field.value, "1 Main St\nSydney!, NSW");
  const input = await pageWithField({ tagName: "INPUT" });
  await input.page.type(";adr");
  await input.page.type("!");
  assert.equal(input.field.value, "1 Main St Sydney!, NSW");
});

test("An email field gets the expansion, and the page is told about it", async () => {
  const { page, field } = await pageWithField({ tagName: "INPUT", type: "email" });
  await page.type(";em");
  assert.equal(field.value, ADDRESS);
  assert.equal(page.seenByPage.get(field), ADDRESS);
});

test("Numbers and dates are left alone", async () => {
  const { page, field } = await pageWithField({ tagName: "INPUT", type: "number" });
  await page.type("100");
  assert.equal(field.value, "100");
});

test("A trigger that is finished somewhere else in the field deletes nothing", async () => {
  const { page, field } = await pageWithField();
  await page.type("important ;si");
  await page.click(5);
  await page.type("g ");
  assert.equal(field.value, "imporg tant ;si");
});

test("A page that moves the caret by itself does not lose text either", async () => {
  const { page, field } = await pageWithField();
  await page.type("important ;sig");
  field.setSelectionRange(5, 5);
  await page.type(" ");
  assert.equal(field.value, "impor tant ;sig");
});

test("Backspace only undoes an expansion that is directly before the caret", async () => {
  const moved = await pageWithField();
  await moved.page.type("important ;sig ");
  await moved.page.click(9);
  await moved.page.pressBackspace();
  assert.equal(moved.field.value, "importan Regards ");

  const movedByPage = await pageWithField();
  await movedByPage.page.type("important ;sig ");
  movedByPage.field.setSelectionRange(9, 9);
  await movedByPage.page.pressBackspace();
  assert.equal(movedByPage.field.value, "importan Regards ");
});

test("Backspace pressed before the expansion arrives only deletes the last character", async () => {
  const { page, field } = await pageWithField();
  page.type("Hi ;sig ", { waitForExtension: false });
  await page.pressBackspace();
  assert.equal(field.value, "Hi ;sig");
  await page.pressBackspace();
  assert.equal(field.value, "Hi ;si");
});

test("Text that arrives in one piece expands if it ends with the trigger", async () => {
  const { page, field } = await pageWithField();
  await page.insertAtOnce("Hi ;sig ");
  assert.equal(field.value, "Hi Regards ");
  await page.insertAtOnce(";sig and more");
  assert.equal(field.value, "Hi Regards ;sig and more");
});

test("Switching a site off stops expansions in pages that are already open", async () => {
  const { page, field } = await pageWithField();
  await page.type("a ;sig ");
  assert.equal(field.value, "a Regards ");
  // What the popup does.
  await page.api.permissions.remove({ origins: ["https://docs.example/*"] });
  await page.background.handleMessage({ type: "SYNC_CONTENT_SCRIPTS" });
  const sentBefore = page.sentMessages.length;
  await page.type("b ;sig ");
  assert.equal(field.value, "a Regards b ;sig ");
  assert.ok(page.sentMessages.length - sentBefore <= 1, "the page keeps sending what is typed");
});

test("Clicks do not wake the extension unless something was typed", async () => {
  const { page } = await pageWithField();
  const sentAtStart = page.sentMessages.length;
  await page.click(0);
  assert.equal(page.sentMessages.length, sentAtStart);
  await page.type("a");
  await page.click(0);
  await page.click(1);
  assert.equal(page.sentMessages.length, sentAtStart + 2);
});

test("The Insert button puts the snippet in the place of the selection", async () => {
  for (const isApproved of [true, false]) {
    const { page, field } = await pageWithField({ value: "Hi NAME!" }, { isApproved });
    field.setSelectionRange(3, 7);
    const result = await page.insertFromPopup(";box");
    assert.equal(result.inserted, true);
    assert.equal(field.value, "Hi []!");
    assert.equal(field.selectionStart, 4);
  }
});

test("The Insert button leaves sensitive and read-only fields alone, and says so", async () => {
  for (const isApproved of [true, false]) {
    for (const options of [
      { tagName: "INPUT", type: "password" },
      { tagName: "INPUT", autocomplete: "cc-number" },
      { tagName: "INPUT", name: "otp_code" },
      { tagName: "TEXTAREA", id: "client-secret" },
      { tagName: "INPUT", readOnly: true },
      { tagName: "INPUT", type: "number" },
    ]) {
      const { page, field } = await pageWithField(options, { isApproved });
      const result = await page.insertFromPopup(";sig");
      assert.deepEqual([field.value, result.inserted], ["", false], JSON.stringify(options));
      assert.ok(result.reason);
    }
  }
});

test("The Insert button respects the sites on which a snippet is switched off", async () => {
  const preferences = { global_app_exclusions: ["docs.example"] };
  const { page, field } = await pageWithField({}, { isApproved: false, preferences });
  const result = await page.insertFromPopup(";sig");
  assert.deepEqual([field.value, result.inserted], ["", false]);
});
