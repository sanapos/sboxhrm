---
site: hrm
slug: phan-mem-may-cham-cong-tinh-luong
title: Phần mềm máy chấm công tính lương: từ lượt chấm đến phiếu lương không cần Excel
metaTitle: Phần mềm máy chấm công tính lương tự động
metaDescription: Phần mềm máy chấm công tính lương lấy lượt chấm từ máy vân tay, khuôn mặt, ghép ca, tính công, tăng ca rồi ra bảng lương. Quy trình, ví dụ tính và cách chọn.
keywords: phần mềm máy chấm công tính lương, phần mềm chấm công tính lương, phần mềm chấm công và tính lương, tính lương từ máy chấm công, kết nối máy chấm công với phần mềm tính lương, phần mềm tính lương từ dữ liệu chấm công
summary: Phần mềm đi kèm máy chấm công thường chỉ dừng ở bảng giờ vào ra, phần tính lương vẫn làm tay trên Excel. Bài viết giải thích dữ liệu đi từ máy chấm công đến bảng lương qua những bước nào, chỗ nào hay sai, một ví dụ tính cụ thể và tiêu chí chọn phần mềm máy chấm công tính lương trọn gói.
category: Tính lương
cover: /images/blog/phan-mem-may-cham-cong-tinh-luong.jpg
sortOrder: 112
---
Nhiều doanh nghiệp đã có máy chấm công vân tay hoặc khuôn mặt nhưng cuối tháng kế toán vẫn mất hai, ba ngày để ra bảng lương. Lý do: **phần mềm đi kèm máy chấm công chỉ xuất được giờ vào, giờ ra**, còn việc ghép ca, tính công, tăng ca, phụ cấp, bảo hiểm, thuế vẫn làm tay trên Excel. Một **phần mềm máy chấm công tính lương** nối liền hai việc này: lượt chấm từ máy đi thẳng thành bảng lương mà không qua file trung gian.

Bài viết giải thích dữ liệu đi qua những bước nào, chỗ nào hay sai khi làm thủ công, kèm một ví dụ tính cụ thể và tiêu chí chọn phần mềm.

## Từ lượt chấm đến phiếu lương: 5 bước dữ liệu đi qua

| Bước | Dữ liệu | Làm thủ công | Phần mềm chấm công tính lương |
|---|---|---|---|
| 1. Lấy dữ liệu | Lượt chấm thô: mã nhân viên, thời điểm | USB hoặc phần mềm máy tính tải về | Máy tự gửi qua Internet |
| 2. Ghép ca | Lượt chấm nào là vào ca, ra ca nào | Dò từng dòng, dễ nhầm ca đêm | Tự ghép theo lịch ca |
| 3. Tính công | Ngày công, phút trễ, về sớm, giờ tăng ca | Công thức Excel dài | Tự tính theo quy chế |
| 4. Tính lương | Lương chính, phụ cấp, tăng ca, khấu trừ | Ghép bảng công vào bảng lương | Lấy thẳng từ bảng công |
| 5. Phát phiếu lương | Chi tiết từng khoản cho nhân viên | In hoặc gửi ảnh từng người | Nhân viên xem trên app |

Chỗ tốn thời gian và hay sai nhất là **bước 2 và bước 3**: nhân viên quên chấm ra, chấm hai lần liên tiếp, làm ca qua đêm, đổi ca với đồng nghiệp… Mỗi trường hợp phải xử lý bằng tay nếu chỉ có file giờ vào ra.

## Vì sao phần mềm đi kèm máy chấm công chưa đủ để tính lương?

Phần mềm hãng tặng kèm máy (cài trên máy tính Windows) làm tốt việc tải dữ liệu và xuất báo cáo giờ vào ra. Nhưng khi đưa vào tính lương thường gặp:

- **Chỉ chạy trên một máy tính** ở văn phòng, cài đặt phức tạp, không chạy trên MacBook hay điện thoại.
- **Không có bảng lương** hoặc chỉ có bảng lương rất cơ bản, không tính BHXH, thuế TNCN, tạm ứng.
- **Không có đơn từ**: nghỉ phép, tăng ca, quên chấm phải ghi giấy rồi nhập tay.
- **Mỗi chi nhánh một cơ sở dữ liệu**, phải gom file về để tính lương chung.
- Nhân viên **không tự xem được công**, mọi thắc mắc dồn về kế toán.

Vì vậy nhiều nơi xuất Excel từ phần mềm hãng rồi dán sang một [mẫu bảng lương Excel](/bai-viet/mau-bang-luong-excel). Cách này dùng được với vài chục người, nhưng mỗi lần đổi ca, đổi quy chế là phải sửa công thức.

## Ví dụ: tính lương một nhân viên từ dữ liệu máy chấm công

Giả sử quy chế của cửa hàng:

- Lương chính **8.000.000 đ/tháng**, ngày công chuẩn **26 ngày**, ca 8 giờ.
- Phụ cấp ăn trưa **30.000 đ/ngày công**.
- Tăng ca ngày thường hệ số **150%**, chỉ tính theo đơn tăng ca đã duyệt.

Trong tháng, máy chấm công ghi nhận nhân viên A đi làm **24 ngày**, có đơn tăng ca đã duyệt **6 giờ** ngày thường.

| Khoản | Cách tính | Thành tiền |
|---|---|---|
| Lương theo ngày công | 8.000.000 ÷ 26 × 24 | 7.384.615 đ |
| Tăng ca | 8.000.000 ÷ 26 ÷ 8 × 150% × 6 giờ | 346.154 đ |
| Phụ cấp ăn trưa | 30.000 × 24 | 720.000 đ |
| **Tổng thu nhập** |  | **8.450.769 đ** |

Sau đó mới trừ BHXH phần người lao động, thuế TNCN nếu có, tạm ứng trong tháng. Nghe đơn giản với một người, nhưng nhân với 50 người, mỗi người một mức lương, một số ngày công, một số giờ tăng ca, thì một ô công thức sai là cả bảng sai. Công thức chi tiết từng trường hợp có trong bài [cách tính lương theo ngày công](/bai-viet/cach-tinh-luong-theo-ngay-cong) và [cách tính lương tăng ca](/bai-viet/cach-tinh-luong-tang-ca).

Với phần mềm máy chấm công tính lương, các con số 24 ngày công, 6 giờ tăng ca được **lấy thẳng từ lượt chấm và đơn đã duyệt**, không ai phải gõ lại.

## Tiêu chí chọn phần mềm máy chấm công tính lương

### 1. Kết nối trực tiếp với máy chấm công đang có
Ưu tiên phần mềm nhận dữ liệu từ máy qua Internet (máy ZKTeco có **ADMS**), không phải chép USB hay để máy tính bật. Hỏi rõ dòng máy của bạn có kết nối được không trước khi mua.

### 2. Ghép ca linh hoạt
Phải xử lý được ca cố định, ca xoay, ca gãy, ca qua đêm, nhân viên làm theo giờ. Ca qua đêm là phép thử tốt: lượt chấm ra lúc 2 giờ sáng phải được tính cho ca ngày hôm trước.

### 3. Tính đủ các khoản lương
Lương tháng theo ngày công, lương giờ, lương ca, tăng ca theo hệ số, ngày lễ, phụ cấp, thưởng phạt, tạm ứng, BHXH, thuế TNCN. Các tỷ lệ phải chỉnh được khi luật thay đổi.

### 4. Có đơn từ trên điện thoại
Nhân viên gửi đơn nghỉ phép, tăng ca, bổ sung công khi quên chấm; quản lý duyệt trên app; kết quả tự đi vào bảng công. Đây là phần giúp giảm nhiều nhất thời gian chốt công.

### 5. Nhiều chi nhánh trên một tài khoản
Máy chấm công ở các chi nhánh về chung một bảng công, tính lương một lần cho cả chuỗi. Các cách gom dữ liệu chi nhánh xem trong bài [4 cách lấy dữ liệu máy chấm công nhiều chi nhánh](/bai-viet/cach-lay-du-lieu-may-cham-cong-nhieu-chi-nhanh).

### 6. Phiếu lương cho nhân viên và xuất Excel cho kế toán
Nhân viên xem phiếu lương chi tiết trên app; kế toán xuất Excel gửi ngân hàng, lưu chứng từ.

Danh sách tiêu chí đầy đủ hơn cho phần chấm công: [8 tiêu chí chọn phần mềm chấm công](/bai-viet/tieu-chi-chon-phan-mem-cham-cong).

## SBOX HRM: phần mềm chấm công tính lương trọn gói

[SBOX HRM](/) gộp chấm công và tính lương trong một hệ thống chạy trên điện thoại, MacBook và trình duyệt:

- **Nhận dữ liệu từ máy chấm công ZKTeco qua ADMS**, không cần máy tính, không cần IP tĩnh; nhân viên ngoài văn phòng [chấm công bằng điện thoại](/tinh-nang/cham-cong-khuon-mat-dien-thoai).
- **Ghép ca tự động** theo [lịch xếp ca](/tinh-nang/quan-ly-ca-lam-viec), tính đi trễ, về sớm, giờ tăng ca.
- **Bảng lương tự động**: lương theo ngày công, giờ, ca hoặc sản phẩm; tăng ca, ngày lễ, phụ cấp, thưởng phạt, tạm ứng, BHXH, thuế TNCN. Chi tiết ở trang [phần mềm tính lương](/tinh-nang/phan-mem-tinh-luong).
- **Đơn từ trên app**: [nghỉ phép, tăng ca, bổ sung công](/tinh-nang/quan-ly-nghi-phep-tang-ca) duyệt xong tự vào bảng công.
- **Phiếu lương trên điện thoại**, xuất Excel bảng công, bảng lương.

Quy trình chốt lương hằng tháng rút còn: kiểm tra bảng công, xử lý vài trường hợp còn thiếu, tạo bảng lương, duyệt và gửi phiếu lương.

Chưa có máy chấm công hoặc máy cũ không kết nối Internet được? SBOX [cung cấp và lắp đặt máy chấm công](/lap-dat-may-cham-cong) có sẵn ADMS, tặng phần mềm SBOX HRM khi mua máy. Bạn cũng có thể [đăng ký dùng thử miễn phí](/register), kỹ thuật hỗ trợ kết nối máy và cấu hình ca, lương qua Zalo 0973 024 042.

Bảng lương chỉ đúng khi dữ liệu từ máy về đủ và đúng người. Cách SBOX HRM kết nối, theo dõi trạng thái và đồng bộ người dùng trên từng máy được mô tả ở trang [phần mềm máy chấm công](/tinh-nang/phan-mem-quan-ly-may-cham-cong); nếu vẫn dùng phần mềm cài máy tính, xem [cách kết nối máy chấm công với máy tính](/bai-viet/cach-ket-noi-may-cham-cong-voi-may-tinh).

## Câu hỏi thường gặp

### Phần mềm máy chấm công có tính lương được không?
Phần mềm đi kèm máy thường chỉ xuất giờ vào ra và báo cáo công cơ bản. Muốn tính lương đầy đủ (tăng ca, phụ cấp, BHXH, thuế TNCN) cần phần mềm chấm công tính lương như SBOX HRM, nhận dữ liệu trực tiếp từ máy chấm công.

### Đang dùng máy chấm công cũ có dùng được phần mềm tính lương online không?
Được nếu máy hỗ trợ ADMS hoặc Cài đặt máy chủ đám mây; kiểm tra trong menu Kết nối của máy. Máy không hỗ trợ có thể thay dần bằng máy mới, hoặc cho nhân viên chấm công bằng điện thoại trong thời gian chuyển đổi.

### Nhân viên quên chấm công thì phần mềm tính lương thế nào?
Lượt thiếu được đánh dấu trên bảng công. Nhân viên gửi đơn bổ sung công trên app, quản lý duyệt, phần mềm cập nhật lại công trước khi tạo bảng lương.

### Phần mềm có tính được lương cho nhân viên làm ca qua đêm không?
Có. Ca qua đêm được khai báo trong lịch ca; lượt chấm ra sau nửa đêm được ghép vào ca bắt đầu từ hôm trước nên ngày công và giờ làm không bị tách đôi.

### Có xuất bảng lương ra Excel để gửi ngân hàng không?
Có. Bảng công, bảng lương xuất được Excel để kế toán lưu chứng từ hoặc chuyển khoản lương qua ngân hàng.
