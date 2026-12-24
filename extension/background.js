const DEFAULT_API = "http://127.0.0.1:8765";

async function getSettings() {
  const saved = await chrome.storage.local.get(["apiBase", "token"]);
  return {
    apiBase: (saved.apiBase || DEFAULT_API).replace(/\/+$/, ""),
    token: saved.token || ""
  };
}

async function requestRuntime(path, options = {}) {
  const settings = await getSettings();
  const headers = { ...(options.headers || {}) };
  if (settings.token) headers["X-PhatAgent-Token"] = settings.token;
  const response = await fetch(settings.apiBase + path, {
    ...options,
    headers,
    cache: "no-store"
  });
  const payload = await response.json().catch(() => ({}));
  if (!response.ok) {
    throw new Error(payload.message || payload.error || ("Runtime HTTP " + response.status));
  }
  return payload;
}

chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
  if (!message || !["PHATAGENT_EXECUTE", "PHATAGENT_HEALTH"].includes(message.type)) return false;

  (async () => {
    if (message.type === "PHATAGENT_HEALTH") {
      const health = await requestRuntime("/health");
      return { ok: true, health };
    }

    const task = message.task;
    if (!task || task.protocol !== "phatagent/v1" || !Array.isArray(task.steps)) {
      throw new Error("Task payload is not a valid phatagent/v1 object.");
    }
    const result = await requestRuntime("/v1/execute", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(task)
    });
    return { ok: true, result };
  })().then(sendResponse).catch(error => {
    sendResponse({ ok: false, error: String(error && error.message ? error.message : error) });
  });

  return true;
});
