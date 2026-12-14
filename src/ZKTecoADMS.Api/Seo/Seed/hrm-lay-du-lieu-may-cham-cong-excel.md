---
site: hrm
slug: cach-lay-du-lieu-may-cham-cong-ra-excel
title: 3 cách lấy dữ liệu máy chấm công ra Excel (USB, phần mềm, online)
metaTitle: Cách lấy dữ liệu máy chấm công ra Excel: 3 cách nhanh nhất
metaDescription: Hướng dẫn lấy dữ liệu máy chấm công vân tay, khuôn mặt ra file Excel bằng USB, phần mềm cài máy tính hoặc phần mềm chấm công online — ưu nhược điểm và lỗi hay gặp.
keywords: lấy dữ liệu máy chấm công, xuất dữ liệu máy chấm công ra excel, tải dữ liệu máy chấm công, máy chấm công xuất file excel, dữ liệu máy chấm công usb, file chấm công từ máy
summary: Có 3 cách đưa dữ liệu từ máy chấm công ra Excel: chép bằng USB, kéo về bằng phần mềm cài trên máy tính, hoặc để máy tự đẩy lên phần mềm online rồi xuất bảng công. Bài viết hướng dẫn từng cách và chỉ ra cách nào đỡ tốn công nhất.
category: Máy chấm công
cover: /images/blog/cach-lay-du-lieu-may-cham-cong-ra-excel.jpg
sortOrder: 88
---
Cuối tháng, việc đầu tiên của kế toán hay nhân sự là **lấy dữ liệu từ máy chấm công** để tính công, tính lương. Tùy đời máy và cách đang dùng, có 3 cách làm. Cách nào cũng ra được file Excel, nhưng công sức bỏ ra mỗi tháng rất khác nhau.

## Cách 1: Chép dữ liệu bằng USB

Hầu hết máy chấm công vân tay, khuôn mặt (ZKTeco, Ronald Jack…) đều có cổng USB.

**Các bước chung** (tên menu có thể khác một chút theo đời máy):

1. Cắm USB (định dạng FAT32, dung lượng nhỏ càng tốt) vào máy chấm công.
2. Vào **Menu → Quản lý USB (USB Manager) → Tải xuống (Download)**.
3. Chọn **Dữ liệu chấm công (Attendance Data)**, máy chép file ra USB — thường có tên dạng `1_attlog.dat` hoặc file `.txt`.
4. Muốn có tên nhân viên, tải thêm **Dữ liệu người dùng (User Data)**.
5. Mở file trên máy tính bằng Excel: chọn **Data → From Text**, tách cột bằng phím Tab.

File thô chỉ có **mã nhân viên và thời điểm chấm**, mỗi lần chấm là một dòng. Bạn phải tự ghép tên, tách giờ vào – ra, xác định ca, tính đi trễ, về sớm và tổng công bằng công thức.

**Phù hợp**: cửa hàng rất ít người, máy đời cũ không có mạng.

**Hạn chế**: phải đến tận máy; nhiều chi nhánh là nhiều lần chép; tính công thủ công dễ sai; mất USB là lộ dữ liệu nhân viên.

## Cách 2: Kéo dữ liệu bằng phần mềm cài trên máy tính

Máy chấm công thường đi kèm phần mềm cài trên máy tính Windows (ví dụ phần mềm Attendance Management của ZKTeco, Wise Eye…). Máy tính và máy chấm công cùng mạng LAN, phần mềm kết nối theo **địa chỉ IP** của máy rồi tải dữ liệu về.

**Các bước chung:**

1. Cài phần mềm, thêm máy chấm công theo IP (mặc định thường là `192.168.1.201`, cổng `4370`).
2. Bấm **Tải dữ liệu chấm công** (Download Attendance Logs).
3. Khai báo ca, gán ca cho nhân viên.
4. Vào báo cáo chấm công → **Xuất Excel**.

**Phù hợp**: một văn phòng, có máy tính bật thường xuyên.

**Hạn chế**:

- Chỉ chạy trên **một máy tính Windows**; không xem được trên điện thoại hay MacBook.
- Máy chấm công ở chi nhánh khác mạng thì phải mở port, đặt IP tĩnh — rất hay lỗi.
- Hỏng ổ cứng hoặc cài lại Windows là **mất toàn bộ dữ liệu** nếu không sao lưu.
- Ca xoay, ca qua đêm, nhiều mức tăng ca thường phải chỉnh tay.

Xem thêm: [vì sao nên chuyển phần mềm chấm công cài máy sang online](/bai-viet/chuyen-phan-mem-cham-cong-cai-may-sang-online).

## Cách 3: Máy tự đẩy dữ liệu lên phần mềm chấm công online

Máy chấm công đời mới (ZKTeco có **ADMS / Cloud Server**) có thể **tự gửi từng lượt chấm** lên máy chủ qua Internet — không cần máy tính, không cần USB, không cần IP tĩnh. Phần mềm online nhận dữ liệu, ghép với ca làm việc và tính sẵn công.

**Các bước với SBOX HRM:**

1. Trên máy chấm công, vào **Comm. → Cloud Server Setting**, nhập địa chỉ máy chủ theo hướng dẫn.
2. Thêm máy vào phần mềm theo **số serial (SN)**.
3. Nhân viên chấm công bình thường — dữ liệu lên phần mềm **ngay sau vài giây**.
4. Cuối tháng vào **Tổng hợp chấm công** → **Xuất Excel**: file đã có tên, phòng ban, giờ vào – ra theo ca, số phút đi trễ, về sớm, giờ tăng ca và tổng công.

Chi tiết cài đặt: [kết nối máy chấm công ZKTeco qua Internet](/bai-viet/ket-noi-may-cham-cong-zkteco-qua-internet).

## So sánh nhanh 3 cách

| Tiêu chí | USB | Phần mềm cài máy tính | Phần mềm online (ADMS) |
|---|---|---|---|
| Phải đến tận máy | Có | Không (cùng mạng LAN) | Không |
| Nhiều chi nhánh | Chép từng nơi | Khó, phải mở port | Dồn về một chỗ |
| Xem trên điện thoại | Không | Không | Có |
| Tính công theo ca | Tự làm bằng Excel | Có, chỉnh tay nhiều | Tự động |
| Rủi ro mất dữ liệu | Cao | Trung bình | Thấp (lưu trên máy chủ) |
| File Excel ra | Dữ liệu thô | Bảng công | Bảng công + bảng lương |

## Lỗi hay gặp khi lấy dữ liệu

- **USB không nhận**: đổi sang USB dung lượng nhỏ, định dạng FAT32; một số máy không đọc USB 3.0.
- **File mở ra bị dồn một cột**: dùng Data → From Text và chọn tách bằng Tab thay vì mở trực tiếp.
- **Giờ chấm bị lệch**: máy sai giờ hoặc sai múi giờ — đặt lại GMT+7. Xem [máy chấm công mất kết nối, sai giờ](/bai-viet/may-cham-cong-zkteco-mat-ket-noi).
- **Không có tên nhân viên**: chưa tải User Data hoặc mã trên máy không khớp danh sách nhân sự.
- **Thiếu dữ liệu ngày cũ**: máy đã xóa bản ghi khi bộ nhớ đầy — nên lấy dữ liệu đều đặn hoặc chuyển sang đẩy online.

## Kết luận

Nếu chỉ có một máy và vài nhân viên, USB là đủ. Từ khoảng 10 người hoặc 2 điểm làm việc trở lên, để máy **tự đẩy dữ liệu lên phần mềm online** sẽ tiết kiệm nhiều ngày công tổng hợp mỗi tháng và gần như không còn sai sót do làm tay. [SBOX HRM](/tinh-nang/phan-mem-cham-cong-zkteco) nhận dữ liệu trực tiếp từ máy ZKTeco, xuất bảng công và [bảng lương](/tinh-nang/phan-mem-tinh-luong) ra Excel chỉ với một lần bấm.

[Đăng ký dùng thử SBOX HRM miễn phí](/register) — không cần thẻ thanh toán, đội kỹ thuật hỗ trợ kết nối máy chấm công và cấu hình ca, lương qua Zalo 0973 024 042.

Cách 2 chỉ chạy khi máy tính và máy chấm công đã thông mạng — các bước đặt IP, kiểm tra ping và sửa lỗi không kết nối được có trong bài [cách kết nối máy chấm công với máy tính](/bai-viet/cach-ket-noi-may-cham-cong-voi-may-tinh). Muốn bỏ hẳn bước tải tay, xem [phần mềm máy chấm công online](/tinh-nang/phan-mem-quan-ly-may-cham-cong).

## Câu hỏi thường gặp

### Máy chấm công không có cổng USB thì lấy dữ liệu thế nào?
Dùng phần mềm kết nối qua mạng LAN theo địa chỉ IP của máy, hoặc cấu hình máy đẩy dữ liệu lên phần mềm online nếu máy hỗ trợ ADMS / Cloud Server.

### Lấy dữ liệu ra có làm mất dữ liệu trên máy không?
Không. Tải xuống chỉ sao chép, dữ liệu vẫn còn trên máy. Chỉ khi chọn lệnh xóa bản ghi thì dữ liệu mới mất.

### Máy chấm công cũ có dùng được phần mềm online không?
Được nếu máy hỗ trợ ADMS (thường có mục Cloud Server Setting trong menu kết nối). Máy không có ADMS vẫn có thể dùng phần mềm online bằng cách nhập dữ liệu, nhưng không tự động hoàn toàn.

### File dữ liệu máy chấm công có định dạng gì?
Thường là file văn bản `.dat` hoặc `.txt`, mỗi dòng gồm mã nhân viên, ngày giờ chấm và kiểu xác thực. Excel mở được bằng chức năng nhập dữ liệu dạng văn bản.
