# Máy 2: lệnh Mac mắc tại CUPS, 16/12/2026

Máy 2 .200 / esp32-1051db78a8fc, firmware 2026112901: USB/CAPT fresh,
không cờ lỗi giấy/nắp/service, transport failures=0, cloud heartbeat 200.
ESP không giữ job. Lệnh CUPS 384 pending/no-hold, chưa có time-at-processing.
Hàng đợi ban đầu processing nhưng không có backend gửi in đang hoạt động.

Phát hiện tiến trình _lp PID 81451, PPID 1, argv của lệnh 382 còn sống;
CUPS xác nhận 382 canceled từ 14:46:59. Không kết luận chính xác executable
Canon từ argv0 vì ps đặt tên theo queue và lsof không đọc được tiến trình
khác user. Monitor backend đã có bản sửa read-only, không thấy monitor
CUPS-Add-Modify-Printer cũ trong bản dùng cho ba queue hiện tại.

Thao tác giữ nguyên lệnh 384:

1. cupsdisable rồi cupsenable riêng queue Máy 2: queue idle, job vẫn pending.
2. Hold/resume đúng job 384: vẫn pending.
3. Thử TERM tiến trình 81451: bị OS từ chối, không dừng được bằng lệnh này.
4. `cupsctl LogLevel=warn`: gửi lại cấu hình với đúng mức warn sẵn có, không
   bật debug logging. Sau reload scheduler, PID cũ không còn; job 384 chuyển
   processing và backend/filter mới được khởi chạy.

Không xóa queue, không hủy/gửi lại tài liệu, không sửa bộ cài hay firmware.
Không có job khác chờ trong CUPS khi reload. Lệnh 384 cuối cùng completed,
CUPS job-media-sheets-completed=1; ESP completed 1/1, CAPT 1/1/1/1 và nhả
reservation, không lỗi transport. Chưa có người dùng xác nhận tờ giấy.

Kết luận: lần này mắc scheduler/tiến trình in trên Mac, không phải ESP chưa
nhận USB. Chưa xác định vì sao hủy lệnh cũ để lại tiến trình; không gọi đây
là sửa dứt điểm driver Canon. Không thêm watchdog tự reload CUPS toàn máy.
