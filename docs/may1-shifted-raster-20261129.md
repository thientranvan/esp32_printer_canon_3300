# Máy 1: lệch/cuộn nội dung, sọc đen và gián đoạn CAPT

## Bằng chứng ngày 29/11/2026

- Người dùng gửi ảnh bản in: trang ngang 2-up, cột trái bị cuộn nội dung;
  sọc nhiễu dọc giữa trang. Sau tờ lỗi máy dừng, RGB vàng, sau đó chạy tiếp.
  Người dùng xác nhận lệnh đã in xong; chưa xác nhận các tờ đều đúng nội dung.
- Máy 1 `esp32-98c377a136b0`, firmware `2026112801`.
  Lệnh web `job_83d0db03c5702b7bfc45eeb74ab11d4b`: 2 trang raster,
  4 bản, duplex=3, collate=true, nup=2, landscape. Server ghi completed 8/8.
- ESP báo tải lần 1 đủ 1.310.332 byte, HTTP 200, phase=verified.
  Bản lưu trên server có SHA-256
  `5de81490ce3135fafb410f5097acbdbdcda8f307bc58a9ece7064478c8a7ad21`.
- Tải bản lưu chỉ đọc qua SSH, xác minh hash; giải nén cả hai trang bằng
  decoder Hi-SCoA trong `tests/airprint`, dùng tham số D0A4 của từng trang.
  Mỗi trang đủ 4736×6774 pixel, mọi band tiêu thụ hết dữ liệu, EOB hợp lệ.
  Trang raster đầu khớp nội dung ảnh nhưng bố cục đúng, không có sọc/cuộn.
  Decoder cùng họ captdriver với encoder: chưa loại trừ mọi khác biệt giữa
  decoder phần mềm và decoder phần cứng LBP3300.
- Diagnostic USB có timeout C0A0 nhưng tuổi lỗi khoảng 58 triệu ms (~16 giờ).
  Không dùng lỗi cũ này làm bằng chứng sự cố vừa xảy ra. Sau lệnh CAPT fresh,
  counters 6/6/6/6, không cờ giấy/kẹt/nắp/service. Không có COM để bắt log.

## Điểm nghi vấn đã sửa trong source, chưa nghiệm thu giấy

`cloudPrint` trước đây nhận thêm mặt khi `started >= number-2` và
`completed >= number-4`. Bắt đầu in không chứng minh bộ đệm raster đã rảnh.
Tài liệu code tham chiếu captdriver cảnh báo dùng page_printing thay page_out
có thể gây shifted print:

https://github.com/mounaiban/captdriver/blob/62719249ac34633338be54bc74beddd0e7003d38/src/prn_lbp2900.c#L355

Đây là code LBP2900, không phải bằng chứng trực tiếp về giới hạn LBP3300.
Tuy nhiên điều kiện admission của firmware đang cho phép trạng thái nguy hiểm
này và cần thử loại trừ. Thay mốc started bằng exiting (`page_out`), giữ cửa sổ
hai mặt để đủ một cặp duplex; vẫn giữ chặn completed. Không retry khung raster
đã gửi, không tăng tiến trình bằng thời gian, không reset máy in để che lỗi.

Phạm vi sửa: engine trên ESP cho web và IPP. Backend CAPT LAN Mac/Ubuntu và
Windows vẫn có điều kiện started tương tự; bản sửa này chưa thay backend đó.
Không khẳng định mọi đường in đã hết lỗi.

## Kiểm chứng và giới hạn

`python3 check_cloud.py`: mô phỏng started tăng trước exiting, bắt buộc chờ
exiting mới gửi mặt thứ ba; kiểm tra duplex, nhiều trang, copies, checkpoint,
cancel và lỗi transport. Đây là kiểm thử logic, không thay thế kiểm tra giấy.

Build thử `2026112901` dành cho kiểm chứng; chưa thay stable manifest, chưa
OTA bo trong lượt điều tra này. Cần so sánh nhiều bản cùng tài liệu và in đủ
nhiều mặt để vượt cửa sổ bộ đệm. Xác nhận riêng giấy đúng, counter và trạng
thái phục hồi. Chưa có log đúng thời điểm vàng nên chưa xác định chính xác
nhánh gây gián đoạn (misprint, counter timeout hay lỗi transport).

Không sửa app, database hoặc dịch vụ server. Không lưu tài liệu người dùng
hay ảnh bản in vào Git.

## Phát hành OTA 2026112901

Người dùng xác nhận chỉ tờ thứ hai trong bốn bản bị lỗi, sau đó in tiếp bình
thường. Sau trao đổi về tốc độ, người dùng báo hiện ổn, chưa thấy khoảng nghỉ
và yêu cầu phát hành update. Chưa có bằng chứng version trên bo trong lượt
thử này nên không ghi nhận đây là nghiệm thu phần cứng riêng của 2026112901.

Phát hành đúng binary build thử đã có, không build lại: 1.429.392 byte,
SHA-256 `f2020057c43a5df385947a5572b637e2033204641951abc37fc16d4a345ced2e`.
`firmware/station.bin` và `firmware/latest.json` cùng commit; giữ
`hardware_validated=false` và `release_stage=airprint-preview` vì chưa nghiệm
thu đầy đủ AirPrint và chưa chứng minh loại bỏ mọi nguồn gây lệch raster.
Default version trong source cũng tăng lên 2026112901.

Các bo có Internet tự kiểm tra mỗi 60 giây khi rảnh, không cắt lệnh đang in.
Việc phát hành không đồng nghĩa đã xác nhận cả ba bo nhận bản mới. Không cần
đổi bộ cài cho thay đổi engine web/IPP này; backend CAPT LAN vẫn như phạm vi
đã nêu trên. Tiếp tục theo dõi giấy thật và thời gian gián đoạn.
