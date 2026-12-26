# Ubuntu desktop: máy in LAN ESP32 / LBP3300

Ubuntu 22.04/24.04, CUPS 2.x; build bộ nén theo CPU máy cài, không cần driver Canon
độc quyền, không cần Windows/Mac hoặc VPS để in LAN. Ubuntu chỉ phải bật khi chính
nó gửi lệnh. CUPS và bộ lọc Ubuntu render PDF; ESP giữ USB, trạng thái và điều khiển
máy in. Không có agent gửi trạng thái hàng đợi máy tính lên webserver.

Trên trang ESP, mở **Cài máy in Windows / Mac / Ubuntu**, tải `install_ubuntu.py`,
mở Terminal tại thư mục tải và sao chép lệnh của đúng trạm:

```sh
sudo python3 ./install_ubuntu.py 192.168.1.199
sudo python3 ./install_ubuntu.py 192.168.1.200 'Máy 2'
sudo python3 ./install_ubuntu.py 192.168.1.201 'Máy 3'
```

Không truyền tên: hỏi tên khi Terminal tương tác, mặc định lấy từ ESP. Bộ cài đọc
`/setup/profile.json`, xác minh ID/model/IP; tên queue dựa ID, cài lại cùng bo cập
nhật tên/IP trên queue cũ. Dừng nếu queue đang có lệnh hoặc có pending chưa đối soát,
không xóa job để cài lại. Không nhận mật khẩu/token trạm.

Bộ cài dùng apt cài CUPS/cups-filters, Poppler, Pillow, bubblewrap và công cụ build;
kiểm SHA-256 các source tải từ GitHub tại một commit cố định (không phải `main`, tránh
lệch hash như 25/12 với `mac_backend.pl`) và source bộ nén upstream cố định. Build bằng
user nobody; source/license GPL được giữ cạnh binary trong
`/usr/lib/cups/filter/esp32printer`. Chỉ dùng source đã kiểm hash, không tải binary
Canon hoặc binary build sẵn theo kiến trúc. Không nhúng bộ cài vào flash ESP.

Máy in xuất hiện trong LibreOffice, Chrome và hộp thoại in chuẩn của desktop.
Mặc định A4, cassette 1, 600 dpi. CUPS xử lý bố cục nhiều trang trên một mặt và
hướng giấy; backend xử lý copies/collate và hai mặt, cạnh dài/cạnh ngắn. Giới hạn
42 mặt sau bố cục, PDF đầu vào 20 MiB, spool CAPT 20 MiB; chưa hỗ trợ khay/khổ khác.
`number-up`, `page-ranges`: CUPS truyền trong argv[5], pdftopdf riêng của filter áp
dụng (đo 26/12: PDF 17 trang, `number-up=2` ra 9 mặt). `page-ranges` đếm **mặt sau bố
cục** (ngữ nghĩa CUPS): `-o number-up=2 -o page-ranges=1-6` là mặt 1–6 = trang gốc 1–12.
cups-filters 1.28 chưa có `input-page-ranges`.
Job cloud lớn hơn một artifact ESP (4096 bands / 4 MiB) không còn dừng queue: backend
chia thành nhiều job cloud liên tiếp gồm các tờ trọn vẹn (giữ cặp mặt sau/trước), tiêu đề
`… (i/n)`, gửi phần sau khi phần trước completed; collate nhiều bản thì lặp đủ các phần
cho từng bản, không collate thì mỗi phần giữ copies. Receipt mở hoặc receipt completed
cho biết phần tiếp theo khi CUPS chạy lại; phần nào failed/cancelled thì kết thúc job
CUPS (không in phần còn lại, không gửi lại). Chỉ một tờ đơn lẻ vượt giới hạn mới kết
thúc job (exit 5), queue vẫn bật. Cầu Windows chưa chia job.
Backend kiểm toàn bộ spool trước khi gửi lệnh; dừng queue khi lỗi. Marker
`/var/cache/cups/esp32printer/<station-id>/pending.txt` ngăn tự in lại khi kết quả
chưa rõ. Không tự xóa marker/resume sau lỗi: đối soát giấy và job trên ESP trước.

Trong khi in, CUPS nhận tiến trình/lỗi từ backend. Xem trạng thái ESP trực tiếp tại
`http://<IP>`; Ubuntu chưa có cửa sổ trạng thái riêng như Windows/macOS, cũng chưa
có monitor nền đồng bộ CUPS lúc rảnh. Trạng thái mặc định "Idle" của CUPS không
thay thế trạng thái máy in qua USB trên ESP.

## Kiểm tra

```sh
python3 check_ubuntu.py
python3 check_ubuntu.py --render
```

Đã chạy trên Mac: hash manifest, đầu vào/tùy chọn lỗi, sinh backend Linux và tự
kiểm parser. Trên Ubuntu 22.04: Poppler → Pillow → bộ nén CAPT trong sandbox →
parser production đạt; thử native `pdftopdf` với 2-up/ngang/duplex và PPD lint đạt.
Các công cụ CUPS kiểm thử chỉ giải nén trong `/tmp` trên VPS, không cài/start CUPS
hoặc thay dịch vụ web production. Chưa chạy bộ cài đầy đủ trên desktop Ubuntu và
chưa xác nhận giấy in thực tế từ Ubuntu; đặc biệt cần nghiệm thu chiều hai mặt.

Cài thật 25/12/2026 trên Ubuntu: LBP3300 hai mặt thủ công ra lật cạnh ngắn với cả
DuplexNoTumble và DuplexTumble (bit 0x08 trong tham số trang không đổi chiều). Người
dùng xác nhận giấy đúng cạnh dài bằng cách tạm: xoay 180° trang chẵn trong PDF rồi in
DuplexNoTumble. Filter nay tự làm: cạnh dài xoay 180° mặt chẵn sau bố cục (mặt sau,
backend/trạm ghép cặp 1–2, 3–4… cho mọi bản/collate); cạnh ngắn không xoay. Bản filter
này chưa được in giấy nghiệm thu.

26/12/2026, Máy 2 job cloud 35 (DuplexTumble, đầu tiên từ Ubuntu): filter đặt bit 0x08
byte 9 D0A0 cho cạnh ngắn, trạm chép bit vào byte cuối E1A9 (`station/cloud_print.h`);
máy in trả `00 10` thay vì `00 01` (cassette 1) ở mọi lần thử lại (engine_failure seq 86),
trạm đứng `session_interrupted`. Các job NoTumble trước đó (bit = 0) đều in. Filter nay
không đặt bit 0x08 nữa; cạnh ngắn chỉ khác cạnh dài ở chỗ không xoay mặt sau.

Bubblewrap phải chạy được với tài khoản CUPS; sandbox lỗi thì render thất bại,
không có fallback bỏ sandbox hoặc tự đổi cấu hình kernel. Cài thật 25/12/2026:
profile AppArmor `/usr/sbin/cupsd//third_party` chặn mount của bwrap (dmesg
`apparmor="DENIED" operation="mount" comm="bwrap"`, filter báo "Ubuntu CAPT render
failed"). Khi AppArmor bật và có profile cupsd (không bị disable), bộ cài thêm một lần
`/usr/lib/cups/filter/esp32pdf Uxr,` vào `/etc/apparmor.d/local/usr.sbin.cupsd` rồi
`apparmor_parser -r /etc/apparmor.d/usr.sbin.cupsd`. Filter khi đó không bị AppArmor
giới hạn nhưng vẫn chạy bằng user CUPS và Poppler vẫn trong bwrap.

Đã triển khai 24/10/2026: source/bộ cài lên GitHub; Máy 1 nạp COM (đúng MAC,
hash verified), Máy 2/3 nạp OTA (HTTP 200). Sau reboot cả ba healthy, Wi-Fi nối,
cloud idle, heartbeat 200. Đã đọc lại HTML từng trạm: `ubuntu-command` chứa đúng
IP `.199`/`.200`/`.201`; link GitHub và toàn bộ hash asset bộ cài đã xác minh.

Ca thử copies=2 bằng native pdftopdf đã phát hiện nhân bản trang phía CUPS.
PPD cuối nhận application/pdf trực tiếp; filter tự gọi pdftopdf với copies=1,
backend xử lý copies/collate sau ghép cặp hai mặt để không in nhân đôi số bản.
