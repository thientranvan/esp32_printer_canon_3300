# Máy3: UART và xung đột địa chỉ ngày08/11/2026

Người dùng xác nhận chỉ cắm COM vào Mac, không nguồn ngoài/máy in/OTG.
Cổng hiện tại /dev/cu.usbserial-2120, không tiến trình giữ trước khi đọc.
Mở pyserial đúng một lần115200, DTR/RTS=false trước open, giữ liên tục.
Ngay lúc open15:22:53 có ROM POWERON; không dùng lần này làm bằng chứng
reset tự phát vì mở COM từng gây reset trên bo này. Không gửi reset/flash.

UART in uptime tăng mỗi3giây, Wi-Fi status3/channel5, AP clients0;
không thấy watchdog/panic hoặc disconnect trong cửa sổ theo dõi.
Server xác nhận đúng station esp32-1051db786a34,FW2026110505,
boot_id1c3e2a5721abf477, lúc08:24:58UTC uptime124s, RSSI-29,
disconnects0, BSSID C2:49:43:11:EE:FC. Không có máy in nên USB không nhận
là đúng điều kiện thử, không chẩn đoán lỗi USB từ việc này.

Phát hiện chắc chắn: en0 của Mac đang DHCP192.168.1.201/24,
gateway192.168.1.1; UART ESP cũng báo LAN192.168.1.201. Vì Mac sở hữu
địa chỉ đích, curl .201 không tới ESP. Nếu cùng broadcast domain thì còn
xung đột ARP giữa hai thiết bị; kể cả khác AP/subnet vật lý, cùng IP với
Mac vẫn khiến kiểm tra trực tiếp từ Mac sai đích. Không suy ra reset từ
curl thất bại. Không đổi Wi-Fi hoặc IP Mac trong lượt kiểm tra.

Cần dành riêng .199–.201 ngoài pool DHCP hoặc reservation đúng MAC trên
router mạng vận hành; không đặt IP tĩnh ESP vào pool còn cấp cho client.
Chưa có quyền/khả năng cấu hình router qua phiên này. Mã POWERON lịch sử
không đủ kết luận firmware hay nguồn; cần log reset tự phát khi UART vẫn
mở, đối chiếu có/không COM và đường nguồn. Không flash suy đoán để che lỗi.

Kết thúc monitor4phút: uptime3->237s liên tục, không boot mới sau lần mở
COM, không log mất STA/panic/watchdog. Heap dao động nhưng không có bằng
chứng cạn heap trong cửa sổ này. Đóng monitor sau đo, không mở lặp cổng.

## Nạp lại theo yêu cầu người dùng

Nạp public2026110505 qua COM /dev/cu.usbserial-2120, xác nhận MAC
10:51:DB:78:6A:34 trước nạp. Đọc metadata OTA kiểm tra CRC, active slot1;
ghi riêng image1377200byte vào0x310000, esptool xác minh hash thành công.
Giữ nguyên NVS/otadata/FFat; không erase toàn flash, không đổi Wi-Fi Mac.
Xóa file metadata tạm sau khi chọn slot, không đưa bản sao flash vào repo.
Sau nạp mở monitor đúng một lần: STATION PASS, LAN192.168.1.201,
Wi-Fi status3, uptime tăng. Lần POWERON ngay khi mở COM vẫn có thể do
mở cổng; không kết luận đã chữa reset hoặc xung đột IP bằng nạp lại image.

## Đối chiếu nguồn ngoài qua COM — reset tái hiện

Người dùng rút COM khỏi Mac và cấp nguồn ngoài qua cùng cổng, không máy in.
Mac lúc kiểm tra chuyển sang DHCP192.168.1.48, HTTP .201 đã đọc được đúng
ID Máy3. Do đó reset tiếp theo không thể giải thích chỉ bằng IP trùng Mac.
Không thao tác reset/OTA/mở serial trong cửa sổ nguồn ngoài.

Server ghi các boot_id khác nhau:
-08:39:17UTC: b6320b2281e5d3c9, heartbeat uptime4s.
-08:39:37UTC: a04e18dbb61e42a1, uptime5s.
-08:40:17UTC: 8450208698be4f23, uptime21s.
-08:40:57UTC: ac43c03f41fce9c9, uptime22s.

Ít nhất3 lần reboot trong~100giây. HTTP trực tiếp trả reset_reason1 POWERON,
FW0505, Wi-Fi RSSI-36..-39, disconnects0 trong từng boot. Heartbeat200
sau boot, không job/USB máy in. Không kết luận không có disconnect ngay
trước reset vì counter nằm trong RAM. Tuy nhiên boot_id thay đổi chứng
minh reset thật, không phải chỉ lỗi mạng.

Cùng image khi COM cấp từ Mac vừa giữ uptime237s không reset tự phát;
nguồn ngoài tái hiện reset nhanh. Bằng chứng ưu tiên kiểm tra sạc/dây,
đường5V/3V3/EN/USB-UART của bo. POWERON không chỉ rõ linh kiện hỏng;
chưa chứng minh nguyên nhân tuyệt đối và chưa có UART lúc dùng nguồn ngoài.
Yêu cầu đổi sạc5V+dây khác để đo đối chứng, không flash sửa suy đoán.

## Đổi dây nguồn ngoài — vẫn reset

Người dùng xác nhận đã đổi dây; không báo đổi sạc. Bắt đầu theo dõi mới:
08:42:50UTC boot edbdfc3691408528 uptime25s;
08:43:30UTC boot647ca0aab37df4fc uptime29s, xác nhận reset sau đổi dây.
Boot này lên uptime89s lúc08:44:30UTC; lần đọc HTTP sau đó lại uptime9s,
reset_reason1 POWERON. Ít nhất2reset trong cửa sổ sau đổi dây.
Wi-Fi RSSI-43..-46, heartbeat200 trong mẫu thành công; không job/máy in.
Đổi dây chưa khắc phục. Bước đối chứng tiếp: đổi riêng bộ sạc5V,
giữ dây mới và cổng COM. Không kết luận dây cũ là nguyên nhân hoặc bo hỏng.

## Đổi cả sạc, giữ dây mới — cửa sổ5phút không tái hiện

Người dùng xác nhận đổi thêm sạc. Theo dõi server20giây/mẫu từ
08:47:25UTC đến08:52:25UTC: boot_id50b4dc8d7f0c527a giữ nguyên,
uptime21->321s tăng liên tục. Mẫu heartbeat200/failures0, STA disconnects0,
RSSI khoảng-36..-40, cùng FW0505; không máy in/job, không OTA/reset.
So với cùng dây mới+sạc trước đã reset ít nhất2lần, kết quả nghiêng về
sạc/đường cấp nguồn cũ. Chưa đo điện áp hoặc thử tải máy in; không khẳng
định loại bỏ mọi lỗi phần cứng hoặc đã nghiệm thu dài hạn. Giữ sạc+dây mới
để dùng và theo dõi; chưa có bằng chứng cần sửa firmware cho reset này.
