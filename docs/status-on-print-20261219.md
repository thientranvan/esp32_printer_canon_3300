# Cửa sổ trạng thái chỉ mở khi có lệnh in

Người dùng báo Windows không in được và ba cửa sổ trạng thái tự bật khi mở
máy; yêu cầu Windows/Mac/Ubuntu chỉ mở khi cần in. Lỗi in Windows chưa được
nghiệm thu ở lần kiểm tra ban đầu. Sau đó đã kết nối SSH Windows
192.168.1.205 và sửa/cài lại cả ba trạm; xem
[kết quả sửa trực tiếp](https://github.com/thientranvan/esp32_printer_canon_3300/blob/main/docs/windows-install-repair-20261219.md).

## Windows

Windows Forms trước đây gọi Application.Run(form), khiến cả ba form hiện
khi shortcut CommonStartup chạy. Timer còn tự gọi Show-Monitor khi thấy
ESP offline, ngay cả khi không có lệnh cục bộ.

Đổi sang Application.Run() không truyền form: giữ vòng lặp timer/khay hệ
thống, chỉ Show khi có job Windows hoặc sự kiện nhận bản in của bridge.
Popup lỗi yêu cầu có job Windows hiện tại; trạng thái vẫn được cập nhật
khi cửa sổ đã mở. Mục Thoát gọi ExitThread để kết thúc được cả khi form
chưa từng hiện. Source PS1 độc lập và bản nhúng trong setup PS1 đồng bộ;
EXE đã build lại và kiểm tra bytes resource/SHA-256.

Đã cập nhật cả ba status script trên Windows thật, xác minh process trong
phiên desktop có MainWindowHandle=0 lúc rảnh và kiểm thử script đạt.
Chưa reboot Windows hoặc nghiệm thu trực quan GUI/UAC trong lượt này.
Không đổi firmware/USB/driver render để xử lý popup.

## Mac

LaunchAgent từng station đổi RunAtLoad=false, bỏ KeepAlive. Shared watcher
vẫn khởi động ẩn và mở đúng app khi phát hiện job mới, kể cả sau Cmd+Q.
Popup lỗi trong app yêu cầu có lệnh trong queue cục bộ, tránh tự mở vì
trạm offline/lỗi của máy khác khi không có việc in.

Đã áp dụng ngay trên Mac hiện tại: launchctl disable/bootout riêng ba label
com.esp32printer.window.* trong GUI user; xác minh cả ba disabled và shared
com.esp32printer.status-watcher vẫn running. Không thay root backend,
không dừng CUPS hoặc job in. Chưa reboot Mac để kiểm chứng đăng nhập thật.

## Ubuntu

Bộ cài hiện dùng CUPS và không tạo GUI/autostart ba cửa sổ của dự án.
Giữ cơ chế này; không bổ sung agent GUI chỉ để xử lý yêu cầu này. Giao diện
hàng đợi hệ thống do desktop/CUPS cung cấp.

## Hỗ trợ Windows trong lượt kiểm tra

IP Mac 192.168.1.25; Windows cung cấp IP 192.168.1.205. Windows báo không
có task ESP32PrinterSupport và firewall tương ứng; không thể dùng lệnh
bật lại hỗ trợ cũ. Block được dán theo thứ tự ngược nên các biến keyFile/
text/mac chưa được gán khi dùng. Lỗi wuauserv Access denied không chứng
minh nguyên nhân lỗi in; portable SSH không cần Windows Update.

TCP 3389/22222 từ Mac tới .205 chưa phản hồi. Đã hướng dẫn mở giao diện
Remote Desktop bằng ms-settings:remotedesktop; chưa bật dịch vụ hay đổi
chính sách Windows từ Mac, chưa mở firewall ra toàn mạng/Internet.

Phần trên là chẩn đoán ban đầu. Sau đó người dùng cài portable SSH hỗ trợ
thành công trên TCP 22222, chỉ cho phép Mac `.25`; đã đối chiếu/pin host
key trước khi kết nối. Sửa trực tiếp qua SSH, không dùng Remote Desktop
hoặc Windows Update. Các lệnh trước phụ thuộc task chưa tồn tại được thay
bằng bootstrap có thể tạo mới hỗ trợ.

Kiểm tra đạt: native LaunchAgent plist không tự chạy form, shared watcher
self-check, Mac JS syntax/status, Windows EXE/manifest/resource/hash,
bộ cài Mac/Ubuntu và shell syntax. Các kiểm tra packaging không thay thế
nghiệm thu popup/phiên in thật trên Windows.
