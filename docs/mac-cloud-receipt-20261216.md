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

## Cập nhật 26/12/2026: receipt cloud cũ tự xử lý trên cả 3 OS

Yêu cầu: receipt cloud cũ (`cloud-job.json` trên Mac/Ubuntu, `cloud-job.txt` trên Windows) không
bao giờ làm disable hàng in hoặc dừng bridge nữa, không cần người chạy tay. Lệnh cũ tuyệt đối
không tự in lại.

**Cách xử lý chung.** Khi gặp receipt của một job khác, backend/bridge GET đúng ID bằng credential
hiện có. Server kiểm tra identity/hash. Kết quả xử lý theo bảng:

| Trạng thái / phản hồi | Xử lý |
|---|---|
| `completed` | Chuyển sang `cloud-completed.*`. |
| `failed`, `cancelled`, `uncertain` | Đổi tên `cloud-<state>-…` rồi in tiếp job mới. Không xóa, không gửi lại. |
| HTTP 404/410 (không tồn tại) | Như trên, tên `missing`. |
| Không có credential để hỏi | Như trên, tên `unverifiable`. |
| Receipt rỗng/hỏng | Như trên, tên `invalid`. Receipt được ghi và sync trước PUT, nên hỏng nghĩa là chưa upload. |
| `queued`, `claimed`, `downloading`, `printing`, `waiting_printer`, `paused` | Chờ, hỏi lại mỗi 10 s. Hàng/bridge vẫn bật. |
| 401/403, lỗi mạng, lệch identity | Như trên. |

**Mac/Ubuntu (`mac_backend.pl`).**
- Job chính của receipt (cùng spool ID và identity) vẫn tiếp tục upload cùng ID. PUT idempotent:
  server khử trùng theo `client_job_id`.
- Server báo `failed`/`cancelled`/`uncertain` (hoặc lệch identity/trạng thái lạ):
  - lưu trữ receipt;
  - backend thoát mã 5 (`Not resent:` → CUPS hủy job đó, queue không bị stop).
- Server từ chối hẳn (409/410/413/415/422, hoặc GET 404): lưu trữ và thoát mã 5 tương tự.
- Lỗi mạng/5xx/401/403 thử lại cùng ID tại chỗ mỗi 15 s thay vì thoát mã 4.
- CUPS chạy lại đúng job đã lưu trữ (cùng spool ID và identity) thì không gửi lại, thoát mã 5.
- Monitor Mac resume các queue bị bản cũ stop với thông báo cloud sau khi đã hỏi server. Các thông
  báo đó là `Unresolved different cloud job`, `Cloud job stopped`, `Cloud request failed`,
  `Cloud receipt exists but cloud is not configured`.

**Windows (bridge C#).**
- Lúc khởi động, capture của chính receipt tiếp tục upload cùng ID. Receipt khác được hỏi server;
  khi job đã kết thúc thì receipt và capture vào `Archived\cloud-<state>-…`.
- Job kết thúc trên server, bị từ chối hoặc lệch identity: lưu trữ, ghi `not resent`, bridge
  không `STOPPED`.
- Lỗi mạng/5xx/401/403: thử lại cùng ID.

**Bộ cài.**
- Ubuntu/Mac:
  - không còn dừng vì receipt cloud;
  - gọi `backend --resolve-cloud <station> 120` để hỏi server bằng credential cũ trước khi ghi
    credential mới;
  - nếu job cũ còn chạy thì giữ credential cũ và để backend xử lý tiếp;
  - receipt di chuyển cùng state khi migration;
  - job đang chờ trong queue đã stopped không chặn cài nữa, vì job đó chạy lại qua backend mới.
- Windows:
  - không còn throw vì `cloud-job.txt`;
  - giữ credential cũ nếu receipt chưa xong;
  - bridge STOPPED với job đang chờ trong spooler không chặn cài;
  - listener chưa mở vì đang đối soát job cloud cũ thì chỉ cảnh báo.
- `pending.txt` (LAN chưa rõ kết quả) giữ nguyên quy tắc cũ.

**Kiểm thử.**
- `check_mac_cloud_retire.py` và `check_cloud_fallback.py`. Phần C# chạy bằng mcs/mono trong Docker
  `mono:6.12`.
- `check_mac_state_migration.py`, `check_ubuntu.py`, `check_installers.py`, `check_windows_exe.py`.
- Chưa chạy trên Mac/Ubuntu/Windows thật. Cần cài lại bộ cài mới.
