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

## 27/12/2026: in chậm trên 2026122603 — nguồn khoảng chờ, mức bằng chứng

Người dùng báo bản 2026122603 hết in hỏng/kẹt, nhưng khoảng 3 giây sau khi tờ trước ra
xong mới kéo tờ sau. Driver Canon gốc thì in nối tiếp.

**Nguồn chờ:** `sheet_out_wait` (48519af). Tờ mới chỉ bắt đầu E1A9/D0A9/C0A0 khi thấy
`exiting ≥ N−1`. Vì vậy lúc tờ trước ra, máy in chưa có trang nào được FIRE và phải chờ
lần lượt:
- 0–200 ms để poll A0A8 thấy exiting;
- toàn bộ raster mặt mới (0,4–0,65 MB/mặt theo các artifact 20/12, 29/11; ước tính
  0,7–1,3 s qua USB full-speed với 4092 byte/lần chuyển);
- kiểm decoded cùng E1A1/E0A7 (vài chục ms);
- cơ máy kéo giấy sau E0A7.

Các con số trên là ước tính, chưa đo; bản 2026122701 thêm sự kiện để đo.

**Đã cân nhắc nhưng không cắt:** chỉ giữ thay đổi chứng minh được là an toàn.
- Poll exiting nhanh hơn: tăng truy vấn A0A8 trong lúc mặt trước đang in, chưa bản nào
  chạy nhịp này; chỉ được ≤0,1 s.
- Chờ USB 1 tick thay vì 2 ms: tăng tốc độ đẩy raster của mặt trước cùng tờ, vốn gửi
  trong lúc mặt sau đang in; chưa kiểm chứng; chỉ được khoảng 0,1 s.
- Bỏ lần A0A8 trùng ở band đầu: chỉ 10–20 ms.

Phần lớn khoảng chờ chính là cái giá của cổng chặn. Muốn bớt thì phải gửi tờ sau khi tờ
trước chưa ra, đúng mẫu đã gắn với lỗi. Không làm khi chưa có bằng chứng mới.

**Lỗi cũ có do gửi tờ sau khi tờ trước chưa ra không:** có, ở mức tương quan lặp lại
cộng so sánh trước/sau, chưa phải thí nghiệm có kiểm soát.
- Ủng hộ:
  - Ca 26/12: mặt 26 started trước, sau đó raster mặt 27 mới gửi. Máy in nhận 56 band
    rồi NAK band 57; mặt 26 không bao giờ exiting; người dùng thấy một trang vỡ, một
    trang trắng.
  - Theo ghi chép cùng ngày, các ca Máy 1 24–25/12 và Máy 3 24/12 có cùng mẫu.
  - Ca 29/11 lệch/cuộn ảnh dù artifact giải nén sạch, nên lỗi phát sinh sau khi dữ liệu
    rời server.
  - captdriver ghi nhận LBP2900 in lệch nếu gửi trang sau theo page_printing.
  - Sau khi chặn, người dùng hết thấy lỗi.
- Giới hạn:
  - Chỉ ca 26/12 còn chuỗi counter trong repo; log 24–25/12 chỉ còn kết luận.
  - Firmware cũ gửi tờ sau trong hầu hết lần in mặt trước. Vì vậy một lần đứng máy độc
    lập với việc gửi cũng sẽ trông giống mẫu này. Bằng chứng tách được hai khả năng là
    số tờ hai mặt đã in sạch trên 2026122602/03, cần người dùng cho số liệu. Tỉ lệ lỗi
    cũ khoảng 1 lần mỗi 5–25 tờ. Nếu lỗi không do chồng lấp mà vẫn giữ tỉ lệ 1/25, thì
    xác suất 60 tờ liền đều sạch chỉ ≈ 9%.
  - Bản 03 còn gộp cea651b (cJSON sang PSRAM). Thay đổi này khó gây NAK
    (`actual_bytes=0` là máy in từ chối, buffer USB cấp sẵn lúc boot), nhưng chưa loại
    trừ cho "kẹt" nói chung.
  - Ca 20/12 là mẫu khác: mặt trước cùng tờ, ba mặt chưa xong. Đã chặn riêng bằng
    completed ≥ N−2.
  - Chưa có STATUS0 ở thời điểm NAK, nên chưa biết máy in có báo đầy bộ đệm trước không.

**Bản thử 2026122701 (chỉ đo, không đổi nhịp):**
- Sự kiện `s` thêm STATUS0 (word byte 4–5 của A0A8). captdriver SPECS mô tả bit 2 là
  "buffer full, do not send data"; firmware chưa dùng bit này để quyết định. Frame
  03/12 lúc đứng 4/3/3/2 có STATUS0 `0x8c14`, tức bit 2 bật.
- Sự kiện `t` ghi lại sau E0A7 của từng mặt cloud: side, thời gian chờ trước D0A9,
  E1A9→C0A0 cuối, C0A4→E0A7.
- Khoảng kéo giấy = mốc `s` có started tăng trừ mốc `t` của cùng mặt.
- Cổng chặn, pipeline, timeout và nhịp poll giữ nguyên như 2026122603.
- `check_cloud.py` kiểm `t` gán thời gian chờ page_out cho đúng tờ mới;
  `check_capt_events.py` chạy `captRecordFrame` thật với frame 03/12.

## 27/12/2026: 2026122702 — gửi sớm mặt sau tờ mới (rủi ro người dùng chấp nhận)

Người dùng quyết rút khoảng kéo giấy giữa hai tờ hai mặt còn ~0,5 s, chấp nhận rủi ro, sẽ tự in thử
sau khi OTA cả ba trạm. Bản quay về 2026122703 (mã 2603) chuẩn bị sẵn trên nhánh riêng.

- Tờ mới (mặt sau) được gửi ngay sau khi FIRE mặt trước tờ đang trong máy, nếu mặt trước đó
  **chưa started** (tờ đang in mặt sau hoặc đang đảo) và tờ trước nữa đã completed. Tờ mới
  được FIRE trước khi mặt trước kia ra, máy in kéo giấy theo nhịp riêng.
- Trong lúc gửi sớm, đọc A0A8 mỗi 50 ms ở ranh giới band. Thấy mặt trước started thì dừng,
  ghi sự kiện `h`, giữ phần còn lại tới khi mặt trước exiting. Không có luồng raster tờ mới chạy
  suốt một mặt trước đang in như 26/12 (56 band rồi NAK); phần dư tối đa ~50 ms + 1 band ngay
  lúc mặt trước bắt đầu.
- Mặt trước vẫn chờ completed ≥ N−2 (ca 20/12 không mở lại). Chỉ mặt sau gửi sớm mới là mặt
  thứ ba chưa xong; trạng thái này chưa chạy trên phần cứng — đây là rủi ro đã chấp nhận.
- Một mặt và trường hợp mặt trước đã started: giữ chờ exiting như 2026122603.
- `check_cloud.py` chạy engine thật trên mô hình in hai mặt có thời gian (giả định I=2,5 s in,
  R=1 s đảo, C ra→xong, P=0,5 s, F=1,5 s FIRE→kéo): khoảng kéo giấy 0,5 s (nhánh cũ 2,44 s);
  với C=2,5 s mặt trước start giữa chừng, raster dừng ≤60 ms sau start và in xong. Kiểm cả
  đột biến: tắt gửi sớm hoặc bỏ dừng đều fail. Thông số máy in là giả định, chưa đo.

## 27/12/2026: misprint dừng engine — thất bại sau 30 s, dọn phiên ngay (2026122704)

Ca thật (người dùng báo, không có bản log trong repo): Máy 1, job_ab49ca99. Tờ 25 (mặt 49
gửi sớm) started thì engine dừng (frame[12] 0x84→0x04, frame[13]=0x02), misprint
frame[16]&0x80 lúc 06:46:54 UTC; E0A2/E0A3 lúc 06:46:59 tắt cờ, counter đứng 3/3/2/2.
Nhánh cũ: `decode_wait` chờ 20 s + 240 s `printer_paused`, rồi `sheet_in_path` 120 s; tới
06:53:15 dọn phiên thành công (tờ vẫn được đếm trong máy) và in lại tờ 25–26 đúng. Hai
khoảng chờ không làm máy tiến thêm gì.

- `cloudCounters`: job cloud đang theo dõi thấy misprint từ lần counter đổi gần nhất (kể cả
  sau khi E0A3 tắt cờ) và engine dừng (frame[12]&0x84 = 0), không có service/jam/cover/
  paper/thiếu giấy: liên tục 30 s như vậy thì trả lỗi, sự kiện `m`. Bước đang chờ ghi stage
  của nó (`decode_wait`, `sheet_out_wait`...). Counter đổi thì hết ca misprint đó.
- `cloudWait` không nới 240 s trong trạng thái này, cũng không hết hạn sớm hơn mốc 30 s.
- `cloudResetInterruptedSession` bỏ chờ `sheet_in_path` khi lỗi do ca này và A0A8 mới đọc
  vẫn không có 0x84; dọn phiên, in lại từ tờ đã xác nhận như cũ.
- Không đổi: máy nguội không misprint (vẫn 4 phút), jam/cover/giấy (chờ người xử lý; 30 s
  chỉ tính từ lúc lỗi đó hết), engine còn 0x84.
- `check_cloud.py` chạy mã thật trên máy in giả lặp lại chuỗi trên: thất bại 30 s sau
  misprint (nhánh cũ 260 s), cleanup không chờ, in lại từ tờ 2 của phiên; ca nguội, tự chạy
  tiếp, jam/cover/giấy giữ nguyên. Đột biến từng điều kiện đều làm check fail.
- Rủi ro: cleanup với tờ còn trong đường giấy mới thấy thành công đúng một lần (ca này); nếu
  máy tự chạy tiếp sau >30 s dừng vì misprint thì phiên bị dọn, tờ dở bị bỏ và in lại.
