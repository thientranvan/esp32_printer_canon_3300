# CAPT bulk OUT bị đứng — Máy 1, 02/11/2026

## Quan sát thực tế trước can thiệp

Firmware 2026103101, lệnh web `job_8f62ea64d3aeb7f766644739d93899f2`,
68 mặt, submitted=4, confirmed=2 (1 tờ hoàn chỉnh theo checkpoint).
Người dùng xác nhận mới ra khoảng 2–3 tờ, khay có giấy, Ready nháy đều,
không in tiếp. Không lấy số tờ ước lượng làm checkpoint.

USB còn enumerated và GET_DEVICE_ID phản hồi, nhưng A0A8 đã cũ hơn 687 giây.
Counter CAPT cuối: decoded/started/exiting/completed = 4/3/2/2.
Lỗi đầu tiên: ESP_ERR_TIMEOUT (263), opcode C0A0 (dữ liệu ảnh), endpoint OUT 01.
129 lỗi truyền tại lần đọc đầu, chủ yếu các query A0A1 tiếp tục timeout.
Printer-class repair thử một lần, failed (-1); không có ACK khôi phục.
Không có COM, chỉ các cổng Bluetooth/debug-console, nên đọc qua LAN.
Server nhận đúng cùng lỗi transport, nhưng printer.state vẫn busy_cloud.

Không được suy ra hết giấy/kẹt giấy/nắp đã ổn từ các cờ false của frame cũ.
Chưa chứng minh nguyên nhân ban đầu: nghẽn bộ đệm, backpressure, cáp hay máy in.
Đèn Ready nháy và USB enumerated không chứng minh CAPT còn làm việc.

## Bản giảm nguy cơ 2026110201

- Cloud giữ tối đa hai mặt chưa hoàn tất, tính cả mặt đang gửi: chờ completed,
  thay vì started, trước khi gửi mặt tiếp theo. Một mặt đã started chưa có
  nghĩa đã giải phóng bộ đệm, đặc biệt khi in hai mặt.
- Cho bulk dữ liệu ảnh C0A0 chờ tối đa 30 giây thay vì 5 giây, để tránh cắt
  một lần truyền do backpressure ngắn. Các query khác giữ 5 giây. Caller LAN
  và cloud cùng dùng timeout tương ứng + 3 giây chờ hủy/callback.
- Không retry C0A0 đã timeout, không cộng completed từ byte truyền hoặc thời gian.
  Đây là giới hạn hữu hạn, không phải lời hứa mọi máy sẽ hồi phục sau 30 giây.
- Heartbeat ưu tiên unresponsive khi CAPT không fresh, kể cả có job cloud/LAN.
  Không để busy_cloud che việc mất phản hồi CAPT. GET_DEVICE_ID vẫn là trường
  usb_responsive riêng, không dùng nó thay cho CAPT freshness.

Mô phỏng engine kiểm tra không gửi raster thứ ba khi hai mặt trước chưa
completed; duplex order, checkpoint, cancel, wait giấy và USB repair callback
vẫn qua kiểm thử. Chưa nghiệm thu vật lý bản mới hoặc chứng minh hết tái diễn.

## Hủy và cập nhật

Người dùng đã cho hủy lệnh hiện tại, sửa và nạp lại. Lệnh được hủy trên ESP,
server xác nhận event 204; CAPT cleanup không được ACK nên printer_cancel=unverified.
Giữ cảnh báo này; không ghi giả đã xóa bộ đệm. Firmware chặn OTA khi chưa
xác minh; cần xử lí kết nối vật lý trước khi cập nhật, không bypass khóa bằng
xóa lịch sử rồi tự in lại. Không gửi lại lệnh 68 mặt trong lượt bảo trì.

Người dùng đã rút cáp USB máy in. Đã xác nhận connected=false, devices=0,
physical_link=false, không active/cloud job/TCP. Lưu snapshot hủy vào file
chẩn đoán riêng rồi xóa bản ghi cancelled trên ESP để nạp khi máy in tách rời.
Đây chỉ là xóa lịch sử bảo trì, không chứng minh bộ đệm máy in đã sạch.
Phải kiểm tra CAPT sau khi cắm lại; không tự gửi lại tài liệu.

Máy 1 đã nạp OTA 2026110201 khi cáp máy in đang rút; đọc lại version,
self-test đạt, heartbeat HTTP 200, không còn job active. Chưa xác nhận
CAPT sau khi cắm lại hoặc thử lại tải in dài trên bản mới.

## Sau khi cắm lại: nhận dạng USB chưa thành công

Người dùng xác nhận đã cắm lại nhưng Ready vẫn nháy. Đọc bản 2026110201:
physical_link=true, devices=1 nhưng descriptor_count=0, connected=false,
không có CAPT hoặc lệnh active. Nạp lại cùng image một lần lúc rảnh để
khởi tạo lại ESP, không tắt máy in: sau hơn 50 giây vẫn cùng trạng thái.
Trace enum mới `1 2 34`; đối chiếu SDK 5.5.5: short device descriptor rồi
cancel. Không coi coredump cũ trong flash là crash mới; uptime vẫn tăng.
Chưa kết luận lỗi ở MCU máy in, cáp hoặc host chỉ từ trace này. Không có
USB device handle hợp lệ để gửi CAPT cleanup; đã yêu cầu power-cycle riêng
máy in một lần để phân biệt và thiết lập lại baseline. Chưa nghiệm thu
bản sửa hoặc tuyên bố hết lỗi tái diễn.

Người dùng đã tắt/bật riêng máy in, giữ ESP/cáp. ESP uptime tiếp tục tăng,
đọc đúng VID/PID 04A9:267E, GET_DEVICE_ID và A0A8 mới; counter 0/0/0/0,
Cassette 1 có giấy, transport.failures=0, cloud idle, heartbeat 200.
Máy in hồi phục sau power-cycle; điều này chưa chứng minh nguyên nhân
bulk stall đầu tiên hoặc nghiệm thu biện pháp giảm backlog/timeout mới.
Đã đề nghị thử lệnh mới 6–10 trang cùng chế độ hai mặt; không tự phát lại 68 mặt.

## 26/12/2026: chặn gửi tờ mới khi tờ trước đang in (2026122602)

Máy 1, FW 2026122601, job_8a1a5839 (đề 15483, 104 mặt, 2 mặt, nup 2). Event ring
(base phiên 10): `16/15/15/14` → `16/16/15/15` (mặt 26 = mặt trước tờ 13 bắt đầu in) →
`17/16/15/15` lúc 4810846 (mặt 27 = mặt sau tờ 14 đang nhận). 30 s sau C0A0 band 57
offset 0 timeout 263, `actual_bytes=0`: máy in không nhận byte nào, không cắt giữa gói.
Sau đó mọi A0A8 (4 byte) đều timeout trên OUT 0x01, 250 lần, `usb_responsive=true`,
SOFT_RESET STALL. Mặt 26 không bao giờ `exiting`. Người dùng thấy một trang vỡ bố cục,
một trang trắng, máy in đứng tới khi tắt/bật. Máy 2 cùng tài liệu cần tắt/bật nhiều lần.

Mọi lần C0A0 NAK có log (Máy 1 24–26/12, Máy 3 24/12) cùng một mẫu: raster tờ mới
đang gửi trong lúc mặt trước của tờ trước đã started mà chưa exiting. captdriver
(LBP2900) chỉ gửi trang sau khi `page_out == page_decoding` và ghi chú dùng
`page_printing` gây in lệch. Cửa sổ cũ (completed ≥ N−2, bản 2026112901 dùng exiting ≥ N−2)
vẫn cho phép mẫu này.

Sửa:
- Tờ mới (mặt `flag 4` hoặc trang một mặt) chờ `exiting ≥ N−1` trước D0A9/C0A0. Mặt trước
  cùng tờ vẫn gửi ngay sau mặt sau, để có dữ liệu trước khi tờ quay lại từ bộ đảo mặt
  (20/12 tờ ra thiếu mặt trước khi dữ liệu mặt trước trễ). Ước tính chậm thêm khoảng
  thời gian truyền một mặt (~1 s) mỗi tờ; chưa đo trên giấy.
- Khi đã treo: bằng chứng cho thấy phần mềm không gỡ được. Bulk OUT NAK cả lệnh 4 byte,
  SOFT_RESET STALL, 25/12 treo 14 giờ, 02/11 rút/cắm cáp USB vẫn hỏng (enumerate lỗi)
  tới khi tắt/bật máy in. Sau 2 phút bulk timeout, trạm báo `printer_power_cycle`: tắt/bật
  máy in một lần, không tắt ESP. Trạm giữ checkpoint và tự in tiếp từ tờ chưa xác nhận
  (epoch USB mới), không in lại tờ đã xác nhận. Tờ đang dở lúc treo thành tờ phế.
  Tự động hoàn toàn cần phần cứng ngắt nguồn máy in (relay/ổ cắm thông minh), chưa làm.
- `check_cloud.py` kiểm: không D0A9/C0A0 của tờ mới khi tờ trước chưa ra, trang một mặt
  cũng vậy, lỗi `sheet_out_wait` không gửi thêm raster. Chưa thử trên phần cứng.
