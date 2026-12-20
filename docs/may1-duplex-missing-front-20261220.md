# Máy 1: mặt trước trắng ở bản thứ năm, rồi nghẽn CAPT

## Quan sát trực tiếp, 20/12/2026

Người dùng yêu cầu theo dõi một lượt in web nhiều bản. Không có COM/UART0
trên Mac nên chỉ đọc HTTP của ESP tại `192.168.1.199`, khoảng hai mẫu/giây.
Không gửi lệnh CAPT, reset, hủy hay nạp firmware trong giai đoạn quan sát.
Không thay ứng dụng, database hoặc dịch vụ trên server.

Máy 1 `esp32-98c377a136b0`, FW `2026112901`.
Job `job_423c531928209b3e0f7d85e3ffe168b7`.
Đọc đúng 16 byte header artifact trên server: `ESPJOB1`, hai trang raster,
12 bản, duplex=3, collate=1; file dài 1.082.152 byte.
Không tải nội dung tài liệu hoặc đưa artifact vào repo.

Người dùng xác nhận tờ lỗi là **tờ thứ năm: mặt trước trắng, mặt sau đủ
nội dung**. Cần giữ xác nhận giấy này riêng với bộ đếm máy in.

## Dòng thời gian theo giờ Việt Nam

- 13:41:46: bắt đầu job 24 mặt, CAPT session 6, printer epoch 10.
  Bộ đếm USB repair nền 1689; transport failures 57 đã có từ trước.
- 13:42:18: checkpoint 2/24 mặt; 13:42:31 lên 4/24;
  13:42:51 lên 6/24, tương ứng ba tờ trọn vẹn được firmware xác nhận.
- 13:42:58: submitted=9. Trước khi nghẽn, CAPT cuối cùng là
  decoded/started/exiting/completed=`9/8/8/7`. Không cờ service/jam/cover/
  paper trong frame còn mới. Bản tin này không chứng minh mọi lỗi phần
  cứng đều đã được giải mã hoặc rằng nội dung giấy đúng.
- 13:43:31.798: lỗi mới `ESP_ERR_TIMEOUT=263`, opcode `0xC0A0`,
  endpoint OUT `0x01`. Failure count tăng 57→58; tuổi lỗi 117 ms.
  Đây là lỗi mới đúng lượt in, không phải lỗi cũ khoảng 28 giờ trước.
  Cloud chuyển `waiting_printer`; submitted vẫn 9, checkpoint vẫn 6/24.
- 13:43:37 trở đi: firmware tự thử printer-class repair, counter tăng
  1689→1691→1692→1693. `repair_state=4`, `repair_error=-1`,
  `repair_step=1`, `repair_transfer_status=4` (USB STALL).
  Không xác nhận reset thành công, printer epoch vẫn 10, session vẫn 6.
- Sau đó các truy vấn `0xA0A8` tiếp tục timeout khoảng 5 giây/lần.
  GET_DEVICE_ID vẫn trả lời, USB connected và physical_link còn đúng;
  CAPT stale. Các giá trị counter bằng 0 sau repair là do firmware xóa
  cache trạng thái, **không phải frame máy in mới xác nhận bộ đệm rỗng**.
- Uptime liên tục, không thấy ESP khởi động lại trong sự cố này.

## Điều đã xác định và giới hạn

Engine ESP gửi mặt sau của mỗi cặp trước (`flag=4`), rồi mặt trước
(`flag=2`). Submitted=9 là bốn cặp và mặt sau của cặp thứ năm. Lần gửi
raster tiếp theo thất bại khớp việc tờ thứ năm thiếu mặt trước.
Đây là mối liên hệ từ thứ tự lệnh và giấy người dùng xác nhận; telemetry
hiện tại chưa lưu chỉ số band/chunk hoặc số byte USB đã nhận một phần.

Lượt này có lỗi transport thật và phục hồi printer-class thất bại. Không
được gán chung thành mất Wi-Fi, máy in mất nguồn, hết giấy hoặc reset ESP.
Không thể gọi trạng thái chờ hiện tại là chắc chắn sẽ tự in tiếp.

Chưa xác định nguyên nhân ban đầu khiến bulk OUT ngừng nhận raster:
cửa sổ bộ đệm, thời điểm chuyển mặt, dữ liệu/USB hoặc tương tác control
với CAPT cần kiểm chứng riêng. Bản sửa `2026112901` dùng page_out thay
page_printing chưa loại bỏ lỗi này. Không đổi pipeline bằng phỏng đoán
trong lúc job còn hoạt động.

Kiểm tra tiếp cần lưu bước engine/mặt/band/chunk đầu tiên thất bại, kích
thước transfer yêu cầu và thực tế; kiểm tra quy trình CLEAR_FEATURE/host
endpoint clear khi SOFT_RESET bị STALL. Không được cho phép replay chỉ vì
host đã xóa counter cache hoặc ACK điều khiển USB.

Log mẫu đầy đủ đã lọc URL/token/mật khẩu được giữ ngoài repo trong `/tmp`
trên Mac; không commit credential, artifact hoặc dữ liệu tài liệu.

## Bản sửa thử 2026122001

Người dùng cho hủy đúng lệnh thử để sửa. ESP xác nhận cancelled; server
đã nhận sự kiện, không phát lại job. `printer_cancel=unverified` nên chưa
coi parser/bộ đệm máy in đã sạch và chưa bỏ qua điều kiện bảo vệ OTA.

Thay đổi đang kiểm chứng riêng Máy 1:

- Theo hướng fallback đã ghi trong `web-print-performance-20261104.md`,
  trước mặt N>2 phải có completed >= N-2. Giới hạn hai mặt chưa hoàn tất,
  vẫn cho nạp hai mặt trong một cặp; chưa mở rộng dựa trên started/page_out.
- USB client task dùng khoảng chờ/yield 1 ms khi CAPT có owner, giữ 10 ms
  lúc rảnh. Trước đây chèn khoảng chờ cố định 10 ms ở cả hai vị trí cho
  mọi giao dịch tối đa 4 KiB. Đây là giảm overhead lập lịch, không phải
  số đo tốc độ thực tế sau sửa.
- Không gửi GET_DEVICE_ID xen vào phiên CAPT đang có owner. Bulk transfer
  thành công cập nhật riêng liveness USB; tuổi frame CAPT và các cờ giấy/
  lỗi vẫn được kiểm tra độc lập, không giả thành máy in Ready.
- Khi transfer thất bại lưu `requested_bytes` và `actual_bytes` do SDK
  báo để chẩn đoán. Không suy từ các số này rằng có thể gửi lại một phần
  raster an toàn; không thêm retry raster.

`check_cloud.py` chạy engine thật với giả lập giữ completed đứng trong khi
started tiến: không được gửi mặt thứ ba. `check_capt_transfer_buffer.py`
chạy 1000 transfer IN/OUT, xác nhận liveness chỉ tăng sau thành công,
timeout giữ đúng DMA/callback và ghi byte count. Các kiểm thử cancel,
checkpoint, paper wait, USB repair và OTA gate liên quan đều đạt.

Đây là giảm rủi ro từ backlog và độ trễ truyền, chưa phải chứng minh đã
loại bỏ mọi nguyên nhân timeout/thiếu mặt. Cần chạy lại cùng 12 bản trên
máy thật, xác nhận riêng đủ hai mặt từng tờ, không timeout, không reset và
nhịp giấy. Không phát hành stable cho các bo khác trước khi có kết quả.

Người dùng đã tắt/bật riêng máy in một lần để xóa khung raster dở từ bản
cũ. Sau khi USB epoch 10→11 và CAPT mới 0/0/0/0, dọn đúng phiên thử đã hủy
trên ESP; lịch sử job phía server và log điều tra vẫn giữ. Không bỏ qua
OTA gate hoặc giả xác nhận cleanup.

Đã OTA riêng Máy 1 bằng binary public thử 2026122001, 1.429.600 byte,
SHA-256 `9a756b49bfa0ecb48b53dfda034f49fa7b90d29c08af1d9b4a899b0d80e567cc`.
Đọc lại đúng version/ID, USB connected/responsive, CAPT fresh;
transport failures=0, recoveries=0. Kiểm tra heartbeat USB chỉ đọc 12 giây
đạt. Đang chờ người dùng gửi lệnh web mới để kiểm chứng giấy, chưa gọi
đây là nghiệm thu bản sửa hoặc phát hành OTA chung.

## Lượt 44 mặt trên bản thử: chưa đạt

Job `job_d7bd3e21eac982f506ed4df86b2b7020`, 4 trang × 11 bản,
duplex=3, collate=1, artifact 1.663.976 byte. ESP báo completed 44/44 lúc
14:07:04. Người dùng xác nhận **đủ 22 tờ đúng hai mặt, thêm 3 tờ phế
thiếu một mặt**. Không ghi nhận việc hết giấy/in bù là hoàn toàn ổn định.

- Session 2→4 lúc 14:02:10, checkpoint 8/44, submitted=9. Có hết giấy
  thật, người dùng nạp thêm và đóng khay, không tắt máy in.
- Session 4→6 lúc 14:04:44, checkpoint 28/44, submitted=29; frame trước
  dừng có raw flag `0x0200` ở frame+12, sau đó misprint frame[16]&0x80.
  Không có service/jam/cover/paper được giải mã.
- Session 6→8 lúc 14:05:36, checkpoint 30/44, submitted=32.
- Transport failures=0, USB recoveries=0, printer epoch=0 và uptime liên
  tục. Ba lần thay session là dọn/khởi tạo lại CAPT, không reset USB/ESP.

Ba lần bỏ cặp dở và in bù khớp ba tờ phế, chưa đủ bằng chứng rằng
mainboard hỏng hoặc tất cả lần dừng có cùng nguyên nhân ban đầu. Cặp
đang dở bị nhả một mặt rồi firmware in lại từ ranh giới tờ đã xác nhận,
do đó completed=44/44 không đo được số tờ phế đã nhả khi dọn phiên.
Lượt công việc tiếp theo 26 mặt cũng có session 9→11, completed 26/26,
không lỗi USB; chưa có xác nhận giấy của người dùng cho lượt đó.

## Bản chẩn đoán 2026122002

- Ghi `cloud.engine_failure` (sequence/job/stage/side/source_page/band/
  offset/expected_counter/opcode/error/reply_code và bốn counter cuối),
  giữ qua lần khôi phục CAPT, xóa khi ESP reboot. Không chứa tài liệu,
  raster, URL, khóa. Số mặt/page/band bắt đầu từ 1; offset byte từ 0.
  `reply_code=null` khi không có header phản hồi phù hợp; `sequence=0`
  nghĩa chưa ghi lỗi. Không dùng để cộng tiến trình hoặc quyết định replay.
- Sửa điều kiện chờ nguồn giấy: khi khay trống nhưng đang gửi mặt trước
  (`flag=2`) của tờ đã ở trong duplex path, không dừng chỉ vì A0A1 báo
  khay rỗng. Yêu cầu giấy A0A8 thật, jam, nắp, service vẫn chặn; dữ liệu
  nguồn giấy chưa biết vẫn chờ. Không ClearError/Misprint khi chưa có giấy.
  Mặt đầu tờ mới vẫn phải chờ nạp giấy.

Đây là sửa điều kiện khiến mặt đang đảo bị thiếu dữ liệu khi hết giấy và
thêm bằng chứng cho lỗi CAPT còn lại. Chưa chứng minh loại bỏ cả ba ca.
Không tự gửi thêm tài liệu thử hoặc phát hành stable cho Máy 2/3.

Đã build/OTA riêng Máy 1 bản chẩn đoán 2026122002 khi trạm rảnh; đọc lại
đúng version, USB/CAPT fresh, failures/recoveries=0. Binary public không
chứa mật khẩu thiết bị, 1.431.824 byte, SHA-256
`9899c18ebc115406a59a642c0a8e02ec06e15e263f43dd49ffedaf9b47042831`.
Chưa nghiệm thu bản này trên giấy; manifest/bin stable của cả ba máy vẫn
giữ 2026112901. Lần in công việc tiếp theo có thể cung cấp dấu vết còn
thiếu; không gọi gói chẩn đoán là bản đã sửa dứt điểm.

## Phát hành OTA chung theo yêu cầu người dùng

Người dùng yêu cầu phát hành chung bản 2026122002 sau khi được thông báo
lỗi gián đoạn CAPT còn lại chưa xử lý dứt điểm. Dùng nguyên binary public
đã nạp Máy 1 ở trên, không build lại; cập nhật version mặc định trong source
và công bố `firmware/station.bin` cùng `firmware/latest.json` trong một
commit. Giữ `hardware_validated=false`, `release_stage=airprint-preview`.

Các bo có Internet tự kiểm tra mỗi 60 giây khi rảnh; không cắt job đang in
hoặc vượt khóa đối soát/hủy chưa xác minh. Máy 1 đã xác nhận chạy 2026122002;
việc công bố không đồng nghĩa Máy 2/3 đã tải và nạp xong. Không cần cài lại
driver/bộ cài máy tính cho thay đổi firmware này.
