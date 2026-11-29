# Máy 1 trùng IP Máy 2 — 09/11/2026

Người dùng tắt nguồn Máy 2 để truy cập Máy 1 qua LAN khi Mac chưa nhận USB–COM.
GET `/setup/profile.json` tại .200 xác nhận ID Máy 1 `esp32-98c377a136b0`.
GET `/status` xác nhận `static_ip=true`, cấu hình lưu `network.ip=192.168.1.200`, AP `ESP32-Printer-May2`.
Đây không phải quan sát DHCP tự cấp .200. Chưa xác định thao tác nào đã lưu cấu hình sai; chưa có bằng chứng OTA đổi NVS.

Khi job LAN không hoạt động và cloud idle, sửa `/station` về 192.168.1.199, giữ gateway/mask/DNS/tên/cloud credential. Sau khởi động lại xác nhận đúng ID, `static_ip=true`, IP .199, AP tự hiện `ESP32-Printer-May1`, cloud idle và không có cloud error.
Không cần gọi đổi AP hoặc nạp firmware. Một job LAN mới hoạt động sau đó nên không khởi động lại thêm.

Đọc server thấy Máy 1 và Máy 2 cùng báo .200 chưa đủ để suy luận DHCP; phải đối chiếu cấu hình thật trên đúng board. Không thao tác địa chỉ trùng nếu chưa xác nhận ID ngay trước thay đổi.
