import { createCryptoProvider } from "./crypto.js";
import { createGoogleDriveSyncClient, createHttpDriveTransport } from "./drive-sync.js";
import {
  createTriggerAdapter,
  formatLocalDate,
  formatLocalTime,
  splitGraphemes,
} from "./engine-adapter.js";
import {
  buildWebPwaAuthUrl,
  exchangeCodeForTokens,
  extractSubjectFromIdToken,
  generatePkcePair,
  parseOAuthCallback,
  revokeOAuthToken,
} from "./oauth-pkce.js";
import { createVaultStore, nextHlc, normalizeSnippet } from "./storage.js";

const PKCE_VERIFIER_KEY = "txp_pkce_verifier";
const PKCE_STATE_KEY = "txp_pkce_state";
const PKCE_CLIENT_ID_KEY = "txp_oauth_client_id";

const STARTER_SNIPPETS = [
  {
    id: "00000000-0000-4000-8000-000000000001",
    trigger: ";date",
    replacement: "Today is {{date}}",
    boundary: "WordBoundary",
    case_mode: "Exact",
    folder: "Examples",
    tags: ["starter", "date"],
  },
  {
    id: "00000000-0000-4000-8000-000000000002",
    trigger: ";meet",
    replacement: "Meeting notes ({{date}} {{time}}):\n- $|",
    boundary: "WordBoundary",
    case_mode: "Exact",
    folder: "Examples",
    tags: ["starter", "notes"],
  },
  {
    id: "00000000-0000-4000-8000-000000000003",
    trigger: ";hello",
    replacement: "Hello {{clipboard}}!",
    boundary: "WordBoundary",
    case_mode: "PropagateCase",
    folder: "Examples",
    tags: ["starter", "clipboard"],
  },
];

function getCleanRedirectUri() {
  return `${window.location.origin}${window.location.pathname}`;
}

function parseCommaList(value) {
  return String(value || "")
    .split(",")
    .map((part) => part.trim())
    .filter(Boolean);
}

function downloadBlobFile(filename, data, mimeType) {
  const blob = data instanceof Blob ? data : new Blob([data], { type: mimeType });
  const url = URL.createObjectURL(blob);
  const anchor = document.createElement("a");
  anchor.href = url;
  anchor.download = filename;
  document.body.appendChild(anchor);
  anchor.click();
  anchor.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

function describeDeletion({ deletedCloudFiles, revokedToken }) {
  if (!deletedCloudFiles) {
    return "Deleted all data on this device. Not signed in, so synced files in Google Drive were not touched: to delete them too, sign in and repeat this.";
  }
  return revokedToken
    ? "Deleted all data on this device and all synced files in Google Drive, and revoked the access to the account."
    : "Deleted all data on this device and all synced files in Google Drive. The access could not be revoked: remove it in the settings of the Google account.";
}

async function tryLoadWasmModule() {
  try {
    const wasm = await import("../wasm/text_expander_wasm.js");
    if (typeof wasm.default === "function") {
      await wasm.default();
    }
    return wasm;
  } catch {
    return null;
  }
}

async function bootstrapApp() {
  const store = await createVaultStore();
  const wasmModule = await tryLoadWasmModule();
  const cryptoProvider = createCryptoProvider(wasmModule);
  const prefs = await store.getPreferences();
  const adapter = createTriggerAdapter({ wasmModule, platform: "WebPwa", preferences: prefs });
  const transport = createHttpDriveTransport(window.fetch.bind(window));
  const syncClient = createGoogleDriveSyncClient({ store, transport, cryptoProvider });

  const session = {
    accessToken: null,
    accountSub: null,
  };

  const els = {
    engineBadge: document.getElementById("engine-status-badge"),
    cryptoBadge: document.getElementById("crypto-status-badge"),
    storageBadge: document.getElementById("storage-status-badge"),
    syncBadge: document.getElementById("sync-status-badge"),
    banner: document.getElementById("status-banner"),
    tabButtons: Array.from(document.querySelectorAll(".tab-btn")),
    panels: {
      vault: document.getElementById("panel-vault"),
      sandbox: document.getElementById("panel-sandbox"),
      conflicts: document.getElementById("panel-conflicts"),
      sync: document.getElementById("panel-sync"),
    },
    conflictCountBadge: document.getElementById("conflict-count-badge"),
    vaultSearch: document.getElementById("vault-search"),
    newSnippetBtn: document.getElementById("new-snippet-btn"),
    exportJsonBtn: document.getElementById("export-json-btn"),
    exportEncBtn: document.getElementById("export-enc-btn"),
    importJsonInput: document.getElementById("import-json-input"),
    compactPlatformSelect: document.getElementById("compact-platform-select"),
    exportCompactBtn: document.getElementById("export-compact-btn"),
    snippetList: document.getElementById("snippet-list"),
    editorHeading: document.getElementById("editor-heading"),
    snippetForm: document.getElementById("snippet-form"),
    snippetId: document.getElementById("snippet-id"),
    snippetTrigger: document.getElementById("snippet-trigger"),
    snippetReplacement: document.getElementById("snippet-replacement"),
    macroButtons: Array.from(document.querySelectorAll(".macro-btn")),
    snippetBoundary: document.getElementById("snippet-boundary"),
    snippetCaseMode: document.getElementById("snippet-case-mode"),
    snippetFolder: document.getElementById("snippet-folder"),
    snippetTags: document.getElementById("snippet-tags"),
    snippetAppExclusions: document.getElementById("snippet-app-exclusions"),
    snippetPlatformExclusions: document.getElementById("snippet-platform-exclusions"),
    snippetEnabled: document.getElementById("snippet-enabled"),
    resetEditorBtn: document.getElementById("reset-editor-btn"),
    sandboxPlatform: document.getElementById("sandbox-platform"),
    sandboxAppId: document.getElementById("sandbox-app-id"),
    sandboxClipboard: document.getElementById("sandbox-clipboard"),
    sandboxPaused: document.getElementById("sandbox-paused"),
    sandboxSecure: document.getElementById("sandbox-secure"),
    sandboxUndoEnabled: document.getElementById("sandbox-undo-enabled"),
    sandboxInput: document.getElementById("sandbox-input"),
    sandboxTriggerSelect: document.getElementById("sandbox-trigger-select"),
    sandboxDirectExpandBtn: document.getElementById("sandbox-direct-expand-btn"),
    sandboxResetBtn: document.getElementById("sandbox-reset-btn"),
    sandboxLog: document.getElementById("sandbox-log"),
    conflictList: document.getElementById("conflict-list"),
    oauthClientId: document.getElementById("oauth-client-id"),
    oauthRedirectUri: document.getElementById("oauth-redirect-uri"),
    e2eePassphrase: document.getElementById("e2ee-passphrase"),
    oauthSigninBtn: document.getElementById("oauth-signin-btn"),
    oauthSignoutBtn: document.getElementById("oauth-signout-btn"),
    syncNowBtn: document.getElementById("sync-now-btn"),
    compactNowBtn: document.getElementById("compact-now-btn"),
    syncMetaReadout: document.getElementById("sync-meta-readout"),
    deleteAccountBtn: document.getElementById("delete-account-btn"),
    deleteConfirmBox: document.getElementById("delete-confirm-box"),
    confirmDeleteBtn: document.getElementById("confirm-delete-btn"),
    cancelDeleteBtn: document.getElementById("cancel-delete-btn"),
  };

  function showBanner(message, tone = "info") {
    els.banner.textContent = message;
    els.banner.className = `banner banner-${tone}`;
  }

  function updateStatusPills() {
    els.engineBadge.textContent =
      adapter.mode === "rust-wasm" ? "Engine: Rust Wasm" : "Engine: JS Fallback";
    els.engineBadge.className = adapter.mode === "rust-wasm" ? "pill pill-ok" : "pill";

    els.cryptoBadge.textContent = cryptoProvider.hasWasmDriveE2ee
      ? "Crypto: Wasm Argon2id + XChaCha20"
      : "Crypto: Local AES-GCM (Wasm E2EE Pending)";
    els.cryptoBadge.className = cryptoProvider.hasWasmDriveE2ee ? "pill pill-ok" : "pill pill-warn";

    els.storageBadge.textContent = `Storage: ${store.backendKind}`;
    els.storageBadge.className = store.backendKind === "IndexedDB" ? "pill pill-ok" : "pill pill-warn";

    const signedIn = Boolean(session.accessToken);
    els.syncBadge.textContent = signedIn ? "Sync: Signed In" : "Sync: Local Only";
    els.syncBadge.className = signedIn ? "pill pill-ok" : "pill";

    els.oauthSignoutBtn.disabled = !signedIn;
    els.syncNowBtn.disabled = !signedIn;
    els.compactNowBtn.disabled = !signedIn;
  }

  /** Returns `undefined` if a snippet cannot be expanded, for example because it contains itself. */
  function tryToExpand(expand) {
    try {
      return expand();
    } catch (err) {
      showBanner(`This snippet cannot be expanded: ${err.message}`, "error");
      return undefined;
    }
  }

  function switchTab(target) {
    for (const btn of els.tabButtons) {
      btn.setAttribute("aria-selected", btn.dataset.tab === target ? "true" : "false");
    }
    for (const [name, panel] of Object.entries(els.panels)) {
      panel.classList.toggle("hidden", name !== target);
    }
  }

  for (const btn of els.tabButtons) {
    btn.addEventListener("click", () => switchTab(btn.dataset.tab));
  }

  function appendSandboxLog(text) {
    const li = document.createElement("li");
    li.className = "snippet-item mono";
    li.textContent = `[${formatLocalTime()}] ${text}`;
    els.sandboxLog.prepend(li);
    while (els.sandboxLog.children.length > 25) {
      els.sandboxLog.lastChild.remove();
    }
  }

  function resetEditor() {
    els.editorHeading.textContent = "Create Snippet";
    els.snippetId.value = "";
    els.snippetTrigger.value = "";
    els.snippetReplacement.value = "";
    els.snippetBoundary.value = "WordBoundary";
    els.snippetCaseMode.value = "Exact";
    els.snippetFolder.value = "";
    els.snippetTags.value = "";
    els.snippetAppExclusions.value = "";
    els.snippetPlatformExclusions.value = "";
    els.snippetEnabled.checked = true;
  }

  function populateEditor(snippet) {
    els.editorHeading.textContent = `Edit ${snippet.trigger}`;
    els.snippetId.value = snippet.id;
    els.snippetTrigger.value = snippet.trigger;
    els.snippetReplacement.value = snippet.replacement;
    els.snippetBoundary.value = snippet.boundary;
    els.snippetCaseMode.value = snippet.case_mode;
    els.snippetFolder.value = snippet.folder || "";
    els.snippetTags.value = (snippet.tags || []).join(", ");
    els.snippetAppExclusions.value = (snippet.app_exclusions || []).join(", ");
    els.snippetPlatformExclusions.value = (snippet.platform_exclusions || []).join(", ");
    els.snippetEnabled.checked = snippet.enabled !== false;
  }

  async function refreshAllViews() {
    const snippets = await store.listSnippets({ includeDeleted: false });
    adapter.loadSnippets(await store.listSnippets({ includeDeleted: true }));
    const preferences = await store.getPreferences();
    adapter.setPreferences(preferences);
    els.sandboxUndoEnabled.checked = preferences.undo_on_backspace !== false;

    const query = els.vaultSearch.value.trim().toLowerCase();
    const visible = snippets.filter((s) => {
      if (!query) {
        return true;
      }
      return (
        s.trigger.toLowerCase().includes(query) ||
        s.replacement.toLowerCase().includes(query) ||
        String(s.folder || "")
          .toLowerCase()
          .includes(query) ||
        (s.tags || []).some((t) => t.toLowerCase().includes(query))
      );
    });

    els.snippetList.textContent = "";
    if (visible.length === 0) {
      const empty = document.createElement("li");
      empty.className = "meta-note";
      empty.textContent = "No snippets match the current filter.";
      els.snippetList.appendChild(empty);
    }

    for (const s of visible) {
      const li = document.createElement("li");
      li.className = s.enabled ? "snippet-item" : "snippet-item disabled";

      const top = document.createElement("div");
      top.className = "snippet-top";

      const left = document.createElement("div");
      const chip = document.createElement("span");
      chip.className = "trigger-chip";
      chip.textContent = s.trigger;
      const meta = document.createElement("span");
      meta.className = "meta-note";
      meta.textContent = ` · ${s.boundary} · ${s.case_mode}${s.folder ? ` · ${s.folder}` : ""}${s.enabled ? "" : " (disabled)"}`;
      left.append(chip, meta);

      const actions = document.createElement("div");
      actions.className = "toolbar";

      const copyBtn = document.createElement("button");
      copyBtn.type = "button";
      copyBtn.className = "btn btn-sm btn-primary";
      copyBtn.textContent = "Copy Expanded";
      copyBtn.addEventListener("click", async () => {
        const clipboardText = els.sandboxClipboard.value;
        const res = tryToExpand(() => adapter.expandByTrigger(s.trigger, { clipboardText }));
        if (res === undefined) {
          return;
        }
        const text = res ? res.text : s.replacement;
        try {
          await navigator.clipboard.writeText(text);
          showBanner(`Copied expanded phrase for "${s.trigger}" to clipboard.`, "success");
        } catch {
          showBanner(`Expanded "${s.trigger}": clipboard write blocked by browser focus.`, "warn");
        }
      });

      const editBtn = document.createElement("button");
      editBtn.type = "button";
      editBtn.className = "btn btn-sm";
      editBtn.textContent = "Edit";
      editBtn.addEventListener("click", () => populateEditor(s));

      const delBtn = document.createElement("button");
      delBtn.type = "button";
      delBtn.className = "btn btn-sm btn-danger";
      delBtn.textContent = "Delete";
      delBtn.addEventListener("click", async () => {
        await store.softDeleteSnippet(s.id);
        await refreshAllViews();
        showBanner(`Moved "${s.trigger}" to tombstone (synced on next pass).`, "info");
      });

      actions.append(copyBtn, editBtn, delBtn);
      top.append(left, actions);

      const preview = document.createElement("pre");
      preview.className = "snippet-preview";
      preview.textContent = s.replacement;

      li.append(top, preview);
      els.snippetList.appendChild(li);
    }

    // Refresh sandbox direct trigger dropdown
    els.sandboxTriggerSelect.textContent = "";
    for (const s of snippets.filter((item) => item.enabled)) {
      const opt = document.createElement("option");
      opt.value = s.trigger;
      opt.textContent = s.trigger;
      els.sandboxTriggerSelect.appendChild(opt);
    }

    // Refresh conflicts view
    const conflicts = await store.listConflicts();
    els.conflictCountBadge.textContent = `(${conflicts.length})`;
    els.conflictList.textContent = "";
    if (conflicts.length === 0) {
      const none = document.createElement("li");
      none.className = "meta-note";
      none.textContent = "No sync conflicts recorded.";
      els.conflictList.appendChild(none);
    } else {
      conflicts.forEach((c, idx) => {
        const li = document.createElement("li");
        li.className = "conflict-item";

        const head = document.createElement("div");
        head.className = "snippet-top";
        const title = document.createElement("strong");
        title.textContent = `${c.trigger} (detected ${new Date(c.detected_at_ms).toISOString()})`;
        const restoreBtn = document.createElement("button");
        restoreBtn.type = "button";
        restoreBtn.className = "btn btn-sm btn-primary";
        restoreBtn.textContent = "Restore Superseded Phrase";
        restoreBtn.addEventListener("click", async () => {
          await store.restoreConflict(idx);
          await refreshAllViews();
          showBanner(`Restored superseded phrase for "${c.trigger}" with newer HLC.`, "success");
        });
        head.append(title, restoreBtn);

        const winPre = document.createElement("pre");
        winPre.className = "snippet-preview";
        winPre.textContent = `Winning (${c.winning_hlc?.device_id || "?"}): ${c.winning_replacement}`;

        const losePre = document.createElement("pre");
        losePre.className = "snippet-preview";
        losePre.textContent = `Superseded (${c.superseded_hlc?.device_id || "?"}): ${c.superseded_replacement}`;

        li.append(head, winPre, losePre);
        els.conflictList.appendChild(li);
      });
    }

    // Refresh sync readout
    const meta = await store.getSyncMeta();
    const outbox = await store.getPendingOutbox();
    const deviceId = await store.getOrCreateDeviceId();
    els.syncMetaReadout.textContent = JSON.stringify(
      {
        device_id: deviceId,
        sync_epoch: meta.sync_epoch,
        e2ee_enabled: meta.e2ee_enabled,
        account_sub_hash: meta.account_sub_hash || "(not synced)",
        pending_outbox_snippets: outbox.snippets.length,
        last_synced_at: meta.last_synced_at_ms
          ? new Date(meta.last_synced_at_ms).toISOString()
          : "Never",
      },
      null,
      2,
    );

    updateStatusPills();
  }

  // First-run example snippets if empty
  const existingInitial = await store.listSnippets({ includeDeleted: true });
  if (existingInitial.length === 0) {
    const deviceId = await store.getOrCreateDeviceId();
    for (const starter of STARTER_SNIPPETS) {
      await store.upsertSnippet(
        {
          ...starter,
          updated_at: { wall_ms: 1, counter: 0, device_id: deviceId },
        },
        { recordOutbox: false, nowMs: 1 },
      );
    }
  }

  // Handle OAuth 2.0 PKCE callback if returning from Google Sign-In
  els.oauthRedirectUri.value = getCleanRedirectUri();
  const savedClientId = sessionStorage.getItem(PKCE_CLIENT_ID_KEY);
  if (savedClientId) {
    els.oauthClientId.value = savedClientId;
  }

  const callback = window.location.search;
  if (callback.includes("code=") || callback.includes("error=")) {
    const expectedState = sessionStorage.getItem(PKCE_STATE_KEY);
    const verifier = sessionStorage.getItem(PKCE_VERIFIER_KEY);
    const clientId = sessionStorage.getItem(PKCE_CLIENT_ID_KEY);
    window.history.replaceState({}, document.title, getCleanRedirectUri());
    try {
      const { code } = parseOAuthCallback(callback, expectedState);
      const tokenPayload = await exchangeCodeForTokens({
        clientId,
        redirectUri: getCleanRedirectUri(),
        code,
        codeVerifier: verifier,
        fetchImpl: window.fetch.bind(window),
      });
      // Without the name of the account, its vault could not be told from that of another account.
      session.accountSub = extractSubjectFromIdToken(tokenPayload.id_token);
      session.accessToken = tokenPayload.access_token;
      sessionStorage.removeItem(PKCE_VERIFIER_KEY);
      sessionStorage.removeItem(PKCE_STATE_KEY);
      showBanner("Google OAuth PKCE sign-in succeeded (appDataFolder scope only).", "success");
      switchTab("sync");
    } catch (err) {
      showBanner(`OAuth sign-in failed: ${err.message}`, "error");
      switchTab("sync");
    }
  }

  // Vault UI events
  els.vaultSearch.addEventListener("input", refreshAllViews);
  els.newSnippetBtn.addEventListener("click", () => {
    resetEditor();
    els.snippetTrigger.focus();
  });
  els.resetEditorBtn.addEventListener("click", resetEditor);

  for (const btn of els.macroButtons) {
    btn.addEventListener("click", () => {
      const token = btn.dataset.macro || "";
      const area = els.snippetReplacement;
      const start = area.selectionStart ?? area.value.length;
      const end = area.selectionEnd ?? area.value.length;
      area.value = area.value.slice(0, start) + token + area.value.slice(end);
      area.focus();
      area.selectionStart = area.selectionEnd = start + token.length;
    });
  }

  els.snippetForm.addEventListener("submit", async (event) => {
    event.preventDefault();
    const trigger = els.snippetTrigger.value.trim();
    if (!trigger) {
      showBanner("Enter a trigger for the snippet.", "warn");
      return;
    }
    const deviceId = await store.getOrCreateDeviceId();
    const existingId = els.snippetId.value.trim();
    const prev = existingId ? await store.getSnippet(existingId) : null;
    const hlc = nextHlc(prev?.updated_at, Date.now(), deviceId);
    const candidate = normalizeSnippet(
      {
        id: existingId || undefined,
        trigger,
        replacement: els.snippetReplacement.value,
        boundary: els.snippetBoundary.value,
        case_mode: els.snippetCaseMode.value,
        folder: els.snippetFolder.value.trim() || null,
        tags: parseCommaList(els.snippetTags.value),
        app_exclusions: parseCommaList(els.snippetAppExclusions.value),
        platform_exclusions: parseCommaList(els.snippetPlatformExclusions.value),
        enabled: els.snippetEnabled.checked,
        updated_at: hlc,
        deleted: false,
      },
      deviceId,
    );
    await store.upsertSnippet(candidate, { recordOutbox: true });
    resetEditor();
    await refreshAllViews();
    showBanner(`Saved snippet "${candidate.trigger}" locally.`, "success");
  });

  els.exportJsonBtn.addEventListener("click", async () => {
    const exported = await store.exportVaultJson();
    downloadBlobFile(
      `snippet-vault-${formatLocalDate()}.json`,
      JSON.stringify(exported, null, 2),
      "application/json",
    );
    showBanner("Exported plaintext JSON vault backup.", "info");
  });

  els.exportEncBtn.addEventListener("click", async () => {
    const passphrase = els.e2eePassphrase.value;
    if (!passphrase) {
      showBanner("Enter a passphrase in Sync & Account first to encrypt a local backup.", "warn");
      switchTab("sync");
      return;
    }
    const exported = await store.exportVaultJson();
    const envelope = await cryptoProvider.localEncryptJson(passphrase, exported);
    downloadBlobFile(
      `snippet-vault-${formatLocalDate()}.txpbackup.json`,
      JSON.stringify(envelope, null, 2),
      "application/json",
    );
    showBanner("Exported PBKDF2 + AES-GCM encrypted local backup.", "success");
  });

  els.importJsonInput.addEventListener("change", async () => {
    const file = els.importJsonInput.files?.[0];
    if (!file) {
      return;
    }
    try {
      const parsed = JSON.parse(await file.text());
      let payload = parsed;
      if (parsed?.format === "txp-local-aesgcm-v1") {
        const passphrase = els.e2eePassphrase.value;
        if (!passphrase) {
          throw new Error("Enter the backup passphrase in Sync & Account before importing");
        }
        payload = await cryptoProvider.localDecryptJson(passphrase, parsed);
      }
      const list = Array.isArray(payload) ? payload : payload?.snippets;
      if (!Array.isArray(list)) {
        throw new Error("JSON file does not contain a valid snippets array");
      }
      const res = await store.importSnippetsMerge(list, Date.now(), { recordOutbox: true });
      await refreshAllViews();
      showBanner(
        `Imported & merged ${res.mergedCount} snippet(s) (${res.recordedConflicts.length} conflict(s) logged).`,
        "success",
      );
    } catch (err) {
      showBanner(`Import failed: ${err.message}`, "error");
    } finally {
      els.importJsonInput.value = "";
    }
  });

  els.exportCompactBtn.addEventListener("click", async () => {
    const platform = els.compactPlatformSelect.value || "webpwa";
    const all = await store.listSnippets({ includeDeleted: true });
    const bytes = adapter.encodeCompactIndexForPlatform(platform, all);
    downloadBlobFile(`snippets-${platform}.bin`, bytes, "application/octet-stream");
    showBanner(`Downloaded compact index for ${platform} (${bytes.byteLength} bytes).`, "success");
  });

  // Sandbox events
  els.sandboxPlatform.addEventListener("change", () => {
    adapter.setActivePlatform(els.sandboxPlatform.value);
    appendSandboxLog(`Platform -> ${els.sandboxPlatform.value}`);
  });
  els.sandboxAppId.addEventListener("input", () => {
    adapter.setActiveApp(els.sandboxAppId.value);
  });
  els.sandboxPaused.addEventListener("change", () => {
    adapter.setPaused(els.sandboxPaused.checked);
    appendSandboxLog(`Paused -> ${els.sandboxPaused.checked}`);
  });
  els.sandboxSecure.addEventListener("change", () => {
    adapter.setSecureField(els.sandboxSecure.checked);
    appendSandboxLog(`Secure field -> ${els.sandboxSecure.checked}`);
  });
  els.sandboxUndoEnabled.addEventListener("change", async () => {
    const current = await store.getPreferences();
    const deviceId = await store.getOrCreateDeviceId();
    const next = {
      ...current,
      undo_on_backspace: els.sandboxUndoEnabled.checked,
      updated_at: nextHlc(current.updated_at, Date.now(), deviceId),
    };
    await store.savePreferences(next, { recordOutbox: true });
    await refreshAllViews();
  });
  els.sandboxResetBtn.addEventListener("click", () => {
    els.sandboxInput.value = "";
    adapter.resetContext();
    els.sandboxLog.textContent = "";
    showBanner("Sandbox cleared and volatile keystroke buffer zeroed.", "info");
  });
  els.sandboxDirectExpandBtn.addEventListener("click", () => {
    const trigger = els.sandboxTriggerSelect.value;
    if (!trigger) {
      return;
    }
    const clipboardText = els.sandboxClipboard.value;
    const res = tryToExpand(() => adapter.expandByTrigger(trigger, { clipboardText }));
    if (res === undefined) {
      return;
    }
    if (!res) {
      appendSandboxLog(`Direct picker "${trigger}" suppressed (paused, secure field, or excluded).`);
      return;
    }
    els.sandboxInput.focus();
    applyGraphemeReplacementAtCaret(els.sandboxInput, 0, res.text, res.cursor_back_graphemes);
    appendSandboxLog(`Picker inserted "${trigger}" -> "${res.text}"`);
  });

  function applyGraphemeReplacementAtCaret(textarea, deleteGraphemes, text, cursorBackGraphemes) {
    // A text area keeps a line break as a single character.
    const insertText = text.replace(/\r\n?/g, "\n");
    const caret = textarea.selectionStart ?? textarea.value.length;
    const before = textarea.value.slice(0, caret);
    const after = textarea.value.slice(caret);
    const beforeGraphemes = splitGraphemes(before);
    const keptBefore = beforeGraphemes
      .slice(0, Math.max(0, beforeGraphemes.length - deleteGraphemes))
      .join("");
    textarea.value = keptBefore + insertText + after;

    const insertedGraphemes = splitGraphemes(insertText);
    const tailLen = insertedGraphemes
      .slice(Math.max(0, insertedGraphemes.length - cursorBackGraphemes))
      .join("").length;
    const nextCaret = keptBefore.length + insertText.length - tailLen;
    textarea.selectionStart = textarea.selectionEnd = nextCaret;
  }

  const textBeforeCaret = () => els.sandboxInput.value.slice(0, els.sandboxInput.selectionStart);
  /** What the engine has seen. If the text before the caret is something else, the caret was moved. */
  let knownText = "";

  function processSandboxText(text) {
    if (textBeforeCaret() !== knownText + text) {
      adapter.resetContext();
    }
    // Text that arrives in one piece, such as a suggestion, only expands if it ends with a trigger.
    const clipboardText = els.sandboxClipboard.value;
    const action = tryToExpand(() => adapter.processChar(text, { clipboardText }));
    if (action) {
      applyGraphemeReplacementAtCaret(
        els.sandboxInput,
        action.delete_graphemes,
        action.insert_text,
        action.cursor_back_graphemes,
      );
      appendSandboxLog(`Expanded "${action.trigger}" -> "${action.insert_text}"`);
    }
    knownText = textBeforeCaret();
  }

  function processSandboxBackspace() {
    if (textBeforeCaret() !== splitGraphemes(knownText).slice(0, -1).join("")) {
      adapter.resetContext();
    }
    const undo = adapter.processBackspace();
    if (undo) {
      applyGraphemeReplacementAtCaret(els.sandboxInput, undo.delete_graphemes, undo.restore_text, 0);
      appendSandboxLog(`Undo on Backspace -> restored "${undo.restore_text}"`);
    }
    knownText = textBeforeCaret();
  }

  let isComposing = false;
  els.sandboxInput.addEventListener("compositionstart", () => {
    isComposing = true;
  });
  els.sandboxInput.addEventListener("compositionend", (event) => {
    isComposing = false;
    if (event.data) {
      processSandboxText(event.data);
    }
  });

  els.sandboxInput.addEventListener("input", (event) => {
    if (isComposing || event.isComposing || event.inputType === "insertCompositionText") {
      return;
    }
    if (event.inputType === "deleteContentBackward") {
      processSandboxBackspace();
    } else if (event.inputType === "insertLineBreak") {
      processSandboxText("\n");
    } else if (event.inputType === "insertText" && event.data) {
      processSandboxText(event.data);
    } else {
      adapter.resetContext();
      knownText = textBeforeCaret();
    }
  });

  // OAuth & Sync events
  els.oauthSigninBtn.addEventListener("click", async () => {
    const clientId = els.oauthClientId.value.trim();
    if (!clientId) {
      showBanner("Enter your Google OAuth Client ID before starting PKCE sign-in.", "warn");
      return;
    }
    try {
      const pkce = await generatePkcePair();
      sessionStorage.setItem(PKCE_VERIFIER_KEY, pkce.codeVerifier);
      sessionStorage.setItem(PKCE_STATE_KEY, pkce.state);
      sessionStorage.setItem(PKCE_CLIENT_ID_KEY, clientId);
      const authUrl = buildWebPwaAuthUrl({
        clientId,
        redirectUri: getCleanRedirectUri(),
        codeChallenge: pkce.codeChallenge,
        state: pkce.state,
      });
      window.location.assign(authUrl);
    } catch (err) {
      showBanner(`Unable to initiate OAuth PKCE: ${err.message}`, "error");
    }
  });

  els.oauthSignoutBtn.addEventListener("click", async () => {
    const tok = session.accessToken;
    session.accessToken = null;
    session.accountSub = null;
    els.e2eePassphrase.value = "";
    if (tok) {
      await revokeOAuthToken(tok, window.fetch.bind(window)).catch(() => false);
    }
    await refreshAllViews();
    showBanner("Disconnected and revoked Google OAuth session.", "info");
  });

  els.syncNowBtn.addEventListener("click", async () => {
    if (!session.accessToken || !session.accountSub) {
      showBanner("Sign in with Google first before syncing.", "warn");
      return;
    }
    const passphrase = els.e2eePassphrase.value;
    try {
      const report = await syncClient.syncOnce({
        accessToken: session.accessToken,
        accountSub: session.accountSub,
        passphrase,
      });
      await refreshAllViews();
      showBanner(
        `Sync complete (epoch ${report.syncEpoch}): pushed ${report.pushedDeltas}, pulled ${report.pulledDeltas}, merged ${report.mergedSnippets}, conflicts ${report.conflictsRecorded}.`,
        "success",
      );
    } catch (err) {
      showBanner(`Sync failed: ${err.message}`, "error");
    }
  });

  els.compactNowBtn.addEventListener("click", async () => {
    if (!session.accessToken || !session.accountSub) {
      showBanner("Sign in with Google first before compacting.", "warn");
      return;
    }
    try {
      const res = await syncClient.compactNow({
        accessToken: session.accessToken,
        accountSub: session.accountSub,
        passphrase: els.e2eePassphrase.value,
      });
      await refreshAllViews();
      showBanner(
        res.compacted
          ? `Compacted deltas into encrypted snapshot epoch ${res.syncEpoch}.`
          : "Another device compacted at the same moment, so there was nothing left to compact.",
        res.compacted ? "success" : "info",
      );
    } catch (err) {
      showBanner(`Compaction failed: ${err.message}`, "error");
    }
  });

  // Explicit 1-click Account & Synced Data Deletion flow with explicit UI confirmation
  els.deleteAccountBtn.addEventListener("click", () => {
    els.deleteConfirmBox.classList.remove("hidden");
  });
  els.cancelDeleteBtn.addEventListener("click", () => {
    els.deleteConfirmBox.classList.add("hidden");
  });
  els.confirmDeleteBtn.addEventListener("click", async () => {
    try {
      const result = await syncClient.deleteAccountAndCloudData({
        accessToken: session.accessToken,
        revokeFn: (token) => revokeOAuthToken(token, window.fetch.bind(window)),
      });
      // Until the deletion has succeeded, the session is needed to try again.
      session.accessToken = null;
      session.accountSub = null;
      els.e2eePassphrase.value = "";
      els.deleteConfirmBox.classList.add("hidden");
      resetEditor();
      await refreshAllViews();
      showBanner(describeDeletion(result), result.revokedToken ? "success" : "warn");
    } catch (err) {
      showBanner(`Data deletion encountered an error: ${err.message}`, "error");
    }
  });

  if ("serviceWorker" in navigator) {
    navigator.serviceWorker.register("./sw.js").catch(() => {
      // Non-fatal in private tabs or restricted localhost previews.
    });
  }

  await refreshAllViews();
}

bootstrapApp();
