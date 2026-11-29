# Máy 3 reset POWERON — 04/11/2026

Firmware 2026110401, người dùng báo rớt Wi-Fi/reset liên tục.
Không đổi Wi-Fi Mac, không nạp/reset hoặc in thử trong lượt kiểm tra này.
Trước khi COM được cắm, HTTP ghi uptime 44 -> 3 -> 1 giây,
reset_reason=1 ở các mẫu, RSSI -33 đến -44 dBm; sau đó có thêm
HTTP unavailable rồi uptime=2. Có reboot thật, không chỉ mất Wi-Fi.
Không biết người dùng có thao tác nguồn tại các mốc đó hay không.

Sau khi người dùng cắm COM, mở monitor đúng một lần, DTR/RTS false.
Boot đầu monitor: rst:0x1 (POWERON), không dùng lần này làm bằng chứng
reset tự phát vì mở COM từng gây reset trên bo. Log tiếp theo STATION PASS,
Wi-Fi connected, heartbeat 200, OTA không có bản mới; không có crash trace
hoặc brownout trong các dòng đã quan sát.

Code Wi-Fi disconnect chỉ ghi reason và reconnect; không gọi ESP.restart.
Các đường restart chủ động là thay cấu hình, OTA thành công hoặc rebootAt.
POWERON khác reset phần mềm, watchdog và mã brownout; có thể liên quan
nguồn hoặc EN/Reset nhưng chưa đủ chứng minh dây/nguồn/bo cụ thể hỏng.
Cần giữ cùng tải/cáp máy in, so ổn định khi cấp nguồn COM và nguồn đang dùng;
không suy đoán hai mối hàn OTG hoặc xóa lệnh để thử.
