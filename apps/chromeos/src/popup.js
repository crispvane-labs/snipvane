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

function showStatus(text) {
  const el = document.getElementById("chromeos-popup-status");
  if (!el) {
    return;
  }
  el.textContent = text;
  el.classList.remove("hidden");
}

async function renderPopup() {
  const [state, snippets] = await Promise.all([
    sendRpc({ type: "getState" }),
    sendRpc({ type: "listSnippets" }),
  ]);

  const badge = document.getElementById("chromeos-engine-badge");
  const pauseEl = document.getElementById("chromeos-pause-toggle");
  const imeLabel = document.getElementById("chromeos-ime-label");
  const listEl = document.getElementById("chromeos-snippet-list");
  const searchEl = document.getElementById("chromeos-search");

  badge.textContent = `Engine: ${state.engineMode} · ${state.activeCount} active`;
  pauseEl.checked = Boolean(state.paused);
  imeLabel.textContent = state.paused
    ? "IME Paused (Password-Safe)"
    : state.imeState?.activeEngineId
      ? `Active IME: ${state.imeState.activeEngineId}`
      : "Ready (Enable SnipVane in ChromeOS Input Methods)";

  function paintList(query) {
    const q = String(query || "").trim().toLowerCase();
    listEl.replaceChildren();
    const filtered = (snippets || []).filter(
      (s) =>
        s.enabled !== false &&
        !s.deleted &&
        (!q ||
          s.trigger.toLowerCase().includes(q) ||
          String(s.replacement || "").toLowerCase().includes(q)),
    );

    if (filtered.length === 0) {
      const empty = document.createElement("li");
      empty.className = "snippet-item";
      empty.textContent = "No matching ChromeOS snippets yet.";
      listEl.appendChild(empty);
      return;
    }

    for (const s of filtered) {
      const li = document.createElement("li");
      li.className = "snippet-item";

      const left = document.createElement("div");
      const trig = document.createElement("div");
      trig.className = "snippet-trigger";
      trig.textContent = s.trigger;
      const prev = document.createElement("div");
      prev.className = "snippet-preview";
      prev.textContent = s.replacement;
      left.appendChild(trig);
      left.appendChild(prev);

      const copyBtn = document.createElement("button");
      copyBtn.type = "button";
      copyBtn.className = "btn";
      copyBtn.textContent = "Copy";
      copyBtn.addEventListener("click", async () => {
        let expanded;
        try {
          expanded = await sendRpc({ type: "expandByTrigger", trigger: s.trigger });
        } catch (err) {
          showStatus(`This snippet cannot be expanded: ${err.message}`);
          return;
        }
        if (expanded?.text && navigator.clipboard?.writeText) {
          await navigator.clipboard.writeText(expanded.text);
          showStatus(`Copied expansion for ${s.trigger}`);
        }
      });

      li.appendChild(left);
      li.appendChild(copyBtn);
      listEl.appendChild(li);
    }
  }

  paintList(searchEl.value);
  searchEl.oninput = () => paintList(searchEl.value);
  pauseEl.onchange = async () => {
    const next = await sendRpc({ type: "setPaused", paused: pauseEl.checked });
    showStatus(next.paused ? "ChromeOS IME expansion paused." : "ChromeOS IME active.");
    await renderPopup();
  };
  document.getElementById("chromeos-open-options").onclick = () => {
    chrome.runtime.openOptionsPage();
  };
}

document.addEventListener("DOMContentLoaded", () => {
  renderPopup().catch((err) => showStatus(err.message));
});
