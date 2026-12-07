function sendRpc(message) {
  return new Promise((resolve, reject) => {
    chrome.runtime.sendMessage(message, (res) => {
      if (chrome.runtime.lastError) {
        reject(new Error(chrome.runtime.lastError.message));
        return;
      }
      if (!res?.ok) {
        reject(new Error(res?.error || "Extension RPC error"));
        return;
      }
      resolve(res.data);
    });
  });
}

function showBanner(text) {
  const el = document.getElementById("opt-banner");
  if (!el) {
    return;
  }
  el.textContent = text;
  el.classList.remove("hidden");
}

function resetForm() {
  document.getElementById("opt-id").value = "";
  document.getElementById("opt-trigger").value = "";
  document.getElementById("opt-replacement").value = "";
  document.getElementById("opt-boundary").value = "WordBoundary";
  document.getElementById("opt-case-mode").value = "Exact";
  document.getElementById("opt-platform-exclusions").value = "";
}

async function refreshOptions() {
  const [state, snippets] = await Promise.all([
    sendRpc({ type: "getState" }),
    sendRpc({ type: "listSnippets" }),
  ]);

  document.getElementById("opt-engine-badge").textContent =
    `Engine: ${state.engineMode} · ${state.activeCount} active`;
  document.getElementById("opt-sync-badge").textContent = state.signedIn
    ? "Sync: Google Drive Signed In"
    : "Sync: Local Only";
  document.getElementById("opt-client-id").value = state.oauthClientId || "";
  document.getElementById("opt-redirect-uri").value = state.redirectUri || "";

  const listEl = document.getElementById("opt-snippet-list");
  const searchEl = document.getElementById("opt-search");

  function renderList() {
    const q = String(searchEl.value || "").trim().toLowerCase();
    listEl.replaceChildren();
    const active = (snippets || []).filter(
      (s) =>
        !s.deleted &&
        (!q ||
          s.trigger.toLowerCase().includes(q) ||
          String(s.replacement || "").toLowerCase().includes(q)),
    );
    for (const s of active) {
      const li = document.createElement("li");
      li.className = "item-row";

      const info = document.createElement("div");
      info.textContent = `${s.trigger} → ${s.replacement}`;

      const actions = document.createElement("div");
      actions.className = "toolbar";

      const editBtn = document.createElement("button");
      editBtn.type = "button";
      editBtn.className = "btn";
      editBtn.textContent = "Edit";
      editBtn.onclick = () => {
        document.getElementById("opt-id").value = s.id || "";
        document.getElementById("opt-trigger").value = s.trigger || "";
        document.getElementById("opt-replacement").value = s.replacement || "";
        document.getElementById("opt-boundary").value = s.boundary || "WordBoundary";
        document.getElementById("opt-case-mode").value = s.case_mode || "Exact";
        document.getElementById("opt-platform-exclusions").value = (
          s.platform_exclusions || []
        ).join(", ");
      };

      const delBtn = document.createElement("button");
      delBtn.type = "button";
      delBtn.className = "btn btn-danger";
      delBtn.textContent = "Delete";
      delBtn.onclick = async () => {
        await sendRpc({ type: "deleteSnippet", id: s.id });
        showBanner(`Deleted snippet ${s.trigger}`);
        await refreshOptions();
      };

      actions.appendChild(editBtn);
      actions.appendChild(delBtn);
      li.appendChild(info);
      li.appendChild(actions);
      listEl.appendChild(li);
    }
  }

  renderList();
  searchEl.oninput = renderList;
}

document.addEventListener("DOMContentLoaded", async () => {
  await refreshOptions().catch((err) => showBanner(err.message));

  document.getElementById("opt-snippet-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    const platformExcl = document
      .getElementById("opt-platform-exclusions")
      .value.split(",")
      .map((s) => s.trim())
      .filter(Boolean);
    await sendRpc({
      type: "upsertSnippet",
      snippet: {
        id: document.getElementById("opt-id").value || undefined,
        trigger: document.getElementById("opt-trigger").value,
        replacement: document.getElementById("opt-replacement").value,
        boundary: document.getElementById("opt-boundary").value,
        case_mode: document.getElementById("opt-case-mode").value,
        platform_exclusions: platformExcl,
      },
    });
    resetForm();
    showBanner("Saved ChromeOS snippet locally.");
    await refreshOptions();
  });

  document.getElementById("opt-clear-btn").onclick = resetForm;

  document.getElementById("opt-export-btn").onclick = async () => {
    const data = await sendRpc({ type: "exportJson" });
    const blob = new Blob([JSON.stringify(data, null, 2)], { type: "application/json" });
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    a.href = url;
    a.download = "chromeos-text-expander-backup.json";
    a.click();
    URL.revokeObjectURL(url);
  };

  document.getElementById("opt-save-client-btn").onclick = async () => {
    const clientId = document.getElementById("opt-client-id").value;
    await sendRpc({ type: "saveOAuthClientId", clientId });
    showBanner("Saved OAuth Client ID.");
  };

  document.getElementById("opt-signin-btn").onclick = async () => {
    const clientId = document.getElementById("opt-client-id").value;
    await sendRpc({ type: "startOAuthSignIn", clientId });
    showBanner("Signed in to Google Drive appDataFolder via PKCE.");
    await refreshOptions();
  };

  document.getElementById("opt-signout-btn").onclick = async () => {
    await sendRpc({ type: "disconnectOAuth" });
    showBanner("Disconnected Google OAuth session.");
    await refreshOptions();
  };

  document.getElementById("opt-wipe-btn").onclick = async () => {
    await sendRpc({ type: "wipeAllData" });
    showBanner("Wiped local ChromeOS vault and OAuth session.");
    await refreshOptions();
  };
});
