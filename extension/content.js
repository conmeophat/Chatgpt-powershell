(() => {
  "use strict";

  const MESSAGE_SELECTOR = '[data-message-author-role="assistant"]';
  const ATTACHED = "data-phatagent-bridge-attached";

  function extractTask(pre) {
    const code = pre.querySelector("code") || pre;
    const text = (code.innerText || code.textContent || "").trim();
    if (!text || text.length > 2500000) return null;
    try {
      const task = JSON.parse(text);
      if (task && task.protocol === "phatagent/v1" && Array.isArray(task.steps)) return task;
    } catch (_) {}
    return null;
  }

  function describeStep(step) {
    const type = String(step.type || "unknown");
    if (type === "file.write") return type + " → " + String(step.path || "");
    if (type === "file.read" || type === "file.list") return type + " → " + String(step.path || ".");
    if (type === "process.run") return type + " → " + String(step.executable || "") + " " + (step.arguments || []).join(" ");
    if (type === "browser.open") return type + " → " + String(step.url || "");
    if (type === "computer.click") return type + " → (" + step.x + ", " + step.y + ")";
    if (type === "computer.type") return type + " → " + String(step.text || "").slice(0, 70);
    if (type === "computer.key") return type + " → " + String(step.keys || "");
    return type;
  }

  function makeButton(label, title) {
    const button = document.createElement("button");
    button.type = "button";
    button.textContent = label;
    button.title = title || label;
    button.style.cssText = "border:1px solid #64748b;border-radius:8px;padding:7px 11px;margin:6px 8px 6px 0;background:#1e293b;color:#fff;font:600 12px system-ui;cursor:pointer";
    return button;
  }

  function fillAndSend(text) {
    const editor = document.querySelector("#prompt-textarea") ||
      document.querySelector('[data-testid="chat-input"]') ||
      document.querySelector('div[contenteditable="true"][data-placeholder]') ||
      document.querySelector('textarea');
    if (!editor) throw new Error("Không tìm thấy ô nhập ChatGPT. Hãy sao chép kết quả và gửi thủ công.");

    const current = ("value" in editor ? editor.value : editor.innerText || "").trim();
    if (current && !window.confirm("Ô chat đang có nội dung. Thay thế bản nháp hiện tại bằng kết quả PhatAgent?")) {
      throw new Error("Đã giữ nguyên bản nháp trong ô chat.");
    }

    editor.focus();
    if ("value" in editor) {
      const prototype = Object.getPrototypeOf(editor);
      const setter = Object.getOwnPropertyDescriptor(prototype, "value")?.set;
      if (setter) setter.call(editor, text); else editor.value = text;
      editor.dispatchEvent(new Event("input", { bubbles: true }));
    } else {
      editor.replaceChildren();
      document.execCommand("insertText", false, text);
      editor.dispatchEvent(new InputEvent("input", { bubbles: true, inputType: "insertText", data: text }));
    }

    window.setTimeout(() => {
      const send = document.querySelector('[data-testid="send-button"]') ||
        document.querySelector('button[aria-label="Send prompt"]') ||
        document.querySelector('button[data-testid*="send"]');
      if (send && !send.disabled) send.click();
    }, 350);
  }

  function attach(pre, task) {
    if (pre.hasAttribute(ATTACHED)) return;
    pre.setAttribute(ATTACHED, "1");

    const panel = document.createElement("div");
    panel.style.cssText = "display:flex;flex-wrap:wrap;align-items:center;gap:4px;margin:6px 0;padding:8px 10px;border:1px solid #64748b55;border-radius:10px;background:#0f172a0d";
    const run = makeButton("▶ Chạy bằng PowerShell", "Review and execute this task on your Windows PC");
    const status = document.createElement("span");
    status.style.cssText = "font:12px system-ui;color:inherit;white-space:pre-wrap";
    panel.append(run, status);
    pre.insertAdjacentElement("afterend", panel);

    run.addEventListener("click", async () => {
      const preview = task.steps.map((step, index) => (index + 1) + ". " + describeStep(step)).join("\n");
      const confirmation = "PhatAgent sẽ thực hiện nhiệm vụ:\n\n" + task.title + "\n\n" + preview + "\n\nChỉ tiếp tục nếu bạn đã kiểm tra các thao tác trên.";
      if (!window.confirm(confirmation)) return;

      run.disabled = true;
      run.textContent = "Đang thực thi…";
      status.textContent = "Đang kết nối PowerShell Runtime…";
      try {
        const response = await chrome.runtime.sendMessage({ type: "PHATAGENT_EXECUTE", task });
        if (!response || !response.ok) throw new Error(response?.error || "Không nhận được phản hồi runtime.");
        const result = response.result;
        status.textContent = result.success ? "✓ Hoàn thành " + result.completed_steps + " bước." : "⚠ Có bước thất bại.";
        run.textContent = "✓ Đã chạy";
        run.disabled = true;

        const sendBack = makeButton("↩ Gửi kết quả về ChatGPT");
        const copy = makeButton("Sao chép kết quả");
        panel.append(sendBack, copy);
        const resultText = "Kết quả thực thi PhatAgent:\n\n" + JSON.stringify(result, null, 2) +
          "\n\nHãy phân tích kết quả, sửa lỗi nếu có và tạo gói phatagent/v1 tiếp theo khi cần.";
        copy.addEventListener("click", async () => {
          try {
            await navigator.clipboard.writeText(resultText);
            status.textContent = "Đã sao chép kết quả.";
          } catch (_) {
            status.textContent = "Không thể truy cập clipboard của trình duyệt.";
          }
        });
        sendBack.addEventListener("click", () => {
          try {
            fillAndSend(resultText);
            status.textContent = "Đã gửi kết quả vào ChatGPT.";
            sendBack.disabled = true;
          } catch (error) {
            status.textContent = error.message;
          }
        });
      } catch (error) {
        status.textContent = "Lỗi: " + error.message;
        run.disabled = false;
        run.textContent = "Thử lại";
      }
    });
  }

  function scan() {
    document.querySelectorAll(MESSAGE_SELECTOR).forEach(message => {
      message.querySelectorAll("pre").forEach(pre => {
        if (pre.hasAttribute(ATTACHED)) return;
        const task = extractTask(pre);
        if (task) attach(pre, task);
      });
    });
  }

  let scanQueued = false;
  const observer = new MutationObserver(() => {
    if (scanQueued) return;
    scanQueued = true;
    queueMicrotask(() => {
      scanQueued = false;
      scan();
    });
  });

  function start() {
    scan();
    observer.observe(document.body, { childList: true, subtree: true });
  }

  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", start, { once: true });
  else start();
})();
