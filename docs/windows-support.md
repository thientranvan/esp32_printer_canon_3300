# Script hỗ trợ Windows độc lập

Tải [ESP32PrinterSupport.cmd](https://raw.githubusercontent.com/thientranvan/esp32_printer_canon_3300/main/installers/ESP32PrinterSupport.cmd), lưu file rồi bấm đúp. File chứa sẵn toàn bộ script PowerShell; không cần bộ cài máy in, ESP hoặc token.

1. Chấp nhận hộp thoại quyền quản trị Windows.
2. Chọn **1** để cài lần đầu, bật lại hoặc sửa hỗ trợ.
3. Nhập IPv4 của **Mac hỗ trợ**, không nhập IP máy Windows hoặc máy in. Chạy lại có thể nhấn Enter để dùng IP đã lưu, hoặc nhập IP mới.
4. Gửi phần kết quả có IP Windows, user và fingerprint cho người hỗ trợ.

Chọn **2** trong cùng file để dừng hỗ trợ, tắt tác vụ khởi động và xóa quy tắc firewall riêng. Chạy lại chọn **1** để bật lại. Dừng hỗ trợ sẽ ngắt cả phiên SSH đang kết nối.

Script cấp quyền hỗ trợ quản trị cho khóa SSH công khai của MacBook TVT được đóng kèm. Khóa riêng vẫn chỉ nằm trên Mac. Chỉ IP đã nhập và đúng khóa đó mới được kết nối; đăng nhập mật khẩu và chuyển tiếp cổng bị tắt. Cần LAN hoặc VPN có đường kết nối giữa hai máy; script không mở cổng router.

## Lần đầu và chạy lại

- Windows 10/11 x64, Windows PowerShell 5.1; launcher tự chọn PowerShell 64-bit và yêu cầu UAC. Không tự nâng Windows hoặc thay dịch vụ Windows Update.
- Lần đầu cần Internet để tải khoảng 6 MB OpenSSH portable chính thức của Microsoft. Xác minh SHA-256 trước khi giải nén/chạy. Những lần sau dùng ZIP đã xác minh trong cache nếu còn; không cần Windows Update hoặc Microsoft Store.
- Giữ host key Windows khi chạy lại để Mac không bị cảnh báo đổi danh tính. Tự đọc cấu hình đã lưu, hoặc nhập cấu hình từ `authorized_keys` của bản hỗ trợ cũ.
- Dùng thư mục binary theo phiên bản, không ghi đè EXE/DLL đang được phiên SSH sử dụng. Tác vụ dùng SYSTEM, giữ kết nối hỗ trợ qua khởi động lại.
- Không đổi SSH mặc định trên cổng 22, cấu hình máy in hoặc hàng đợi. Không gửi báo cáo lên ESP/server trong chế độ độc lập.

Bản CMD đóng gói khóa công khai MacBook TVT. Người hỗ trợ khác dùng [PS1 gốc](../installers/esp32-printer-remote-v3.ps1) với khóa của họ:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\esp32-printer-remote-v3.ps1 -NoReport -SupportIP IP_MAY_HO_TRO -SupportPublicKey "ssh-ed25519 KHOA_CONG_KHAI"
```

PS1 không có `StationIP`/`Token` mặc định chạy độc lập; chạy lại không truyền IP/khóa sẽ dùng thông tin đã lưu. Dừng bằng `-Disable`. Luồng cũ truyền `StationIP`/`Token` vẫn hoạt động khi cần báo thông tin hỗ trợ lên ESP.

## Kiểm tra

`powershell -NoProfile -ExecutionPolicy Bypass -File .\check_windows_support.ps1` kiểm tra cú pháp, CMD nhúng đúng PS1, từ chối IP/khóa sai trước khi cài, đọc cấu hình mới/cũ và thay IP mà giữ khóa. Không khởi động hoặc dừng SSH thật.

Đã chạy kiểm tra bằng PowerShell trên Mac. Chưa nghiệm thu lại bật/dừng toàn bộ bản này trên Windows thật vì máy hỗ trợ hiện không phản hồi SSH. Bản OpenSSH nền trước đó đã dùng thành công trên Windows 10 trước và sau nâng cấp 22H2; kết quả đó không thay thế kiểm tra launcher mới.
