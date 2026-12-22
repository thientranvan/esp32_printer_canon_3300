# Máy 1: cloud receipt cũ chặn lệnh Mac mới

Ngày 16/12/2026, CUPS Máy 1 bị disabled với thông báo
`Unresolved different cloud job; inspect cloud-job.json`. Lệnh 421 đã bị
hủy trên CUPS, không tự gửi lại. ESP .199 không giữ job, USB/CAPT fresh,
counters 2/2/2/2, không lỗi transport/giấy/nắp/service.

Đọc server chỉ đọc: các print_client_jobs gần nhất của Máy 1 đều completed;
lệnh gần nhất tạo 14/12 có progress 9/9. Chưa đọc trực tiếp được receipt
root trên Mac nên không tự khẳng định ID receipt khớp lệnh gần nhất hoặc
xóa file dựa vào việc ESP đang rảnh.

Lỗi code: chỉ cần cloud-job.json tồn tại là cloud_was_selected ép mọi job
mới sang cloud; cloud_print thấy ID mới khác receipt thì dừng queue. Không
đối chiếu GET trạng thái của receipt cũ trước khi chặn. Trường hợp upload
đã hoàn tất nhưng client ngắt trước khi archive receipt gây khóa kéo dài.

## Sửa backend

- GET đúng jobs/client-ID bằng credential của client, kiểm tra schema,
  station_id, client_job_id, sha256 trùng receipt cũ. Chỉ state=completed mới
  chuyển cloud-job.json sang cloud-completed.json; không PUT hoặc gửi lại.
- ID/hash sai, thiếu credential, 404/auth/network error, queued/printing/
  uncertain/failed/cancelled: giữ receipt, không suy ra hoàn tất.
- Sau reconcile, job mới ưu tiên LAN; retry đúng spool ID/identity đã
  completed vẫn theo receipt cloud để tránh chuyển đường rồi in trùng.
- Monitor chỉ resume queue có đúng lỗi Unresolved different cloud job sau
  khi reconcile thành công. Không cần cùng LAN để GET cloud, không sửa queue
  operator pause. GET đối soát giới hạn 8 giây, không retry trong monitor.

`check_mac_cloud_retire.py` kiểm tra GET identity/hash, trạng thái chưa kết
thúc, HTTP lỗi, không PUT/replay, đổi đường đúng cho job mới và resume queue
cloud khi LAN không có. Các kiểm thử fallback và LAN pending vẫn đạt.

Cần cập nhật backend root trên Mac một lần; script bảo trì kiểm tra cả
Máy 1 và Máy 2. Không cần OTA ESP, không sửa server app/database. Chưa ghi
nhận khôi phục live cho đến khi người dùng cài và đọc lại trạng thái.

## Cập nhật 22/12/2026: receipt cancelled/failed

Máy 3 bị disabled từ 22/12 06:42 vì receipt `client-1590a9f3…` (CUPS job 320,
23/11): server trả `cancelled`, sha256 khớp; job 320 chỉ còn trong lịch sử CUPS.
Người dùng đổi tên tay sang `cloud-cancelled-320.json`, `cupsenable`; queue idle.

Monitor nay tự xử lý trường hợp này: GET đúng identity/hash, state `cancelled`
hoặc `failed`, và `lpstat -W not-completed -o QUEUE` không còn spool job của
receipt thì đổi tên sang `cloud-<state>-<spool>.json` (không xóa, không gửi lại,
không ghi là completed) rồi resume queue. `uncertain`, chưa kết thúc, 404/auth/
network error, hoặc spool job còn trong CUPS: giữ receipt. Đường in (backend
CUPS) không đổi; GET đối soát tối đa mỗi 30 giây.
