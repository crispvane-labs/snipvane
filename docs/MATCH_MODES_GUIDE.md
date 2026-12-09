# SnipVane Match Modes Guide (Plain-English User Guide)

When you create a snippet in SnipVane, you choose a **Match** mode. This setting tells SnipVane **when** to swap your short trigger (for example, `ty`) for your full replacement phrase (for example, `Thank you!`).

You can also open this guide anytime inside SnipVane via **Help & Legal → Help & Macros** (or by pressing **`⌘?`** on macOS, or clicking the **`?`** icon beside the **Match** dropdown).

---

## Quick Pick — Which Mode Should I Use?

- **Start with `Word Boundary (Space)`** *(recommended default)* if you want SnipVane to wait until you press **Space**, **Return**, **Tab**, or punctuation after your shortcut.
- **Choose `Delimiter (After Space)`** if you want your shortcut to expand **instantly** on the last letter—**without** pressing Spacebar afterward—while still staying safe inside normal words.
- **Choose `Immediate (Anywhere)`** only for unique symbol-prefixed shortcuts (such as `;sig`, `;date`, or `@@`) that you want to expand even when attached to another word or symbol.

---

## The 3 Match Modes Explained (Using `ty` → `Thank you!`)

### 1. Word Boundary (Space) — *Recommended Default*

- **What it means:** SnipVane waits until you finish typing your shortcut and press **Space**, **Return**, **Tab**, or punctuation (such as `.`, `,`, `!`, `?`, or `)`). Your space or punctuation is kept automatically.
- **How to use it:** Type your shortcut as its own word, then press Space (or punctuation) as you normally would.
- **Expands:**
  - Typing `ty ` → `Thank you! `
  - Typing `hello ty.` → `hello Thank you!.`
  - Typing `(ty)` → `(Thank you!)`
- **Stays untouched:**
  - Typing `party ` stays `party ` (never interrupts words that happen to contain `ty`).
- **Best for:** Everyday phrases, greetings, email sign-offs, and short letter triggers like `ty`, `omw`, or `brb`.

---

### 2. Delimiter (After Space) — *Instant After Space*

- **What it means:** SnipVane expands **immediately** the moment you type the last letter of your shortcut—**no Spacebar needed afterward**—as long as the shortcut starts right after a **Space**, **Return (new line)**, **Tab**, or in an **empty text box**.
- **How to use it:** Start in an empty text box, on a new line, or after pressing Space, then type your shortcut. It swaps on the final character.
- **Expands:**
  - Empty text box `ty` → `Thank you!`
  - Typing `hello ty` → `hello Thank you!`
  - New line + `ty` → `Thank you!`
  - Tab + `ty` → `Thank you!`
- **Stays untouched:**
  - Typing `party` stays `party` (no leading space before `ty`).
  - Typing `hello.ty` or `https://ty` stays unchanged (punctuation before the shortcut does not count as a space).
  - Typing `ty` again immediately after an expansion without a space (`Thank you!ty`) does not re-expand until you press Space, Return, or Tab.
- **Tip:** If you click into the middle of existing text or use arrow keys in an app that hides cursor context from macOS, press **Space** or **Return** once before typing your shortcut so SnipVane knows you are starting a fresh word.
- **Best for:** Fast typing without an extra trailing space—great for inserting your name, date, or canned reply on the spot.

---

### 3. Immediate (Anywhere) — *Instant Everywhere*

- **What it means:** SnipVane expands **immediately** on the last letter **no matter what sits right before it**—even when attached to another word, number, or symbol.
- **How to use it:** Give the snippet a distinct symbol prefix (such as `;` or `@`) so it never triggers by accident, then type it anywhere.
- **Expands:**
  - `;addr` expands immediately anywhere—even inside `home;addr` or `https://example.com/;addr`.
- **Watch out:**
  - Avoid plain-letter triggers like `ty` in **Immediate** mode, because typing `party` would immediately turn into `parThank you!`.
- **Best for:** Unique symbol shortcuts (`;sig`, `;date`, `@@`) that you want to work inside URLs, form fields, filenames, or code.

---

## Side-by-Side Comparison (`ty` → `Thank you!`)

| Match Mode | When It Fires | Needs Space / Key After `ty`? | Empty Box `ty` | `hello ty` | `party` | `hello.ty` |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **Word Boundary (Space)** | After Space, Return, Tab, or punctuation | **Yes** | Waits for Space/key | Expands on Space (`hello Thank you! `) | No | Expands on Space (`hello.Thank you! `) |
| **Delimiter (After Space)** | Instant on last letter (`y`) | **No** | Expands (`Thank you!`) | Expands (`hello Thank you!`) | No | No |
| **Immediate (Anywhere)** | Instant on last letter (`y`) | **No** | Expands (`Thank you!`) | Expands (`hello Thank you!`) | Expands (`parThank you!`) | Expands (`hello.Thank you!`) |

---

## Markdown (`.md`) Frontmatter Values

If you edit your snippet `.md` files directly in Finder or a text editor, set the `boundary:` field in the YAML frontmatter to one of these three values:

- `boundary: wordBoundary` — **Word Boundary (Space)**
- `boundary: delimiter` — **Delimiter (After Space)**
- `boundary: immediate` — **Immediate (Anywhere)**

Example:

```markdown
---
trigger: ty
boundary: delimiter
caseMode: exact
---
Thank you!
```

---

## Safe Testing & Instant Undo

- **Live Test Pad:** Use the **Live Test Pad** on the right side of the SnipVane window to safely test any snippet and Match mode before typing in emails or documents.
- **Backspace Undo:** On macOS, pressing **Backspace** right after an expansion restores your original trigger text so you can keep typing normally if a snippet expanded when you did not expect it.
