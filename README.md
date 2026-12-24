# ChatGPT PowerShell Runtime (PhatAgent)

**ChatGPT Free + Windows PowerShell Runtime — không AI local, không OpenAI API trả phí.**

PhatAgent là cầu nối local-first giữa cuộc trò chuyện ChatGPT trên trình duyệt và máy Windows. ChatGPT phân tích nhiệm vụ; tiện ích trình duyệt chuyển một gói nhiệm vụ có cấu trúc tới runtime PowerShell đang lắng nghe trên `127.0.0.1`. Runtime kiểm tra schema, giới hạn workspace, kiểm tra lệnh và trả kết quả về tiện ích để người dùng có thể gửi lại vào cuộc trò chuyện.

> Đây là agent runtime có bước duyệt chủ động: không tự ý chạy mọi văn bản hoặc code block mà ChatGPT tạo ra.

## Thành phần

- `runtime/PhatAgent.ps1`: HTTP listener loopback, token chia sẻ, kiểm tra nhiệm vụ, thao tác file/process/trình duyệt/chuột/phím.
- `extension/`: tiện ích Chromium Manifest V3, nhận diện payload `phatagent/v1` trong câu trả lời ChatGPT, cung cấp nút thực thi và gửi kết quả trở lại cuộc trò chuyện.
- `scripts/Install.ps1`: tạo cấu hình local và token ngẫu nhiên.
- `scripts/Start.ps1`: khởi chạy runtime.
- `scripts/Doctor.ps1`: kiểm tra cài đặt và kết nối.
- `CHATGPT-INSTRUCTIONS.md`: quy chuẩn để ChatGPT xuất đúng giao thức.
- `docs/SECURITY.md`: mô hình đe dọa và giới hạn an toàn.

## Yêu cầu

- Windows 10/11.
- PowerShell 7.2 trở lên.
- Microsoft Edge hoặc Google Chrome.
- Git, Python, Node, uv hoặc SDK khác chỉ cần thiết nếu dự án bạn muốn làm việc yêu cầu.

## Cài đặt

Mở PowerShell 7 tại thư mục đã clone repository:

```powershell
git clone https://github.com/conmeophat/Chatgpt-powershell.git
Set-Location .\Chatgpt-powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\scripts\Install.ps1 -Workspace "$HOME\Projects"
```

Installer tạo `runtime/config.json` và sinh token ngẫu nhiên. Mặc định workspace là `$HOME\Projects`; hãy đặt đúng thư mục gốc mà agent được phép thao tác.

Khởi chạy runtime:

```powershell
pwsh -STA -NoProfile -ExecutionPolicy Bypass -File .\scripts\Start.ps1
```

Health check:

```powershell
Invoke-RestMethod http://127.0.0.1:8765/health
pwsh -NoProfile -File .\scripts\Doctor.ps1
```

## Cài tiện ích trình duyệt

1. Mở `edge://extensions` hoặc `chrome://extensions`.
2. Bật **Developer mode**.
3. Chọn **Load unpacked** và chọn thư mục `extension` trong bản clone.
4. Mở trang Options của tiện ích.
5. Nhập Runtime URL `http://127.0.0.1:8765` và token từ `runtime/config.json`.
6. Tải lại tab ChatGPT.

Khi ChatGPT trả về code block có nhãn `phatagent` và JSON đúng schema, tiện ích sẽ gắn nút **Chạy bằng PowerShell**. Đọc danh sách thao tác và xác nhận trước khi chạy. Sau khi chạy xong, chọn **Gửi kết quả về ChatGPT** để tiếp tục vòng lặp.

## Ví dụ nhiệm vụ

```phatagent
{
  "protocol": "phatagent/v1",
  "task_id": "inspect-project",
  "title": "Kiểm tra trạng thái dự án",
  "steps": [
    { "type": "file.list", "path": ".", "recursive": false },
    { "type": "process.run", "executable": "git", "arguments": ["status", "--short"], "cwd": "." }
  ]
}
```

Đường dẫn file và thư mục phải tương đối với workspace. Runtime từ chối path traversal và symbolic links trong đường dẫn.

## Action hiện có

- `file.list`: liệt kê file/thư mục.
- `file.read`: đọc file văn bản.
- `file.write`: tạo hoặc cập nhật file; nếu ghi đè sẽ backup trước.
- `process.run`: chạy executable trong allowlist cấu hình (git, python, py, uv, node, dotnet, cargo, rustc, go, pytest, ruff). Đối số truyền dưới dạng mảng, không qua shell command string.
- `browser.open`: mở URL HTTP/HTTPS trong trình duyệt mặc định.
- `computer.click`: click chuột trái/phải/giữa theo tọa độ.
- `computer.type`: nhập văn bản.
- `computer.key`: gửi phím hoặc tổ hợp phím theo cú pháp Windows SendKeys.

## Giới hạn quan trọng

- Phần mềm không đặt quota tác vụ, nhưng vẫn phụ thuộc hạn mức ChatGPT Free, tài nguyên PC, timeout và dịch vụ bên ngoài.
- Runtime chỉ bind `127.0.0.1`, dùng token và chỉ truy cập workspace đã cấu hình.
- Tiện ích không bỏ qua hạn mức ChatGPT, không giả lập tài khoản trả phí và không gọi OpenAI API.
- Đây là MVP; chưa hỗ trợ tự động vượt CAPTCHA, đăng nhập thay người dùng, UAC/admin prompts hoặc thao tác nền khi PC tắt.
- Nên dùng workspace riêng và commit Git thường xuyên. Không cấp quyền workspace chứa mật khẩu, khóa SSH hay dữ liệu nhạy cảm.

## License

MIT — xem [LICENSE](LICENSE).
