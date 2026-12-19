# Windows: sửa bộ cài và bridge, 19/12/2026

## Thiết bị và kiểm tra trước sửa

Windows `DESKTOP-7J80CI1`, địa chỉ 192.168.1.205, hỗ trợ SSH do người dùng
chủ động cài. Đối chiếu fingerprint khóa host do người dùng cung cấp với
khóa nhận qua SSH trước khi kết nối. Không dùng Remote Desktop, không thay
Windows Update hoặc chính sách thực thi script toàn máy, không sửa server.

Ba bridge đang chạy binary từ tháng 10–11. Có source mới hơn trên đĩa
nhưng binary vẫn cũ; không thể coi có bridge.cs mới là đã cập nhật.
Máy 1/2 có listener 19101/19102; Máy 3 không có listener vì capture 0 byte
từ 02/11 bị coi là công việc chưa rõ kết quả. Không có pending/cloud receipt
cho file rỗng này. Các queue USB cũ có lệnh chờ; không xóa hoặc thay đổi.

## Nguyên nhân tái hiện và bản sửa

1. Bộ cài mới dừng tại `Add-Type` với `Warning as Error` CS0649:
   `Esp32CaptBridge.LanProfile.schema` không được gán trong C# vì nhận từ
   DataContractJsonSerializer. Khởi tạo rõ giá trị mặc định cho các trường
   LanProfile/CloudConfig/CloudReceipt; không tắt cảnh báo toàn bộ compiler.
   Kiểm thử C# fallback nay dùng `-warnaserror+` để bắt hồi quy này.
2. Binary bridge .NET khởi động với SecurityProtocol `Ssl3, Tls`. Probe native
   cùng code đọc trạng thái thất bại `Could not create SSL/TLS secure channel`.
   Thêm TLS 1.2 trong cùng probe thì connected=true, fresh=true. PowerShell
   gọi API thành công không chứng minh binary .NET có cùng mặc định TLS.
   Thêm TLS 1.2 vào đường status cloud (đường gửi job đã có); không bỏ kiểm
   tra chứng chỉ. Xóa monitor-error.txt lịch sử khi SetPrinter thành công.
3. Startup lưu capture rỗng vào Archived/empty-GUID-NAME trước kiểm tra khóa.
   Chỉ khi không pending.txt/cloud-job.txt, không có .capt.progress và file
   mở độc quyền xác nhận đúng 0 byte. Không xử lý tự động file có dữ liệu
   hoặc receipt/progress. Không gửi lại file rỗng và không mất dấu kiểm tra.

Windows Forms đã sửa ở release trước trong cùng phiên công việc: Run()
không truyền form để khởi động ẩn, timer/tray còn hoạt động, chỉ bật do job
cục bộ hoặc print-event. Lỗi ESP offline lúc không có job không mở form.

## Sửa trực tiếp và nghiệm thu

- Máy 2 cài lại thành công sau sửa CS0649; ban đầu vẫn Offline giả, sửa
  TLS mới về PrinterStatus=0 và lưu được JSON trạng thái cloud.
- Máy 3 cài lại thành công, archive đúng một capture 0 byte; listener
  19103 mở và không còn khóa pending. Hiện PrinterStatus=128 khớp API
  connected/responsive/fresh=false. Đây là trạng thái thiết bị, không báo
  đã in thử hoặc đã sửa mọi sự cố nguồn/USB của Máy 3.
- Máy 1 có job Windows ID 5, ba trang, xuất hiện trong lúc bảo trì. Pause
  riêng queue, kiểm tra không pending/cloud receipt/capture/kết nối nhận
  data đang hoạt động; compile + self-test candidate trước khi thay bridge.
  Backup binary cũ, thay riêng bridge, kiểm tra listener rồi resume queue.
  Không xóa, không tạo lại job. Lệnh gốc chuyển qua cloud do LAN không tới,
  server/ESP xác nhận `job_6e62b1d8bbf884e44e511d0c2820c94b819573c3`
  completed 3/3; bridge ghi Cloud completed 3/3 và tự dọn receipt/capture.
  Chưa có xác nhận giấy thật của người dùng trong lượt này.
- Sau khi job hết, chạy chính bộ cài `-AllStations` trên Windows: cả ba
  lần self-test và cài đạt, không tạo queue trùng, tên Máy 1/2/3. Cuối lượt:
  Máy 1/2 PrinterStatus=0; Máy 3=128 như trạng thái USB server. Cả ba bridge
  Ready trên localhost, không còn capture/pending/cloud receipt chờ.
- Ba status task chạy trong phiên desktop. Kiểm tra process Windows tại
  thời điểm rảnh có MainWindowHandle=0; script installed có Run() và gate
  lỗi theo local job. Chưa reboot Windows trong lượt kiểm tra.

## Kiểm thử và phát hành

Host C# strict compile và mô phỏng parser/options/duplex/copies/recovery,
cloud lost-response, archive capture rỗng (giữ file nonempty và mọi receipt/
progress); packaging PS1/EXE resource, PE x64/UAC/hash đạt. Bộ cài PS1 mới
được chạy trực tiếp trên Windows thật cho cả ba trạm. EXE đã rebuild để
nhúng đúng PS1 mới. Tải lại bản phát hành từ commit `c2baf00`, đối chiếu
SHA-256, chạy `check_windows_status.ps1` và `ESP32PrinterSetup.exe --self-test`
trên Windows thật đều đạt; các self-test không đổi driver/hàng đợi.
Kiểm tra GUI/UAC bằng người dùng vẫn là bước riêng.

Bản EXE: [ESP32PrinterSetup.exe](https://raw.githubusercontent.com/thientranvan/esp32_printer_canon_3300/main/installers/ESP32PrinterSetup.exe).
SHA-256: `fce34f283273254f5ebbfab322bf89e1e290a80af97d050c06d8d832e7911916`.
Các máy Windows khác cần chạy lại bộ cài để nhận bridge và status script mới;
Windows `.205` đã cập nhật đủ ba trạm, không cần người dùng cài lại.

Không OTA ESP trong lượt sửa này. Mac/Ubuntu không cần cài lại cho các sửa
C# trên Windows; thay đổi login popup Mac đã ghi riêng trong
`status-on-print-20261219.md`.
