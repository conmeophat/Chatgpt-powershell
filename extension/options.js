const apiBase = document.getElementById("apiBase");
const token = document.getElementById("token");
const status = document.getElementById("status");

async function load() {
  const saved = await chrome.storage.local.get(["apiBase", "token"]);
  apiBase.value = saved.apiBase || "http://127.0.0.1:8765";
  token.value = saved.token || "";
}
document.getElementById("save").addEventListener("click", async () => {
  try {
    const url = new URL(apiBase.value.trim());
    if (url.protocol !== "http:" || url.hostname !== "127.0.0.1" || url.pathname !== "/" || url.search || url.hash) {
      throw new Error("Chỉ chấp nhận URL http://127.0.0.1[:port].");
    }
    if (token.value.trim().length < 32) throw new Error("Token phải có ít nhất 32 ký tự.");
    await chrome.storage.local.set({ apiBase: url.origin, token: token.value.trim() });
    status.textContent = "Đã lưu cấu hình.";
  } catch (error) {
    status.textContent = "Lỗi: " + error.message;
  }
});
document.getElementById("test").addEventListener("click", async () => {
  status.textContent = "Đang kiểm tra…";
  try {
    const response = await chrome.runtime.sendMessage({ type: "PHATAGENT_HEALTH" });
    if (!response?.ok) throw new Error(response?.error || "Không kết nối được runtime.");
    status.textContent = "Kết nối thành công: " + response.health.name + " " + response.health.version +
      "\nWorkspace: " + response.health.workspace;
  } catch (error) {
    status.textContent = "Không kết nối được. Hãy bật PowerShell Runtime và kiểm tra token.\n" + error.message;
  }
});
load();
