# SnipVane macOS — Stage 2 TestFlight & Stage 3 BetaTesting.com NDA Kit

Ready-to-use recruitment copy, TestFlight notes, structured macOS test scenarios, and a private NDA independent audit brief for **SnipVane (`1.0.7`, Build `8`)**.

Replace `[YOUR_TESTFLIGHT_PUBLIC_LINK]` with your live Apple TestFlight public beta link after Beta App Review approves Build `8`.

---

## 1. TestFlight "What to Test" Notes (Paste into App Store Connect)

```text
SnipVane 1.0.7 (Build 8) — macOS App Sandbox Beta

Thank you for testing SnipVane! Please try:
1. Cold launch & creating your first snippet (e.g., trigger "ty" -> "Thank you!").
2. Testing all 3 Match modes in the Live Test Pad:
   - Word Boundary (Space): expands after Space, Return, Tab, or punctuation.
   - Delimiter (After Space): expands instantly on the last letter after a Space/new line/Tab (never mid-word like "party").
   - Immediate (Anywhere): expands instantly anywhere (best with unique prefixes like ";sig").
3. Clicking Change Folder… to pick a folder in Documents, creating a snippet, fully quitting (Cmd+Q), and relaunching to verify your folder stays accessible.
4. Opening Help & Legal (Cmd+?) to check whether the Match Modes guide, Privacy, and Legal tabs are clear and easy to read.

Please report any unexpected behavior, unclear wording, or UI issues via TestFlight Feedback!
```

---

## 2. Stage 2 Volunteer Beta Posts ($0)

### Option A — `r/macapps` Beta Invite Post

**Suggested Title:**
> `[Beta / Free] SnipVane — Offline-first, zero-telemetry Markdown snippet vault for macOS (TestFlight testers welcome)`

**Post Body:**
```text
Hi r/macapps!

I'm looking for a small wave of macOS 14+ beta testers for SnipVane—a lightweight, offline-first Markdown (.md) snippet vault and text-expansion workspace with zero accounts, zero analytics, and zero cloud lock-in.

What it does:
• Stores every snippet as a plain .md file in your chosen folder (easy to back up, edit in any Markdown editor, or sync however you like)
• Supports dynamic macros ({{date}}, {{time}}, {{clipboard}}, nested {{snippet:...}}, and $| cursor placement)
• Includes 3 Match modes (Word Boundary, Delimiter, Immediate) with an offline Live Test Pad and Backspace undo
• Built-in Menu Bar quick-copy and a plain-English Help & Macros guide

Note on Mac App Store Sandbox vs. Direct Build:
This TestFlight beta tests the official App Sandbox–compliant Mac App Store edition (vault, Live Test Pad, Menu Bar quick-copy, and Security-Scoped Bookmark folder sync—no Accessibility permission required).

Join via TestFlight (free):
[YOUR_TESTFLIGHT_PUBLIC_LINK]

What I'd love feedback on:
1. First-launch experience and clarity of the Match Modes guide (Cmd+?)
2. Choosing a custom Markdown folder (Change Folder…), quitting (Cmd+Q), and relaunching
3. Any bugs, visual glitches, or confusing labels

Thanks so much in advance—happy to answer any questions in the comments!
```

---

### Option B — `r/AlphaAndBetaUsers` Structured Beta Post

**Suggested Title:**
> `[macOS] Looking for Mac testers (macOS 14+) for SnipVane — offline Markdown snippet vault (TestFlight)`

**Post Body:**
```text
App: SnipVane (macOS 14+, Apple silicon & Intel Universal)
Stage: TestFlight Beta (free, no login required, zero tracking/telemetry)
TestFlight Link: [YOUR_TESTFLIGHT_PUBLIC_LINK]

What SnipVane does:
Stores reusable text snippets as individual Markdown (.md) files on your Mac with live macros ({{date}}, {{time}}, {{clipboard}}, $| cursor placement), 3 trigger match modes, an offline Live Test Pad, and Menu Bar quick-copy.

10-minute test checklist (would love your feedback on any of these):
1. Launch SnipVane and create a snippet (e.g., trigger "ty" -> "Thank you!").
2. Try Word Boundary, Delimiter, and Immediate in the Live Test Pad (test "party" vs "hello ty" + Backspace undo).
3. Click Change Folder…, pick a new folder in Documents, save a snippet, press Cmd+Q to quit, and reopen SnipVane—does your folder reload cleanly?
4. Open Help & Legal (Cmd+?) and let me know if the Match Modes guide makes sense right away.

You can send feedback directly through the TestFlight app or reply here. Thank you!
```

---

## 3. 10-Minute Structured macOS Test Script (8 Critical Scenarios)

Share this checklist with both Stage 2 volunteer testers and Stage 3 NDA testers:

| # | Scenario | Exact Steps | Expected Result |
| :--- | :--- | :--- | :--- |
| 1 | **Cold First Launch** | Launch SnipVane on a clean setup. | Opens immediately with zero login wall; starter snippets (`;date`, `;meet`) appear automatically. |
| 2 | **Create, Edit & Copy + Macros** | Create trigger `ty` → `Thank you! {{date}} {{time}}`, save, click **Copy**, paste into TextEdit. | Pastes today's date and local time cleanly with no raw `{{...}}` placeholders. |
| 3 | **Match Modes & Backspace Undo** | In **Live Test Pad**: test `ty` in **Word Boundary** (`ty ` expands, `party ` stays `party `), **Delimiter** (`hello ty` expands on `y`, `party` and `hello.ty` stay untouched), and **Immediate** (`;addr` expands anywhere). Press **Backspace** immediately after expanding. | All 3 modes match their descriptions; immediate **Backspace** restores the original trigger. |
| 4 | **Security-Scoped Bookmark Relaunch** | Click **Change Folder…**, create/pick a folder in `~/Documents`, save a snippet, **Quit (`⌘Q`)**, and **relaunch** SnipVane. | Relaunches directly into your chosen folder with all saved snippets intact and zero permission errors. |
| 5 | **External `.md` Auto-Sync & File Actions** | Create or edit a `.md` file in that folder using TextEdit/Finder; click **Open `.md` file** and **Reveal in Finder** in SnipVane. | SnipVane detects the external change automatically; both file actions open cleanly without errors. |
| 6 | **Trash & Two-Step Wipe** | Delete one snippet via the trash icon; then test **Delete All Local Snippets & Cache** (typing `Delete`). | Single delete moves `.md` to Trash; two-step wipe clears all `.md` files and cache cleanly. |
| 7 | **Menu Bar & Launch at Login** | Click the Menu Bar icon to copy a snippet; toggle **Launch SnipVane at Login** on and off. | Copies expanded phrase cleanly; toggle reports clear status with no crash. |
| 8 | **Help, Privacy & Legal (`⌘?`)** | Open **Help & Legal (`⌘?`)** and browse all 4 tabs (**Help & Macros**, **Privacy & Security**, **Legal & Licenses**, **About**). | Clean native typography throughout (zero raw `#` or `**` Markdown), clear non-technical Match Modes guide, accurate `1.0.7 (8)` version. |

---

## 4. Stage 3 Paid Independent Audit Brief (~$100–$200 — BetaTesting.com Private NDA)

Use this brief when creating a **5-tester macOS Private NDA test** on BetaTesting.com:

### Project Overview (Paste into BetaTesting.com Brief)
- **App Name:** SnipVane (macOS Native App — App Sandbox Edition)
- **Install Method:** Apple **TestFlight for Mac** (`[YOUR_TESTFLIGHT_PUBLIC_LINK]`)
- **Target Testers:** 5 macOS users running **macOS 14 (Sonoma) or newer** (ideally 3–4 Apple silicon Macs + 1–2 Intel Macs; mix of everyday non-technical users and productivity-tool users).
- **Confidentiality:** Private NDA enabled; do not share screenshots, recordings, or TestFlight links publicly.
- **Privacy Safety Reminder for Testers:** SnipVane is 100% offline with zero telemetry, but please use sample phrases (e.g., `Thank you!`, `123 Example St`)—never enter real passwords, banking details, or private personal data during recorded walkthroughs.

### Required Deliverables Per Tester
1. **Unscripted First-Impression Video (5–10 minutes, screen + voice):**
   - Install via TestFlight, launch SnipVane for the first time, and narrate out loud what you think each control does before reading Help.
   - Try creating a snippet, choosing a Match mode, and testing it in the Live Test Pad.
   - Open **Help & Legal (`⌘?`)** and narrate whether the Match Modes explanation makes sense for a non-technical user.
2. **8-Scenario Pass/Fail Verification:**
   - Complete Scenarios 1–8 from the table above (paying special attention to Scenario 4: **Change Folder…** → **Quit `⌘Q`** → **Relaunch**).
3. **Structured Bug & UX Report (Severity Rubric):**
   - **P0 (Blocker):** App crash, hang, data loss, or inability to launch/save snippets.
   - **P1 (Major):** Sandbox permission failure, folder not reloading after `⌘Q`, broken macro/Match mode behavior, or unreadable UI.
   - **P2 (Moderate):** Confusing wording, unclear Match mode choice, layout clipping, or awkward keyboard navigation.
   - **P3 (Polish):** Minor visual alignment, spacing, or quality-of-life suggestions.
   - Include macOS version, Mac chip (Apple silicon vs. Intel), exact reproduction steps, and screenshot/timestamp in video for every issue.
