import { getBrowserApi } from "./browser-api.js";
import { createCryptoProvider } from "./crypto.js";
import { formatLocalDate } from "./engine.js";

function parseCommaList(val) {
  return String(val || "")
    .split(",")
    .map((s) => s.trim())
    .filter(Boolean);
}

function downloadFile(filename, textOrBlob, mimeType = "application/json") {
  const blob =
    textOrBlob instanceof Blob ? textOrBlob : new Blob([textOrBlob], { type: mimeType });
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  a.remove();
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

async function initOptions() {
  const api = getBrowserApi();
  const cryptoProvider = createCryptoProvider(null);

  const els = {
    engineBadge: document.getElementById("opt-engine-badge"),
    cryptoBadge: document.getElementById("opt-crypto-badge"),
    syncBadge: document.getElementById("opt-sync-badge"),
    banner: document.getElementById("opt-banner"),
    tabButtons: Array.from(document.querySelectorAll(".tab-btn")),
    panels: {
      vault: document.getElementById("panel-vault"),
      sites: document.getElementById("panel-sites"),
      conflicts: document.getElementById("panel-conflicts"),
      sync: document.getElementById("panel-sync"),
    },
    conflictCount: document.getElementById("opt-conflict-count"),
    search: document.getElementById("opt-search"),
    newBtn: document.getElementById("opt-new-btn"),
    exportJsonBtn: document.getElementById("opt-export-json-btn"),
    exportEncBtn: document.getElementById("opt-export-enc-btn"),
    importInput: document.getElementById("opt-import-input"),
    snippetList: document.getElementById("opt-snippet-list"),
    editorTitle: document.getElementById("opt-editor-title"),
    form: document.getElementById("opt-snippet-form"),
    id: document.getElementById("opt-id"),
    trigger: document.getElementById("opt-trigger"),
    replacement: document.getElementById("opt-replacement"),
    macroButtons: Array.from(document.querySelectorAll(".macro-btn")),
    boundary: document.getElementById("opt-boundary"),
    caseMode: document.getElementById("opt-case-mode"),
    folder: document.getElementById("opt-folder"),
    tags: document.getElementById("opt-tags"),
    appExclusions: document.getElementById("opt-app-exclusions"),
    platformExclusions: document.getElementById("opt-platform-exclusions"),
    enabled: document.getElementById("opt-enabled"),
    clearBtn: document.getElementById("opt-clear-btn"),
    sitesList: document.getElementById("opt-sites-list"),
    globalExclusions: document.getElementById("opt-global-exclusions"),
    saveExclusionsBtn: document.getElementById("opt-save-exclusions-btn"),
    conflictList: document.getElementById("opt-conflict-list"),
    clientId: document.getElementById("opt-client-id"),
    redirectUri: document.getElementById("opt-redirect-uri"),
    passphrase: document.getElementById("opt-passphrase"),
    signinBtn: document.getElementById("opt-signin-btn"),
    signoutBtn: document.getElementById("opt-signout-btn"),
    syncBtn: document.getElementById("opt-sync-btn"),
    compactBtn: document.getElementById("opt-compact-btn"),
    syncReadout: document.getElementById("opt-sync-readout"),
    deleteBtn: document.getElementById("opt-delete-btn"),
    deleteConfirm: document.getElementById("opt-delete-confirm"),
    confirmDeleteBtn: document.getElementById("opt-confirm-delete-btn"),
    cancelDeleteBtn: document.getElementById("opt-cancel-delete-btn"),
  };

  function showBanner(msg, tone = "info") {
    els.banner.textContent = msg;
    els.banner.className = `banner ${tone === "info" ? "" : tone}`.trim();
  }

  /** Asks the background. If that fails, the banner says why, and the result is `null`. */
  async function request(message) {
    const res = await api.runtime.sendMessage(message);
    if (!res?.ok) {
      showBanner(res?.error || "The extension did not answer. Reload this page and try again.", "error");
      return null;
    }
    return res;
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

  function resetEditor() {
    els.editorTitle.textContent = "Create Snippet";
    els.id.value = "";
    els.trigger.value = "";
    els.replacement.value = "";
    els.boundary.value = "WordBoundary";
    els.caseMode.value = "Exact";
    els.folder.value = "";
    els.tags.value = "";
    els.appExclusions.value = "";
    els.platformExclusions.value = "";
    els.enabled.checked = true;
  }

  function populateEditor(s) {
    els.editorTitle.textContent = `Edit ${s.trigger}`;
    els.id.value = s.id;
    els.trigger.value = s.trigger;
    els.replacement.value = s.replacement;
    els.boundary.value = s.boundary;
    els.caseMode.value = s.case_mode;
    els.folder.value = s.folder || "";
    els.tags.value = (s.tags || []).join(", ");
    els.appExclusions.value = (s.app_exclusions || []).join(", ");
    els.platformExclusions.value = (s.platform_exclusions || []).join(", ");
    els.enabled.checked = s.enabled !== false;
  }

  async function refreshAll() {
    const state = await api.runtime.sendMessage({ type: "GET_STATE" });
    if (!state?.ok) {
      showBanner(state?.error || "Unable to load extension state.", "error");
      return;
    }

    els.engineBadge.textContent =
      state.engineMode === "rust-wasm" ? "Engine: Rust Wasm" : "Engine: JS Fallback";
    els.engineBadge.className = state.engineMode === "rust-wasm" ? "pill pill-ok" : "pill";

    els.cryptoBadge.textContent = state.hasWasmDriveE2ee
      ? "Crypto: Wasm Argon2id + XChaCha20"
      : "Crypto: Local AES-GCM (Wasm E2EE Pending)";
    els.cryptoBadge.className = state.hasWasmDriveE2ee ? "pill pill-ok" : "pill pill-warn";

    els.syncBadge.textContent = state.signedIn ? "Sync: Signed In" : "Sync: Local Only";
    els.syncBadge.className = state.signedIn ? "pill pill-ok" : "pill";

    els.signoutBtn.disabled = !state.signedIn;
    els.syncBtn.disabled = !state.signedIn;
    els.compactBtn.disabled = !state.signedIn;

    els.redirectUri.value = state.redirectUri || "";
    if (!els.clientId.value && state.oauthClientId) {
      els.clientId.value = state.oauthClientId;
    }
    els.globalExclusions.value = (state.preferences?.global_app_exclusions || []).join(", ");

    // Render snippets
    const query = els.search.value.trim().toLowerCase();
    const visible = (state.snippets || []).filter(
      (s) =>
        !query ||
        s.trigger.toLowerCase().includes(query) ||
        s.replacement.toLowerCase().includes(query) ||
        String(s.folder || "").toLowerCase().includes(query),
    );
    els.snippetList.textContent = "";
    if (visible.length === 0) {
      const li = document.createElement("li");
      li.className = "meta-note";
      li.textContent = "No snippets match the filter.";
      els.snippetList.appendChild(li);
    }
    for (const s of visible) {
      const li = document.createElement("li");
      li.className = "list-card";

      const head = document.createElement("div");
      head.className = "list-head";
      const chip = document.createElement("span");
      chip.className = "trigger-chip";
      chip.textContent = s.trigger;

      const actions = document.createElement("div");
      actions.className = "toolbar";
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
        if (await request({ type: "DELETE_SNIPPET", id: s.id })) {
          await refreshAll();
          showBanner(`Deleted "${s.trigger}" (tombstone synced cleanly).`);
        }
      });

      actions.append(editBtn, delBtn);
      head.append(chip, actions);

      const preview = document.createElement("pre");
      preview.className = "code-box";
      preview.textContent = s.replacement;

      li.append(head, preview);
      els.snippetList.appendChild(li);
    }

    // Approved sites
    els.sitesList.textContent = "";
    const origins = state.approvedOrigins || [];
    if (origins.length === 0) {
      const empty = document.createElement("li");
      empty.className = "meta-note";
      empty.textContent = "No site origins approved yet. Enable sites from the toolbar popup.";
      els.sitesList.appendChild(empty);
    } else {
      for (const origin of origins) {
        const li = document.createElement("li");
        li.className = "list-card";
        const row = document.createElement("div");
        row.className = "list-head";
        const span = document.createElement("span");
        span.className = "mono";
        span.textContent = origin;
        const revBtn = document.createElement("button");
        revBtn.type = "button";
        revBtn.className = "btn btn-sm btn-danger";
        revBtn.textContent = "Revoke";
        revBtn.addEventListener("click", async () => {
          const isRemoved = await api.permissions.remove({ origins: [origin] }).catch(() => false);
          await request({ type: "SYNC_CONTENT_SCRIPTS" });
          await refreshAll();
          if (isRemoved) {
            showBanner(`Revoked host permission for ${origin}.`);
          } else {
            showBanner(`${origin} cannot be revoked here. It may be set in the settings of the browser.`, "error");
          }
        });
        row.append(span, revBtn);
        li.appendChild(row);
        els.sitesList.appendChild(li);
      }
    }

    // Conflicts
    const conflicts = state.conflicts || [];
    els.conflictCount.textContent = `(${conflicts.length})`;
    els.conflictList.textContent = "";
    if (conflicts.length === 0) {
      const empty = document.createElement("li");
      empty.className = "meta-note";
      empty.textContent = "No sync conflicts recorded.";
      els.conflictList.appendChild(empty);
    } else {
      conflicts.forEach((c, idx) => {
        const li = document.createElement("li");
        li.className = "list-card";
        const head = document.createElement("div");
        head.className = "list-head";
        const title = document.createElement("strong");
        title.textContent = `${c.trigger} (${new Date(c.detected_at_ms).toISOString()})`;
        const restoreBtn = document.createElement("button");
        restoreBtn.type = "button";
        restoreBtn.className = "btn btn-sm btn-primary";
        restoreBtn.textContent = "Restore Superseded";
        restoreBtn.addEventListener("click", async () => {
          if (await request({ type: "RESTORE_CONFLICT", index: idx })) {
            await refreshAll();
            showBanner(`Restored superseded phrase for "${c.trigger}".`, "success");
          }
        });
        head.append(title, restoreBtn);

        const win = document.createElement("pre");
        win.className = "code-box";
        win.textContent = `Winning: ${c.winning_replacement}`;
        const sup = document.createElement("pre");
        sup.className = "code-box";
        sup.textContent = `Superseded: ${c.superseded_replacement}`;

        li.append(head, win, sup);
        els.conflictList.appendChild(li);
      });
    }

    els.syncReadout.textContent = JSON.stringify(
      {
        device_id: state.deviceId,
        sync_epoch: state.syncMeta?.sync_epoch || 0,
        e2ee_enabled: Boolean(state.syncMeta?.e2ee_enabled),
        account_sub_hash: state.syncMeta?.account_sub_hash || "(not synced)",
        pending_outbox_snippets: state.outboxCount || 0,
        last_synced_at: state.syncMeta?.last_synced_at_ms
          ? new Date(state.syncMeta.last_synced_at_ms).toISOString()
          : "Never",
      },
      null,
      2,
    );
  }

  els.search.addEventListener("input", refreshAll);
  els.newBtn.addEventListener("click", () => {
    resetEditor();
    els.trigger.focus();
  });
  els.clearBtn.addEventListener("click", resetEditor);

  for (const btn of els.macroButtons) {
    btn.addEventListener("click", () => {
      const token = btn.dataset.macro || "";
      const start = els.replacement.selectionStart ?? els.replacement.value.length;
      const end = els.replacement.selectionEnd ?? els.replacement.value.length;
      els.replacement.value =
        els.replacement.value.slice(0, start) + token + els.replacement.value.slice(end);
      els.replacement.focus();
      els.replacement.selectionStart = els.replacement.selectionEnd = start + token.length;
    });
  }

  els.form.addEventListener("submit", async (e) => {
    e.preventDefault();
    const trigger = els.trigger.value.trim();
    if (!trigger) {
      showBanner("Enter a trigger for the snippet.", "warn");
      return;
    }
    const res = await request({
      type: "UPSERT_SNIPPET",
      snippet: {
        id: els.id.value.trim() || undefined,
        trigger,
        replacement: els.replacement.value,
        boundary: els.boundary.value,
        case_mode: els.caseMode.value,
        folder: els.folder.value.trim() || null,
        tags: parseCommaList(els.tags.value),
        app_exclusions: parseCommaList(els.appExclusions.value),
        platform_exclusions: parseCommaList(els.platformExclusions.value),
        enabled: els.enabled.checked,
      },
    });
    if (res) {
      resetEditor();
      await refreshAll();
      showBanner(`Saved "${res.snippet.trigger}".`, "success");
    }
  });

  els.exportJsonBtn.addEventListener("click", async () => {
    const res = await request({ type: "EXPORT_VAULT" });
    if (!res) {
      return;
    }
    downloadFile(`ext-vault-${formatLocalDate()}.json`, JSON.stringify(res.vault, null, 2));
    showBanner("Exported plaintext JSON vault.");
  });

  els.exportEncBtn.addEventListener("click", async () => {
    const pass = els.passphrase.value;
    if (!pass) {
      showBanner("Enter a passphrase in Sync & Account first.", "warn");
      switchTab("sync");
      return;
    }
    const res = await request({ type: "EXPORT_VAULT" });
    if (!res) {
      return;
    }
    const env = await cryptoProvider.localEncryptJson(pass, res.vault);
    downloadFile(`ext-vault-${formatLocalDate()}.txpbackup.json`, JSON.stringify(env, null, 2));
    showBanner("Exported encrypted AES-GCM backup.", "success");
  });

  els.importInput.addEventListener("change", async () => {
    const file = els.importInput.files?.[0];
    if (!file) {
      return;
    }
    try {
      let payload = JSON.parse(await file.text());
      if (payload?.format === "txp-local-aesgcm-v1") {
        if (!els.passphrase.value) {
          throw new Error("Enter the backup passphrase in Sync & Account before importing");
        }
        payload = await cryptoProvider.localDecryptJson(els.passphrase.value, payload);
      }
      const list = Array.isArray(payload) ? payload : payload?.snippets;
      if (!Array.isArray(list)) {
        throw new Error("The file does not contain a list of snippets");
      }
      const res = await api.runtime.sendMessage({ type: "IMPORT_SNIPPETS", snippets: list });
      if (!res?.ok) {
        throw new Error(res?.error || "The extension did not answer");
      }
      await refreshAll();
      showBanner(`Merged ${res.mergedCount} snippet(s).`, "success");
    } catch (err) {
      showBanner(`Import failed: ${err.message}`, "error");
    } finally {
      els.importInput.value = "";
    }
  });

  els.saveExclusionsBtn.addEventListener("click", async () => {
    const res = await request({
      type: "SAVE_PREFERENCES",
      preferences: { global_app_exclusions: parseCommaList(els.globalExclusions.value) },
    });
    if (res) {
      await refreshAll();
      showBanner("Saved global excluded hostnames.", "success");
    }
  });

  els.signinBtn.addEventListener("click", async () => {
    const clientId = els.clientId.value.trim();
    if (!clientId) {
      showBanner("Enter your Google OAuth Client ID first.", "warn");
      return;
    }
    const res = await api.runtime.sendMessage({ type: "START_OAUTH_PKCE", clientId });
    if (res?.ok) {
      await refreshAll();
      showBanner("Google OAuth PKCE sign-in succeeded (drive.appdata only).", "success");
    } else {
      showBanner(res?.error || "OAuth sign-in failed.", "error");
    }
  });

  els.signoutBtn.addEventListener("click", async () => {
    els.passphrase.value = "";
    const res = await request({ type: "SIGN_OUT" });
    if (res) {
      await refreshAll();
      showBanner(res.revokedToken ? "Signed out, and revoked the access to the account." : "Signed out.");
    }
  });

  els.syncBtn.addEventListener("click", async () => {
    const res = await api.runtime.sendMessage({
      type: "SYNC_NOW",
      passphrase: els.passphrase.value,
    });
    if (res?.ok) {
      await refreshAll();
      showBanner(
        `Synced epoch ${res.report.syncEpoch}: pushed ${res.report.pushedDeltas}, pulled ${res.report.pulledDeltas}.`,
        "success",
      );
    } else {
      showBanner(res?.error || "Sync failed.", "error");
    }
  });

  els.compactBtn.addEventListener("click", async () => {
    const res = await api.runtime.sendMessage({
      type: "COMPACT_NOW",
      passphrase: els.passphrase.value,
    });
    if (res?.ok) {
      await refreshAll();
      showBanner(
        res.compacted
          ? `Compacted deltas into snapshot epoch ${res.syncEpoch}.`
          : "Another device compacted at the same moment, so there was nothing left to compact.",
        res.compacted ? "success" : "info",
      );
    } else {
      showBanner(res?.error || "Compaction failed.", "error");
    }
  });

  els.deleteBtn.addEventListener("click", () => els.deleteConfirm.classList.remove("hidden"));
  els.cancelDeleteBtn.addEventListener("click", () => els.deleteConfirm.classList.add("hidden"));
  els.confirmDeleteBtn.addEventListener("click", async () => {
    const res = await request({ type: "DELETE_ACCOUNT_AND_DATA" });
    if (res) {
      els.passphrase.value = "";
      els.deleteConfirm.classList.add("hidden");
      resetEditor();
      await refreshAll();
      showBanner(describeDeletion(res), res.revokedToken ? "success" : "warn");
    }
  });

  await refreshAll();
}

initOptions();
