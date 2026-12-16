# Word Mac: tài liệu ngang nhưng gửi in dọc

Ngày 06/12/2026, kiểm tra hàng đợi Máy 2 trên Mac. Word Layout và Page Setup
đều báo Landscape nhưng Quick Preview hiện khung dọc, nội dung bị cắt.
Job CUPS 348 có mirror=true/MirrorPrint=true và PMOrientation=4.
Không gửi thêm lệnh in giấy trong lượt chẩn đoán.

DOCX gốc có pgSz w=16838/h=11906 (A4 ngang), thiếu w:orient. Tạo bản sao
cạnh file gốc, bổ sung orient=landscape, không sửa nội dung hoặc file gốc.
Chỉ bổ sung thuộc tính chưa đủ: Word vẫn báo section 1 khác printer page
size khi thử xuất qua Open in Preview. Chọn No, không tiếp tục với mismatch.

Trên bản sao: bỏ Flip Horizontally trong Print/Layout; mở File/Page Setup,
Format For đúng hàng đợi Máy 2, chọn lại A4 rồi OK. Sau đó Quick Preview
hiện đúng một trang ngang, toàn bộ bảng và chữ không lật gương, không bị
cắt như trước. Lưu bản sao rồi mở lại Print: Máy 2, 1/1 trang, Layout không
còn Flipped Horizontally. Để sẵn hộp thoại, không bấm Print.

Phân biệt: đây là xác minh bản xem trước Word, chưa xác nhận tờ giấy.
Lỗi nằm trong cấu hình tài liệu/Print trước ESP; không thay firmware, bộ
cài, hoặc mặc định toàn bộ queue sang landscape (sẽ làm sai tài liệu dọc).
Không kết luận thiếu orient là nguyên nhân duy nhất; đồng bộ Page Setup
mới làm preview đúng. Tài liệu người dùng và dữ liệu nhân sự không vào repo.

Đã thử renderer của skill documents nhưng Python thiếu pdf2image; máy cũng
không có soffice/Poppler trên PATH. Kiểm tra trực tiếp bằng Word gốc; không
ghi nhận render_docx.py đã đạt.
