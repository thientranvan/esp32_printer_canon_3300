# Mac: tự bỏ khóa receipt sau khi ESP đã dọn lệnh

Máy 2 ngày 16/12: sau job 384 completed 1/1, có lệnh LAN mới bị gián đoạn
và nhiều lệnh CUPS bị người dùng hủy. CUPS dừng queue với
`Previous result uncertain; inspect pending.txt`. ESP giữ job LAN
`mac-17f1ecfbeee99c5800ae8e4da9b79e4bce333f8add27786e9301c14d`, 0/1,
inactive/waiting_printer, session_epoch=0/printer_epoch=1. Không có lỗi USB
transport hoặc cờ giấy/nắp/service trong mẫu; không suy ra tờ chưa từng ra.

Người dùng yêu cầu bỏ lệnh dở và tự xử lý khóa cũ. Gửi delete đúng ID trên
ESP qua API quản trị; xác nhận job ID rỗng, CAPT fresh, counters 0/0/0/0,
không processing/printing, có giấy. Marker Mac vẫn nằm trong thư mục root
mode 700 nên tài khoản Mac không tự sửa trực tiếp được.

## Bản sửa backend Mac

- Dấu pending hợp lệ được rename thành pending-retired-TIME-PID.json, giữ
  nguyên nội dung để đối chiếu; không xóa hoặc gửi lại tài liệu cũ.
- Chỉ làm khi đọc trực tiếp đúng ESP qua LAN, USB/CAPT fresh và responsive,
  không lỗi service/giấy/kẹt/nắp, counters bằng nhau, không processing/printing;
  đồng thời ESP không còn job và counters bằng 0, hoặc đúng ID pending đã
  completed / cancelled với printer_cancel=cleared.
- Giữ marker khi ESP có job khác, còn active/waiting/uncertain/paused, dữ liệu
  cũ, counter thiếu/không đều hoặc cleanup chưa xác minh. Không dùng status
  cloud được cache để quyết định retire.
- Monitor chỉ cupsenable khi queue disabled có đúng thông báo backend
  `Previous result uncertain; inspect pending.txt` và vừa retire thành công.
  Không dùng CUPS-Add-Modify-Printer; không resume queue do operator pause.
- Backend trước lệnh mới cũng kiểm tra lại điều kiện để bỏ marker cũ đã sạch.

Phạm vi này giải quyết khóa sót sau khi dọn/hủy, không tự hủy lệnh chỉ vì
hết giấy/kẹt giấy. Giữ checkpoint khi lệnh còn khả năng tiếp tục. Chưa sửa
nguyên nhân gián đoạn CAPT hoặc mọi trường hợp orphan CUPS process.

## Kiểm chứng

`python3 check_mac_pending_retire.py`: file thật, CUPS giả lập, kiểm tra
rename giữ bytes, completed/cancelled/empty, stale/busy/fault/foreign/active,
queue đang idle, operator pause và đúng uncertainty stop. Monitor, LAN
recovery, cloud fallback và Perl syntax/self-check đều đạt.

Cài lên Mac cần quyền quản trị một lần vì backend và receipt thuộc root.
Không sửa quyền thư mục hoặc đưa mật khẩu ESP vào backend. Không cần đổi
firmware ESP cho bản sửa marker này. Chưa ghi nhận cài live đến khi chạy
installer quản trị và đọc lại queue/receipt.

## Kiểm tra sau lần cài đầu

Hash installed đã đúng nhưng queue vẫn disabled. Phát hiện monitor đổi cache
station nhưng chưa đổi biến pending nên tìm nhầm thư mục chung. Đã sửa đường
dẫn pending ngay khi chọn station; bổ sung kiểm thử qua entry point monitor
với hai thư mục station, xác nhận chỉ marker Máy 2 được archive/queue resume.
Kiểm thử đạt. Lần đầu chưa khôi phục queue live; cần áp dụng lại bản sửa nhỏ
qua cùng script quản trị. Không sửa hay cắt lệnh Máy 1 đang chạy.

## Xác minh cài lại thành công

Sau khi người dùng chạy lại script quản trị: hash backend installed trùng
repo `30454bacee75f68a70f1dd87143402bd5b38073cb2e351238c57d9a0a75fdcf6`.
CUPS Máy 2 idle/enabled từ 15:11:49 ngày 16/12, không còn thông báo
Previous result uncertain và không còn job chờ Máy 2. ESP job ID rỗng,
USB responsive/CAPT fresh, counters 0/0/0/0, không lỗi giấy/nắp/service.
Không gửi trang thử trong lượt này. Job 421 của Máy 1 vẫn giữ nguyên.
