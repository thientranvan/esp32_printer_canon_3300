# Máy 1: phiên CAPT liên tục gián đoạn, 03/12/2026

Người dùng báo không in được dù đã tắt/bật ESP và máy in. Kiểm tra qua LAN
vì Mac không có COM của bo. Không reset, hủy lệnh, gửi thêm bản in hay OTA.

Máy 1 đúng ID `esp32-98c377a136b0`, IP .199, FW 2026112901; server heartbeat
200, tải job đủ 995540 byte, phase verified. Job
`job_781900b3b2077b190ea6675058cf457d`, 24 mặt, 12 bản, duplex=3,
collate=true, nup=2, landscape; được tạo ngày 02/12.

Trong cửa sổ quan sát khoảng 17:19–17:22 giờ Việt Nam ngày 03/12:

- Tiến trình ESP tăng 12 -> 14 -> 16 -> 18/24 mặt. Đây là counter ESP,
  chưa có xác nhận giấy thật của người dùng trong lượt kiểm tra.
- Có gián đoạn thật: session 3, counters 6/5/5/4 đứng, chuyển
  waiting_printer, rồi session 5/counters về 0. Session 5 lại đứng ở
  4/3/3/2, chuyển waiting_printer, rồi tự khởi tạo session 7.
- USB connected/responsive liên tục trong các mẫu, CAPT fresh; transport
  failures=0, repair_state=0, printer_epoch=0. Không phải bằng chứng USB
  mất kết nối, class reset hoặc lỗi Wi-Fi. Mã hiện tại tự dọn CAPT và tiếp
  tục từ checkpoint khi cloudPrint thất bại.
- Không cờ service/jam/cover/paper/toner; Cassette 1 có giấy trong các mẫu.
  Không suy ra mọi cảm biến máy in chắc chắn bình thường ngoài dữ liệu này.
- Frame khi đứng session 5:
  `a8a03c00148c00000f000000000040000000040003000300020000005600000005000000550605000000000004000000020000000000000000000100`.
  Trước recovery frame đầu đổi 14 thành 15 và vùng thông tin session đổi;
  chưa xác minh ý nghĩa các byte đó riêng trên LBP3300.

Kết luận giới hạn: tái hiện gián đoạn phiên CAPT dù không có lỗi transport
hay lỗi vật lý đã giải mã. Bản 2026112901 chưa khắc phục toàn bộ vấn đề.
Chưa xác định lệnh CAPT/điều kiện wait đầu tiên gây thất bại vì diagnostic
hiện tại không lưu bước engine bị lỗi. Không gọi việc counter tăng trở lại
là nghiệm thu ổn định hoặc giấy đúng; không thay điều kiện pipeline bằng
suy đoán trong lúc lệnh còn hoạt động.
