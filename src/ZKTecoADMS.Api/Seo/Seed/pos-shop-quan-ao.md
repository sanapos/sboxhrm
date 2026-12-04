---
site: pos
slug: phan-mem-quan-ly-shop-quan-ao
title: Phần mềm quản lý shop quần áo: tồn kho theo size màu, mã vạch, đổi trả và bán online
metaTitle: Phần mềm quản lý shop quần áo, thời trang | SBOX POS
metaDescription: Quản lý shop quần áo, giày dép, phụ kiện: tồn kho theo từng size màu, in tem mã vạch, đổi trả hàng, tích điểm khách, bán online giao COD, chuyển hàng giữa chi nhánh.
keywords: phần mềm quản lý shop quần áo, phần mềm bán hàng shop thời trang, quản lý shop quần áo, phần mềm quản lý cửa hàng quần áo, quản lý size màu, phần mềm bán quần áo, phần mềm shop giày dép
summary: Shop quần áo khó quản lý ở chỗ một mẫu có hàng chục biến thể size và màu. Bài viết hướng dẫn tổ chức mã hàng, in tem mã vạch, xử lý đổi trả, chăm sóc khách quen và bán đa kênh mà không lệch tồn kho.
category: Quản lý cửa hàng
cover: /images/landing/pos/pos-products.jpg
sortOrder: 16
---
Một mẫu áo thun có 4 size và 5 màu đã là **20 mã hàng**. Shop có 200 mẫu là vài nghìn mã — đếm tay hay ghi sổ đều không theo kịp. Khách hỏi “áo này còn size M màu be không?” mà nhân viên phải lục kho mới trả lời được thì đã mất khách. **Phần mềm quản lý shop quần áo** giải quyết đúng bài toán đó: biết chính xác từng size, từng màu còn bao nhiêu, ở cửa hàng nào.

## 1. Tổ chức hàng hóa theo biến thể size, màu

Nguyên tắc: **một mẫu – nhiều biến thể**. Trong SBOX POS, bạn tạo mẫu “Áo thun basic” rồi khai báo thuộc tính size (S, M, L, XL) và màu; mỗi biến thể là một mã hàng riêng có tồn kho, mã vạch, giá riêng nếu cần.

| Cấp | Ví dụ | Dùng để |
|---|---|---|
| Nhóm hàng | Áo, Quần, Váy, Phụ kiện | Báo cáo theo nhóm |
| Mẫu | Áo thun basic | Ảnh, mô tả, giá chung |
| Biến thể | Áo thun basic – M – Be | Tồn kho, mã vạch, bán hàng |

Đặt tên và mã có quy luật ngay từ đầu (ví dụ `AT01-M-BE`) để nhân viên đọc là hiểu.

## 2. In tem mã vạch, bán bằng máy quét

Shop quần áo nên **dán tem mã vạch** lên từng sản phẩm. SBOX POS có trình **thiết kế tem** tự do: tên hàng, giá, size, màu, mã vạch hoặc mã QR, logo shop. Khi bán, thu ngân chỉ cần quét bằng máy quét USB, Bluetooth hoặc camera điện thoại — đúng biến thể, đúng giá, không nhầm size.

## 3. Nhập hàng và kiểm kho

- **Nhập hàng từ nhà cung cấp** theo từng biến thể, ghi giá nhập để tính lợi nhuận.
- **Kiểm kho** định kỳ bằng máy quét: quét từng món, phần mềm so với tồn trên hệ thống. Xem [kiểm kê kho cuối tháng](/bai-viet/kiem-ke-kho-cuoi-thang).
- **Cảnh báo sắp hết hàng** để nhập lại size bán chạy kịp thời.
- Báo cáo **bán chạy, bán chậm** theo mẫu và theo size để quyết định nhập thêm hay xả hàng.

Hướng dẫn chi tiết về kho và lợi nhuận: [cách quản lý kho và giá vốn cửa hàng bán lẻ](/bai-viet/cach-quan-ly-kho-va-gia-von-cua-hang-ban-le).

## 4. Đổi trả hàng không lệch kho

Thời trang là ngành **đổi size, đổi màu** nhiều nhất. Phần mềm cần:

1. Tìm lại hóa đơn cũ của khách.
2. Ghi nhận **trả hàng**, hàng trả tự cộng lại vào kho.
3. Bán món khách chọn đổi trên hóa đơn mới.
4. Lưu lịch sử đổi trả để kiểm soát, tránh nhân viên lạm dụng.

## 5. Khách quen, tích điểm, khuyến mãi

Doanh thu shop quần áo phụ thuộc nhiều vào **khách quay lại**. Lưu khách theo số điện thoại để:

- **Tích điểm** mỗi lần mua, đổi điểm lấy giảm giá.
- Phát **voucher** sinh nhật, voucher tri ân.
- Chạy **khuyến mãi tự áp**: giảm theo mẫu, theo nhóm hàng, mua 2 giảm thêm… thu ngân không phải tính tay.

Xem [tích điểm, voucher, công nợ khách hàng](/bai-viet/quan-ly-cong-no-khach-hang-tich-diem-voucher) và [cách làm chương trình khuyến mãi](/bai-viet/cach-lam-chuong-trinh-khuyen-mai-ban-hang).

## 6. Bán online, giao hàng thu hộ COD

Shop thời trang bán trên Facebook, Zalo, sàn TMĐT rất nhiều. Đơn online tạo ngay trong SBOX POS sẽ **trừ chung tồn kho** với bán tại cửa hàng, nên không bán trùng món cuối cùng. Theo dõi đơn giao và **đối soát tiền thu hộ COD**: [bán hàng online, giao hàng thu hộ COD](/bai-viet/ban-hang-online-giao-hang-thu-ho-cod).

## 7. Nhiều cửa hàng, chuyển hàng qua lại

Size M hết ở cửa hàng A nhưng còn ở cửa hàng B? Nhân viên tra tồn kho các chi nhánh rồi tạo phiếu **chuyển kho**. Báo cáo doanh thu theo từng chi nhánh để biết điểm nào hiệu quả. Xem [quản lý chuỗi cửa hàng nhiều chi nhánh](/bai-viet/quan-ly-chuoi-cua-hang-nhieu-chi-nhanh).

## 8. Nhân viên bán hàng và hoa hồng

Nhiều shop trả **hoa hồng theo doanh số**. SBOX POS ghi nhân viên bán trên từng hóa đơn và tính hoa hồng, xem báo cáo doanh thu theo nhân viên. Chấm công và tính lương nhân viên shop dùng [SBOX HRM](https://sboxhrm.com/), có sẵn trong gói.

## Thiết bị gợi ý cho shop quần áo

- Máy tính hoặc máy POS ở quầy, kèm **máy quét mã vạch**.
- **Máy in hóa đơn** 80 mm và **máy in tem** mã vạch.
- Điện thoại cài app để kiểm kho, tra tồn, bán khi đứng ngoài quầy.

Xem thêm [phần mềm bán hàng cửa hàng bán lẻ](/tinh-nang/phan-mem-ban-hang-cua-hang-ban-le) và [phần mềm quản lý kho hàng](/tinh-nang/phan-mem-quan-ly-kho-hang).

[Đăng ký dùng thử SBOX POS](/register) 30 ngày, nhập thử 5 mẫu có size màu và in tem mã vạch đầu tiên.

## Câu hỏi thường gặp

### Một mẫu nhiều size màu có phải tạo từng mã tay không?
Không. Bạn khai báo thuộc tính size, màu cho mẫu, mỗi biến thể là một mã hàng có tồn kho riêng.

### Có in tem mã vạch tự thiết kế được không?
Có. Trình thiết kế tem cho đặt tên hàng, giá, mã vạch, mã QR, logo theo khổ tem của bạn.

### Khách đổi size thì xử lý thế nào?
Tìm hóa đơn cũ, ghi nhận trả hàng để cộng lại kho, rồi bán món mới trên hóa đơn mới; mọi thao tác đều nằm trong lịch sử đổi trả.

### Shop bán cả online lẫn tại cửa hàng có bị lệch kho không?
Không, nếu đơn online cũng tạo trong SBOX POS: hai kênh dùng chung một tồn kho.
