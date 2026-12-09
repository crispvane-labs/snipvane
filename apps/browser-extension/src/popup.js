import { getBrowserApi } from "./browser-api.js";

async function initPopup() {
  const api = getBrowserApi();

  const els = {
    engineBadge: document.getElementById("popup-engine-badge"),
    pauseToggle: document.getElementById("popup-pause-toggle"),
    status: document.getElementById("popup-status"),
    siteOriginLabel: document.getElementById("site-origin-label"),
    toggleSiteBtn: document.getElementById("toggle-site-btn"),
    search: document.getElementById("popup-search"),
    list: document.getElementById("popup-snippet-list"),
    openOptionsBtn: document.getElementById("open-options-btn"),
  };

  function showStatus(msg, isError = false) {
    els.status.textContent = msg;
    els.status.className = isError ? "status-msg error" : "status-msg";
  }

  let currentState = await api.runtime.sendMessage({ type: "GET_STATE" });
  let currentTabUrl = null;
  let currentOriginPattern = null;
  let currentHostname = "";
  let isSiteApproved = false;

  async function refreshTabPermissionStatus() {
    const tabs = await api.tabs.query({ active: true, currentWindow: true });
    const tab = tabs?.[0];
    if (!tab?.url) {
      els.siteOriginLabel.textContent = "Unavailable tab";
      els.toggleSiteBtn.disabled = true;
      els.toggleSiteBtn.textContent = "Unavailable";
      return;
    }
    try {
      const parsed = new URL(tab.url);
      if (parsed.protocol !== "https:" && !(parsed.protocol === "http:" && parsed.hostname === "localhost")) {
        els.siteOriginLabel.textContent = `${parsed.protocol} (restricted browser page)`;
        els.toggleSiteBtn.disabled = true;
        els.toggleSiteBtn.textContent = "Unsupported";
        return;
      }
      currentTabUrl = parsed;
      currentHostname = parsed.hostname;
      currentOriginPattern = `${parsed.origin}/*`;
      els.siteOriginLabel.textContent = parsed.origin;

      const granted = await api.permissions.contains({ origins: [currentOriginPattern] });
      isSiteApproved = granted;
      els.toggleSiteBtn.disabled = false;
      els.toggleSiteBtn.textContent = granted ? "Disable Auto-Expand" : "Enable on This Site";
      els.toggleSiteBtn.className = granted ? "btn btn-sm" : "btn btn-sm btn-primary";
    } catch {
      els.siteOriginLabel.textContent = "Restricted page";
      els.toggleSiteBtn.disabled = true;
      els.toggleSiteBtn.textContent = "Unsupported";
    }
  }

  function renderSnippets() {
    const snippets = (currentState?.snippets || []).filter((s) => s.enabled !== false);
    const query = els.search.value.trim().toLowerCase();
    const filtered = snippets.filter(
      (s) =>
        !query ||
        s.trigger.toLowerCase().includes(query) ||
        s.replacement.toLowerCase().includes(query),
    );

    els.list.textContent = "";
    if (filtered.length === 0) {
      const li = document.createElement("li");
      li.className = "snippet-item";
      li.textContent = "No matching snippets.";
      els.list.appendChild(li);
      return;
    }

    for (const s of filtered) {
      const li = document.createElement("li");
      li.className = "snippet-item";

      const head = document.createElement("div");
      head.className = "snippet-head";

      const chip = document.createElement("span");
      chip.className = "trigger-chip";
      chip.textContent = s.trigger;

      const actions = document.createElement("div");
      actions.className = "actions";

      const insertBtn = document.createElement("button");
      insertBtn.type = "button";
      insertBtn.className = "btn btn-sm btn-primary";
      insertBtn.textContent = "Insert";
      insertBtn.addEventListener("click", async () => {
        const res = await api.runtime.sendMessage({
          type: "INSERT_INTO_ACTIVE_TAB",
          trigger: s.trigger,
          hostname: currentHostname,
        });
        if (res?.inserted) {
          showStatus(`Inserted "${s.trigger}" into active field.`);
        } else {
          showStatus(res?.reason || res?.error || "Focus an editable input field on the page first.", true);
        }
      });

      const copyBtn = document.createElement("button");
      copyBtn.type = "button";
      copyBtn.className = "btn btn-sm";
      copyBtn.textContent = "Copy";
      copyBtn.addEventListener("click", async () => {
        const res = await api.runtime.sendMessage({
          type: "EXPAND_TRIGGER",
          trigger: s.trigger,
          hostname: currentHostname,
        });
        if (!res?.ok) {
          showStatus(`This snippet cannot be expanded: ${res?.error}`, true);
          return;
        }
        const text = res.expanded?.text ?? s.replacement;
        try {
          await navigator.clipboard.writeText(text);
          showStatus(`Copied "${s.trigger}" expansion to clipboard.`);
        } catch {
          showStatus("Clipboard permission unavailable in popup.", true);
        }
      });

      actions.append(insertBtn, copyBtn);
      head.append(chip, actions);

      const preview = document.createElement("pre");
      preview.className = "snippet-body";
      preview.textContent = s.replacement;

      li.append(head, preview);
      els.list.appendChild(li);
    }
  }

  function applyHeaderState() {
    els.engineBadge.textContent =
      currentState?.engineMode === "rust-wasm" ? "Engine: Rust Wasm" : "Engine: JS Fallback";
    els.engineBadge.className = currentState?.engineMode === "rust-wasm" ? "pill pill-ok" : "pill";
    els.pauseToggle.checked = Boolean(currentState?.paused);
  }

  els.pauseToggle.addEventListener("change", async () => {
    const res = await api.runtime.sendMessage({
      type: "SET_PAUSED",
      paused: els.pauseToggle.checked,
    });
    currentState.paused = Boolean(res?.paused);
    showStatus(currentState.paused ? "Expansion paused across sites." : "Expansion resumed.");
  });

  els.toggleSiteBtn.addEventListener("click", async () => {
    if (!currentOriginPattern) {
      return;
    }
    const origins = [currentOriginPattern];
    // Firefox only allows asking for a permission in a click before anything else is awaited.
    const change = isSiteApproved ? api.permissions.remove({ origins }) : api.permissions.request({ origins });
    try {
      const isChanged = await change;
      if (!isChanged) {
        showStatus(isSiteApproved ? "The site could not be switched off." : "Site permission request declined.", true);
      } else {
        await api.runtime.sendMessage({ type: "SYNC_CONTENT_SCRIPTS" });
        showStatus(
          isSiteApproved
            ? `Switched off auto-expand on ${currentTabUrl.origin}.`
            : `Switched on auto-expand on ${currentTabUrl.origin}. Reload pages of this site that are already open.`,
        );
      }
    } catch (err) {
      showStatus(err.message, true);
    }
    await refreshTabPermissionStatus();
  });

  els.search.addEventListener("input", renderSnippets);
  els.openOptionsBtn.addEventListener("click", () => {
    api.runtime.openOptionsPage();
  });

  applyHeaderState();
  renderSnippets();
  await refreshTabPermissionStatus();
}

initPopup();
