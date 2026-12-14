# Màn hình phụ khách (chiếu 2 màn hình) — phân tích 13/12/2026

Nhánh `fix/customer-display-audit` (worktree `E:\gtmp\wt-cdisplay`, tạo từ `e53ff333`). **Chưa sửa code, chưa commit.**
Ảnh: `docs/phan-tich/man-phu-khach/` (bản PNG đủ 24 ảnh ở `E:\gtmp\cd_shots`).
Không lặp lại TB9 trong `t2-audit-20261213.md` (nhánh `fix/t2-audit`): link màn khách khóa theo cửa hàng → nhiều quầy hiện lẫn đơn.
Ở đây chỉ ghi thêm những gì TB9 chưa nói.

## Cách thử

- Sunmi T2 `VB54229F21234` đang cắm adb nhưng bản Android 12 port **chỉ có một màn hình** (`dumpsys display` chỉ
  có `local:0` 1920×1080), như ghi chú trong t2-audit. Màn phụ Android giả lập («Mô phỏng màn hình phụ») cũng không dùng được:
  `CustomerDisplayHost.isSecondaryDisplay` bỏ mọi màn tên có «overlay».
- Vì vậy ảnh được **dựng bằng chính màn `PosCustomerDisplayScreen` (flutter_client)** trong widget test
  (`flutter_client/test/cd_shots/customer_display_shots_test.dart`, file tạm, không phải test CI), với dữ liệu tạo
  **đúng như `pos_sell_screen._publishCustomerDisplay` đẩy sang**. Ba cỡ: 1024×600 (màn 7–10″), 1920×1080 (T2 15,6″ /
  TV), dọc 800×1280.
- Môi trường test không tải ảnh mạng. Ô QR trong ảnh 5 được ghép bằng ảnh thật do img.vietqr.io trả về
  (tài khoản giả 970422-0123456789, số tiền 200.000 như kịch bản).
- Không chụp được: T1 DSKernel, Presentation native (flutter_pos), web mở cửa sổ màn 2. Phần này chỉ đọc mã.

## 1. Kiến trúc hiện tại

| App / máy | Cách mở màn phụ | Vẽ bằng | Nhận dữ liệu |
|---|---|---|---|
| `flutter_client` (POS Android 7+: T2, D2, máy có màn phụ) | `Presentation` trên display phụ + FlutterEngine thứ 2 (`CustomerDisplayHost.kt`) | `PosCustomerDisplayScreen` (Flutter) | EventChannel từ máy chính + đọc lại SharedPreferences 2,5 giây/lần |
| `flutter_client` web | Cửa sổ popup trên màn 2 (Window Management API) | như trên | BroadcastChannel + localStorage |
| Mọi máy khác (TV, máy tính bảng) | Link `/customer-display?v=MÃ` không cần đăng nhập | như trên | Hỏi API `public-state` 1,5 giây/lần (đứng yên 30 giây → 3 giây) |
| `flutter_pos` (Android 6: T1, D1) — «Sunmi T1» | DSKernel (`SunmiDsCustomerDisplay.kt`) | Ảnh JPEG vẽ bằng Canvas, gửi qua DSKernel | `setLocal` / `publish` qua MethodChannel |
| `flutter_pos` — Presentation native | `Presentation` + TextView nền tối (`CustomerDisplayHost.kt`) | View Android | như trên |
| `flutter_pos` — «Android Flutter» | như flutter_client | `PosCustomerDisplayScreen` bản sao | như trên |

**Dữ liệu đẩy sang** (`CustomerDisplayState`): `mode` (idle / active), `tableLabel`, `areaName`, `orderNo`, `guestCount`,
`lines` (tên, SL, đơn giá, thành tiền, ĐVT, ghi chú), `subtotal`, `discount`, `total`, `promoItems`, `paymentQrUrl`
(ảnh img.vietqr.io), `paymentStatus` (waiting / confirmed), `paymentConfirmedMessage`.

**Không có**: VAT, phụ phí, phí giao, khuyến mãi dòng, số tiền của mã QR, phương thức thanh toán, tiền khách đưa / tiền thối,
trạng thái «đã thanh toán» cho tiền mặt, mã máy gửi.

**Thiết lập** lưu theo **cửa hàng** (`sell-settings.extraJson.customerDisplay`): bật/tắt, loại màn (T1 / Android Flutter /
Window), media chờ, thời gian đổi ảnh, tiếng video, tự mở, mã xem. Mọi máy của cửa hàng dùng chung.

## 2. Luồng trạng thái màn khách

```mermaid
stateDiagram-v2
  [*] --> Cho: vào bán hàng (tự mở chỉ khi bật «Tự mở»)
  Cho --> MoBan: gắn bàn (sơ đồ ẩn)
  Cho --> CoDon: thêm món bán lẻ
  MoBan --> CoDon: thêm món
  CoDon --> CoDon: đổi giỏ (đẩy sau 180 ms)
  CoDon --> Cho: quay về sơ đồ bàn / xóa giỏ
  CoDon --> QR: vào bước thanh toán + chọn CK / VietQR / Tingee / loa MoMo
  QR --> CoDon: đổi sang tiền mặt / quay lại
  QR --> DaNhan: SignalR «tingeePaymentConfirmed» (mọi máy của cửa hàng)
  DaNhan --> QR: 50 ms sau POS đẩy lại «waiting» (lỗi C1)
  QR --> Cho: chốt đơn xong, giỏ rỗng → idle sau 180 ms
  CoDon --> Cho: thanh toán tiền mặt xong (không có màn cảm ơn)
```

| # | Trạng thái | POS đang ở đâu | Màn khách hiện (Flutter) | Ảnh |
|---|---|---|---|---|
| 1 | Chờ khách | Giỏ trống, không gắn bàn; hoặc đang xem sơ đồ bàn | Trình chiếu toàn màn: video → ảnh tải lên → tối đa 24 ảnh hàng hóa kèm giá. Không có media → khung chào logo **SBOX** + tên chi nhánh | `1024x600_1-cho-khach` |
| 2 | Mở bàn | Gắn bàn, chưa có món | Media trái, hóa đơn phải: «Chưa có món», Tạm tính 0 đ, TỔNG 0 đ, «Cảm ơn quý khách» | `1024x600_2-mo-ban` |
| 3 | Có đơn | Mỗi lần đổi giỏ | Danh sách món, Tạm tính, Giảm giá, TỔNG CỘNG | `1024x600_3-co-don-vat`, `1024x600_4-nhieu-mon` |
| 4 | Thanh toán tiền mặt | Bước thanh toán | **Không đổi gì** — màn khách không biết đang thanh toán, không có tiền khách đưa / thối | — |
| 5 | Có mã QR | Chọn dòng CK / VietQR / Tingee / loa MoMo | Vùng media thành «Quét mã để chuyển khoản» + **tổng cả đơn** + ảnh QR; khung hóa đơn thêm «Quét mã QR trên màn hình…» | `1920x1080_5-qr-chia-2-lan` |
| 6 | Báo QR thành công | Tingee / loa MoMo báo tiền | Nền xanh ✓ + **nguyên câu đọc loa của thu ngân** + «Cảm ơn quý khách». Thực tế bị ghi đè sau ~50 ms (C1) | `1024x600_6-qr-xac-nhan` |
| 7 | Lời cảm ơn | — | Không có trạng thái riêng; «Cảm ơn quý khách» nằm cố định ở chân hóa đơn từ lúc mở bàn | — |
| 8 | Về chờ | Chốt đơn xong | Về trình chiếu sau 180 ms | — |

Ba renderer của flutter_pos khác nhau: DSKernel (T1) vẽ hóa đơn tối đa 8 món + «+N món nữa», QR 1/3 màn, **bỏ qua
`paymentStatus`**; Presentation native nền tối chỉ có danh sách chữ + tổng + QR 220 dp, **cũng bỏ qua `paymentStatus`**.

## 3. Đối chiếu màn chính ↔ màn khách

| Điểm | Màn chính (thu ngân) | Màn khách | Kết luận |
|---|---|---|---|
| Nguồn mã QR | `PosVietQrPaymentPanel` sinh chuỗi VietQR (EMV) **tại máy** (`emvPayload` + `posQrSvg`) — chạy cả khi mất mạng và trên web | Tải ảnh `img.vietqr.io` mỗi lần | Lệch: mất mạng / mạng chậm thì màn khách trắng, màn chính vẫn có |
| Trình duyệt / TV qua link | — | img.vietqr.io chuyển trình duyệt sang **SVG** (kiểm 13/12 bằng curl: UA Chrome → `…compact2.svg`, `image/svg+xml`; UA Dart / okhttp → PNG). Flutter web không giải mã SVG bằng `CachedNetworkImage` | **Link Window không bao giờ hiện QR** (C5) |
| Số tiền trên QR | `qr.amount` = số của dòng CK (hoặc phần còn phải trả) | Chữ to = `total` cả đơn; QR đòi đúng số dòng CK | Lệch khi trả nhiều lần (C2) |
| Đổi tài khoản nhận | Dropdown trong panel | Đổi theo `pay.sourceKey`; TK không gắn nguồn thanh toán nào → màn khách giữ TK cũ | Lệch hiếm (TB10) |
| Tắt «Hiện VietQR khi thanh toán» | Ẩn QR | Vẫn hiện QR | Có thể chủ ý; nên ghi rõ trong thiết lập |
| Thu gọn QR màn chính | Ẩn khung QR | Giữ QR | Đúng |
| Quay lại / đổi sang tiền mặt | — | QR tắt sau 180 ms | Đúng |
| Gõ số tiền dòng CK | QR đổi theo | Mỗi phím (sau 180 ms) đẩy một QR mới, mỗi QR một lần tải ảnh | Khách có thể quét QR số dở (TB6) |
| Hết hạn QR | Không có | Không có | VietQR tĩnh nên không hết hạn; nhưng link xem từ xa giữ QR cũ mãi khi POS tắt (TB9b) |
| Báo nhận tiền | Âm thanh + toast + tự chốt + in (Tingee / loa tự xác nhận) | Bị ghi đè ngay (C1); CK thủ công / tiền mặt: không báo gì | Lệch |
| Tiền mặt | Có «Khách đưa», «Tiền thối» | Không có | Thiếu (TB2) |

## 4. Lỗi theo mức

Ký hiệu: ✅ đã sửa · ◐ sửa một phần · ⏳ chưa sửa (cập nhật 13/12, nhánh `fix/customer-display-audit`, **chưa commit**). Số dòng theo `e53ff333`. Chi tiết phần đã làm ở mục 7.

### Cao

**C1 ✅ Màn khách không giữ được thông báo «đã nhận chuyển khoản».**
`PosPaymentGatewayListener._onFloor` (`flutter_client/lib/utils/pos_payment_gateway_listener.dart:47`) đẩy
`publishPaymentConfirmed` (xóa QR, `paymentStatus=confirmed`), rồi gọi callback của màn bán. `_onTingeePaymentConfirmed` /
`_completeTingeePaidOrder` (`pos_sell_screen.dart` 1510-1590) gọi `_scheduleCustomerDisplayPublish(delayMs: 50)`;
`_publishCustomerDisplay` dựng lại state từ giỏ, `_customerDisplayPaymentStatus()` (3690) vẫn trả `'waiting'` và
`_customerDisplayPaymentQrUrl()` vẫn trả QR vì dòng Tingee còn trong giỏ → **50 ms sau QR hiện lại**, rồi `_checkout` xong thì
về màn chờ. Khách thấy QR nháy lại rồi mất, không có xác nhận → dễ chuyển lần hai. Link xem từ xa (hỏi 1,5 giây/lần) gần như
không bao giờ bắt được trạng thái «confirmed». Đường hỏi intent định kỳ (`announce: true`) thì không đẩy «confirmed» lần nào.
flutter_pos giống hệt.

**C2 ✅ Trả nhiều lần: số tiền to trên màn khách khác số tiền trong QR.** Ảnh `1920x1080_5-qr-chia-2-lan`: tiêu đề
«349.920 đ», QR đòi «200.000 VND». `_buildQrPanel` in `s.total`; state không có số tiền QR. Cũng sai khi đơn đã trừ cọc
(`_dueAmount`) hoặc thu kèm nợ cũ. T1 DSKernel in `formatMoney(total)` dưới chữ «VietQR» — cùng lỗi.

**C3 ✅ Màn khách hiện câu dành cho thu ngân, với dấu ✓ xanh.** Listener đẩy nguyên `message` của sự kiện (là câu đọc loa ở
`PosPaymentGatewayService.cs` 700-720) vào màn khách, không xét loại. Hệ quả (ảnh `1024x600_7-ck-thieu-van-xanh`):
«Chuyển khoản thiếu. Nhận 300000 đồng, cần 349920 đồng» hiện trên nền xanh ✓ «Cảm ơn quý khách»; các câu «…chưa khớp đơn
nào. Thu ngân kiểm tra rồi bấm thanh toán», «Loa tự khớp theo số tiền — thu ngân rà lại» cũng ra màn khách. Số tiền không
định dạng (300000).

**C4 ✅ Tiền của quầy khác hiện lên màn khách của quầy này.** Sự kiện `tingeePaymentConfirmed` gửi cho **mọi máy của cửa hàng**
(`PosFloorRealtimeHelper.Notify(hub, StoreId, …)`), listener không lọc theo đơn / máy:
- Quầy đang chờ khách: màn khách chuyển sang «Thanh toán · 0 đ» + panel xanh «Đã nhận chuyển khoản 120000 đồng…» và **kẹt ở đó**
  tới khi thu ngân thao tác (ảnh `1024x600_8-may-dang-cho-nhan-tin-quay-khac`).
- Quầy đang hiện QR cho khách khác: QR bị xóa, hiện «đã nhận» của người khác — khách tưởng mình đã trả xong.
- Loa MoMo báo **mọi** giao dịch vào tài khoản (kể cả không liên quan đơn) nên xảy ra thường xuyên.

**C5 ✅ Màn khách mở bằng link (TV / máy tính bảng / «Window») không hiện được QR** — img.vietqr.io trả SVG cho trình duyệt
(xem mục 3). Khách thấy ô QR trắng hoặc biểu tượng xám. Mở rộng TB9 (t2-audit): mọi máy của cửa hàng — kể cả máy order cầm tay
(V2s) và máy không có màn phụ nhưng bật «màn hình phụ» — đều `PUT` lên cùng một mã xem, máy nào đổi giỏ sau cùng thì TV hiện
đơn của máy đó.

### Trung bình

**TB1 ✅ Các dòng tiền trên màn khách không cộng ra tổng** (ảnh `1024x600_3-co-don-vat`):
- `subtotal` = tổng giá gốc (`lineGross`), nhưng từng dòng in thành tiền **sau** khuyến mãi dòng: «SL 2 × 55.000 đ … 99.000 đ».
- «Giảm giá» chỉ gồm giảm đơn + voucher + điểm, thiếu khuyến mãi / chiết khấu dòng.
- Không có dòng VAT, phụ phí, phí giao — `total` là `_grandTotal` đã gồm các khoản này.
- Ví dụ: 355.000 − 20.000 = 335.000 nhưng TỔNG CỘNG 349.920 đ. Khách thắc mắc ngay tại quầy.

**TB2 ✅ Không có màn «thanh toán xong / tiền thối / cảm ơn».** Thanh toán tiền mặt hoặc CK thu ngân tự bấm: chốt đơn xong giỏ
rỗng, 180 ms sau màn khách về trình chiếu. Khách không thấy số tiền đã trả, tiền thối, mã hóa đơn.

**TB3 ✅ Nhãn bàn lặp khu: «Tầng 1 · Tầng 1 · Bàn 05»** (mọi ảnh có bàn). `tableLabel` đã là `formatPosTableLabel(khu, bàn)`
(`pos_sell_screen.dart` ~3470), màn khách lại ghép `areaName` vào trước (`_buildBillPane`). Trên 1024×600 dòng này còn bị
cắt «4 kh…».

**TB4 ✅ Đơn dài không cuộn tới món vừa thêm** (ảnh `1024x600_4-nhieu-mon`): màn 1024×600 thấy khoảng 6 món, món mới nằm khuất
bên dưới; không có số món; ghi chú / topping (`note`) không hiện ở bản Flutter (T1 DSKernel có hiện).

**TB5 ✅ QR màn khách phụ thuộc mạng và máy chủ ngoài.** Cả 3 renderer tải ảnh img.vietqr.io; mất mạng / chậm thì ô trắng
(Flutter: chỉ biểu tượng xám, không báo lỗi), trong khi bán offline vẫn chọn được CK. Lộ STK + số tiền + nội dung cho bên thứ
ba mỗi lần thanh toán.

**TB6 ✅ Gõ số tiền dòng CK đẩy QR từng phím** (`_onPaymentLineAmountChanged` → `_notifyPaymentUi` → đẩy sau 180 ms): QR
«2.000 đ», «20.000 đ»… lần lượt hiện; mỗi lần T1 DSKernel phải vẽ lại ảnh và gửi qua DSKernel, mỗi lần `PUT` lên API.

**TB7 ✅ flutter_pos (T1 / Presentation native) không bao giờ báo thanh toán thành công**: `contentKey` và `applyJson` bỏ qua
`paymentStatus` / `paymentConfirmedMessage`; state «confirmed» (đã xóa QR) chỉ vẽ lại hóa đơn không QR. Presentation native
chỉ có danh sách chữ + tổng (không tạm tính / giảm giá).

**TB8 ✅ Thiết lập «Loại màn hình phụ» áp cho cả cửa hàng nhưng mỗi app hiểu một kiểu.** flutter_client **bỏ qua** loại
(luôn Presentation Flutter), trong khi mặc định là «Sunmi T1 (ảnh welcome + bill)» — người dùng T2/D2 thấy chữ T1, chọn
«Window» cũng không tắt màn local. Cửa hàng có cả T1 và T2 không chọn riêng từng máy được.

**TB9b ✅ Link xem từ xa giữ trạng thái cũ mãi.** `PosCustomerDisplayStateStore` không có hạn; POS tắt / treo / mất mạng giữa
lúc chờ CK → TV vẫn hiện QR cũ (cả sau khi khởi động lại API vì có ghi file) — khách đến sau có thể quét nhầm.

**TB10 ✅ Đổi tài khoản nhận trong dropdown màn chính có thể không sang màn khách** (`_onTransferQrAccountChanged` 3613: TK
không gắn nguồn thanh toán nào → `return` không đẩy).

### Thấp

- **L1 ✅** «Cảm ơn quý khách» luôn ở chân hóa đơn từ lúc mở bàn 0 đ — lời cảm ơn mất ý nghĩa, chiếm chỗ của dòng tiền.
- **L2 ✅** Có đơn mà không cấu hình media: 62 % màn là logo **SBOX** (không phải logo cửa hàng), hóa đơn chỉ 38 %; chữ hóa
  đơn trên 1024×600 cỡ 13–16 px.
- **L3 ✅** Màn phụ chỉ tự mở khi bật «Tự mở khi vào bán hàng» (mặc định tắt). Rời màn bán hàng / đăng xuất không gọi
  `closeSecondary` hay đẩy màn chờ → màn khách giữ hóa đơn cuối. Bản web: `_popup` không bao giờ được gán nên
  `closeSecondary` không đóng được cửa sổ.
- **L4 ✅** `tr()` chạy cả trên tên món, tên cửa hàng, chuỗi tiền (`SboxAppVariant.rebrand`) — tốn tra cứu và có thể đổi chữ
  «SBOX…» trong tên món.
- **L5 ✅** flutter_pos sinh mã xem từ thời gian (8 ký tự, đoán được), flutter_client dùng `Random.secure` 10 ký tự. Link
  công khai lộ hóa đơn + số tài khoản.
- **L6 ✅** Engine Flutter thứ 2 chạy `main()` đầy đủ (không có entrypoint riêng cho màn khách) — tốn RAM trên máy yếu (chưa đo).
- **L7 ✅** Bỏ mọi display tên «overlay / virtual» → không thử được bằng màn phụ giả lập của Android; nên cho phép ở bản QA.

### Xoay màn / độ phân giải / máy không có màn phụ

- Flutter: co theo cạnh ngắn (×0,8 – ×2,0); 1024×600, 1920×1080 và dọc 800×1280 không tràn (đã dựng ảnh, không có lỗi vẽ).
  Màn dọc: dải media / QR chiếm 42 % phía trên, QR chỉ ~260 px trên 800 px ngang (ảnh `doc-800x1280_5-qr-chia-2-lan`).
- Máy một màn (V2s, T2 port): không mở Activity lên màn chính (đúng). Nhưng vẫn đẩy state lên API nếu cửa hàng bật màn phụ
  (góp phần vào C5 / TB9).
- Presentation native (flutter_pos): bố cục dp cố định, QR 220 dp đặt dưới cùng sau danh sách — màn 600 px cao, đơn dài có thể
  đẩy QR sát mép (chưa thử máy).
- T1 DSKernel: vẽ ảnh kích thước cố định, tối đa 8 món.

## 5. Đề xuất giao diện cho từng trạng thái

Nguyên tắc chung: màn khách chỉ hiện **những gì khách cần**, chữ to, mọi con số cộng được; thông báo cho thu ngân không bao giờ
lên màn khách. Màu theo giao diện POS trắng + cyan Xanh SM (#28BDBF / chữ #147A7C) để đồng bộ với màn chính.

| Trạng thái | Đề xuất |
|---|---|
| Chờ khách | Trình chiếu toàn màn như hiện tại; khi không có media dùng **logo + màu của cửa hàng** (lấy từ thiết lập cửa hàng), dải dưới mờ: tên quán, giờ mở cửa / Wi-Fi / hotline (tùy chọn). Không hiện logo SBOX |
| Mở bàn | Màn chào riêng: «Chào mừng quý khách · Bàn 05 · Tầng 1 · 4 khách», giờ vào; không hiện bảng 0 đ. Media vẫn chạy |
| Có đơn | Hóa đơn chiếm ≥ 45 % (1024×600: 50 %); món mới tự cuộn tới và tô nền 1 giây; dòng món: tên, ghi chú / topping chữ nhỏ, «2 × 49.500» (giá sau KM, giá gốc gạch ngang); chân: **Tạm tính → Khuyến mãi → Giảm giá → Phụ phí → VAT → TỔNG** (cộng được), số món |
| Thanh toán tiền mặt | Khung «Cần thanh toán 349.920 đ»; khi thu ngân nhập: «Khách đưa 500.000 đ · Tiền thối 150.080 đ» |
| Mã QR | QR **sinh tại máy** (dùng lại `emvPayload` + `posQrSvg` của màn chính; T1 nhận ảnh QR do Dart vẽ) — chạy offline, chạy trên trình duyệt; QR ≥ 60 % cạnh ngắn vùng QR. Số tiền to = **đúng số của QR**; nếu trả nhiều lần ghi «Tổng đơn 349.920 · Đã trả tiền mặt 149.920 · Chuyển khoản 200.000». Ngân hàng, chủ TK, STK, nội dung CK. Dòng trạng thái: «Đang chờ ngân hàng xác nhận…» (Tingee / loa) hoặc «Thu ngân xác nhận khi nhận được tiền» (CK thường). Chỉ đẩy QR khi thu ngân **ngừng gõ** số tiền (≥ 600 ms) |
| Đã nhận tiền | Toàn màn xanh ✓ «Thanh toán thành công» + số tiền đã nhận (định dạng) + mã hóa đơn + phương thức; giữ 5–8 giây (thiết lập), không bị lần đẩy sau ghi đè |
| Chuyển khoản thiếu | Màn cam «Đã nhận 300.000 đ — còn thiếu 49.920 đ» + QR mới cho phần thiếu (không dùng dấu ✓ xanh) |
| Lời cảm ơn | Sau màn thành công: «Cảm ơn quý khách — hẹn gặp lại!» + logo cửa hàng (+ QR đánh giá / Zalo OA tùy chọn) 3–5 giây, rồi về chờ. Bỏ dòng «Cảm ơn» cố định ở chân hóa đơn |
| Mất kết nối (link) | Quá 10 giây không có dữ liệu mới: che QR cũ, hiện «Đang kết nối lại máy thu ngân…» |

## 6. Hướng sửa kỹ thuật (để ước lượng)

1. **Mở rộng state** (cả hai app + 3 renderer): `phase` (idle / table / order / checkout / qr / paid / underpaid / thanks),
   `qrAmount`, `qrPayload` (chuỗi EMV), `bankName`, `accountName`, `accountNo`, `transferNote`, `lineDiscount`, `vatAmount`,
   `feesAmount`, `paidAmount`, `changeAmount`, `externalOrderId`, `deviceId`. Giữ trường cũ để màn khách bản cũ vẫn chạy.
2. **Chốt trạng thái thành công trong POS**, không ở màn khách: khi tiền về đúng đơn → giữ `phase=paid` N giây, mọi lần đẩy
   khác bị bỏ qua tới khi hết giờ hoặc giỏ mới có món (sửa C1, TB2).
3. **Listener chỉ báo màn khách khi sự kiện khớp đơn đang hiện** (`externalOrderId` / `orderId` của tab đang thanh toán), phân
   loại thiếu / đủ theo trạng thái intent, câu hiển thị do app tự dựng (sửa C3, C4).
4. **QR tại máy** cho cả 3 renderer + link web (sửa C5, TB5); T1 DSKernel nhận ảnh QR do Dart vẽ hoặc ZXing.
5. **Tiền**: gửi `qrAmount`, các khoản VAT / phụ phí / khuyến mãi dòng; màn khách in đủ dòng (sửa C2, TB1).
6. Nhãn bàn: chỉ dùng `tableLabel` (sửa TB3); tự cuộn + ghi chú (TB4); debounce QR khi gõ (TB6); flutter_pos native đọc
   `phase` (TB7).
7. **Mã xem theo máy** (hoặc theo quầy) thay vì theo cửa hàng + máy không có màn phụ không đẩy; state hết hạn sau ~2 phút
   không cập nhật (TB9 / TB9b, C5 phần 2). Phần này cần đổi API (`PosCustomerDisplayStateStore`).
8. Thiết lập loại màn theo máy (lưu cục bộ, mặc định theo phần cứng) thay vì theo cửa hàng (TB8).
9. Kiểm thử: widget test dựng ảnh 3 cỡ cho mọi `phase` (giữ file `test/cd_shots` làm test thật), test đơn vị cho bộ lọc sự kiện
   và khóa `paid`; thử máy trên T1 / D2 có màn phụ thật (T2 port hiện chỉ một màn).

## 7. Đã làm lại (13/12/2026, nhánh `fix/customer-display-audit`, chưa commit)

Nguyên tắc: **máy thu ngân quyết định giai đoạn** (`phase`: idle / table / order / checkout / qr / paid / underpaid), màn
khách (Flutter, T1 DSKernel, Presentation gọn, link xem từ xa) **chỉ vẽ**. Trường cũ vẫn gửi, màn khách bản mới đọc được POS
bản cũ (suy ra `phase` từ `mode` / `paymentQrUrl` / `paymentStatus`).

**POS (cả `flutter_client` và `flutter_pos`, `_publishCustomerDisplay`)**
- Gửi đủ các dòng tiền cộng được: tạm tính (giá gốc) → khuyến mãi dòng → giảm giá → phụ phí / phí giao → VAT → tổng; giá gốc
  gạch ngang khi có khuyến mãi dòng; `dueAmount` (sau cọc), `payments` (các khoản đã nhập), `changeAmount`.
- QR: `qrAmount` = đúng số của mã, `qrPayload` = chuỗi VietQR sinh tại máy (`PosVietQrHelper.emvPayload`; TK lưu mã
  ngân hàng dạng chữ «MB», «VCB»… được đổi ra BIN — xem mục 8); ngân hàng, chủ TK, STK, nội dung; nhà cung cấp
  (tingee / momo → «Đang chờ ngân hàng xác nhận…», CK thường → «báo thu ngân để xác nhận»). Gõ số tiền CK: chờ 600 ms mới đẩy.
- Thành công: chụp lại hóa đơn trước khi xóa giỏ, giữ `paid` theo thiết lập «Giữ màn Thanh toán thành công» (3–20 giây, mặc
  định 8) — ~60 % «Thanh toán thành công» + số tiền + mã hóa đơn + các khoản trả, còn lại «Cảm ơn quý khách», rồi về màn chờ;
  lần đẩy khác trong lúc giữ bị bỏ qua trừ khi có đơn mới.
- Chuyển khoản thiếu: màn cam «Cần chuyển / Đã nhận / Còn thiếu» chỉ cho tab đang thanh toán.
- `PosPaymentGatewayListener` **không** đẩy màn khách nữa (sự kiện gửi tới mọi máy) — sửa C3, C4.
- Rời màn bán → đẩy màn chờ. Đổi TK nhận trong dropdown → đẩy QR mới (TB10).

**Màn khách Flutter** (`pos_customer_display_screen.dart`, cả hai app): bố cục theo giai đoạn, ngang chia «khung chính | hóa
đơn», dọc trên / dưới; co theo cạnh ngắn; món mới tự cuộn tới + tô nền; ghi chú món; huy hiệu số món; logo cửa hàng (thiết lập
mới «Logo cửa hàng», không có → chữ cái đầu tên cửa hàng); link xem từ xa che dữ liệu cũ khi POS không gửi quá 150 giây hoặc lỗi
liên tục 20 giây.

**T1 DSKernel + Presentation gọn** (`flutter_pos/android/.../CustomerDisplayCanvas.kt` mới): một bộ vẽ chung, cùng bố cục với
bản Flutter, nền trắng + xanh #147A7C; QR nhận ảnh PNG do Dart vẽ từ chuỗi VietQR (`qrPngB64`, chỉ gửi xuống native, không
gửi lên máy chủ); POS bản cũ chỉ có URL → vẫn tải ảnh như trước. Đơn dài: giữ các món cuối, ghi «… n món phía trên».

**API** (`PosCustomerDisplayStateStore`, `PUT/GET /api/pos/customer-display/...`): mỗi máy một link `<mã cửa hàng>-<mã máy>`;
link chung của cửa hàng do **một** máy giữ (máy bán đầu tiên; máy đó ngừng gửi 3 phút thì máy khác lấy được, hoặc bấm «Dùng
link chung cho máy này»); trả `ageSeconds`; dữ liệu quá 2 ngày tự dọn. POS bản cũ (không gửi `deviceCode`) vẫn chạy như trước.
Test: `PosCustomerDisplayStateStoreTests` 10/10.

**Thiết lập** (`pos_customer_display_settings_screen.dart`): «Trên máy này» (theo cửa hàng / màn phụ gắn trên máy / chỉ link /
không dùng — lưu riêng từng máy, sửa TB8); 2 link (của máy này / chung) có nút chép; logo; thời gian giữ màn thành công; nhãn
loại màn đổi thành «Màn phụ gọn (Android 6: T1, D1)» / «Màn phụ đầy đủ» / «Chỉ mở bằng link».

**Ảnh** (`man-phu-khach/moi/`): bản Flutter `1024x600_*`, `doc-800x1280_*`, `1920x1080_6-qr-chia-2-lan`; bản T1 / Presentation
gọn `kt_1024x600_*`, `kt_doc-800x1280_6-qr-chia-2-lan` (vẽ bằng chính `CustomerDisplayCanvas.kt` trên máy giả lập Android 13).

| Giai đoạn | Flutter | T1 |
|---|---|---|
| Mở bàn | ![](man-phu-khach/moi/1024x600_2-mo-ban.webp) | ![](man-phu-khach/moi/kt_1024x600_2-mo-ban.webp) |
| Có đơn | ![](man-phu-khach/moi/1024x600_3-co-don-vat.webp) | ![](man-phu-khach/moi/kt_1024x600_3-co-don-vat.webp) |
| Tiền mặt, tiền thối | ![](man-phu-khach/moi/1024x600_5-thanh-toan-tien-mat.webp) | ![](man-phu-khach/moi/kt_1024x600_5-thanh-toan-tien-mat.webp) |
| QR (trả 2 lần) | ![](man-phu-khach/moi/1024x600_6-qr-chia-2-lan.webp) | ![](man-phu-khach/moi/kt_1024x600_6-qr-chia-2-lan.webp) |
| CK thiếu | ![](man-phu-khach/moi/1024x600_8-ck-thieu.webp) | ![](man-phu-khach/moi/kt_1024x600_8-ck-thieu.webp) |
| Thành công | ![](man-phu-khach/moi/1024x600_9-thanh-cong.webp) | ![](man-phu-khach/moi/kt_1024x600_9-thanh-cong.webp) |
| Cảm ơn | ![](man-phu-khach/moi/1024x600_10-cam-on.webp) | ![](man-phu-khach/moi/kt_1024x600_10-cam-on.webp) |

**Chưa làm / chưa thử** (cập nhật 14/12 — xem mục 8)
- Chưa thử trên máy có màn phụ thật (T1, D2). Luồng bán đã chạy thật trên máy giả lập Android 13 có màn phụ mô phỏng (mục 8).
- Màn khách chưa phát giọng / âm báo thành công; chưa có QR đánh giá / Zalo OA ở lời cảm ơn.

## 8. Xử lý tồn đọng (14/12/2026, cùng nhánh, chưa commit)

**QR cho mọi ngân hàng (TB5).** `PosVietQrHelper.bankBinOf()` (cả 2 app): BIN 6 số giữ nguyên; mã chữ (vcb, mb, mbbank,
icb, vietinbank, tcb, acb, bidv, tpb, vpb, stb, … khoảng 60 mã/tên rút gọn, bỏ dấu cách / gạch, không phân biệt hoa thường)
đổi ra BIN. `pos_sell_screen` và `pos_vietqr_payment_panel` dùng hàm này nên QR luôn sinh tại máy; chỉ mã lạ không có trong
bảng mới quay về ảnh img.vietqr.io. Test `pos_vietqr_print_test` + `pos_vietqr_print_scan_test`: 25/25 đạt (thêm ca VCB →
970436, «MB Bank» → 970422, «Vietinbank» → 970415, mã lạ → null). Thử thật: TK mã «MB» (không có BIN) → màn khách hiện QR
ngay, giải mã ảnh chụp ra `…0006970422 0110 0123456789…5405 80000…`, đúng BIN, STK, số tiền, nội dung đơn.

**Tự mở + đóng cửa sổ (L3).**
- Máy có màn phụ gắn liền (Presentation / T1) **luôn tự mở** khi vào bán hàng nếu «Trên máy này» không phải «Chỉ link /
  Không dùng» (`CustomerDisplaySync.autoOpenWanted`). Công tắc «Tự mở khi vào bán hàng» giờ chỉ áp cho bản web (trình duyệt
  chặn popup nếu không có thao tác người dùng). Đổi «Trên máy này» sang không dùng màn phụ → đóng màn phụ ngay.
- Bản web: lưu cửa sổ đã mở (`window.__sboxCdWin`) và thêm `sboxCloseCustomerDisplay`; `closeSecondary()` đóng cửa sổ đó và
  gửi lệnh đóng qua BroadcastChannel — trang `/customer-display` nhận lệnh thì tự đóng (trường hợp tải lại trang thu ngân làm
  mất tham chiếu cửa sổ). **Chưa thử trong trình duyệt**, mới analyze.

**Bộ máy Flutter thứ 2 nhẹ hơn (L6).** Thêm entrypoint `@pragma('vm:entry-point') customerDisplayMain()` (flutter_client:
`main.dart`, `main_pos.dart` → `runCustomerDisplay()` trong `app_boot.dart`; flutter_pos: `main.dart`). Chỉ nạp font, ngôn ngữ,
địa chỉ API rồi chạy `CustomerDisplayApp` nền sáng — không Firebase / FCM / đăng nhập / SignalR / thanh hệ thống.
`CustomerDisplayHost.kt` (cả 2 app) chạy engine màn khách bằng entrypoint này. Chưa đo RAM.

**Màn phụ giả lập (L7).** Android dịch tên màn overlay («Lớp phủ #1» khi máy để tiếng Việt) nên lọc theo tên không đủ:
`CustomerDisplayHost` nhận màn overlay bằng `Display.getType() == TYPE_OVERLAY` (đọc qua reflection, thiếu thì theo tên) và
**chỉ chấp nhận ở bản debug hoặc gói `.qa`**; bản phát hành vẫn bỏ overlay / virtual / scrcpy / vysor như cũ.

**Thử luồng bán thật trên máy giả lập** (Android 13, màn phụ mô phỏng 1024×600, `flutter_pos` debug, API nhánh này cổng 7083,
DB `sbox_qa`, cửa hàng QA Retail — đã gia hạn ngày hết hạn trong DB QA, TK ngân hàng thử đã xóa sau khi thử):
màn chờ tự mở khi vào bán hàng → bàn có món hiện hóa đơn → tiền mặt «Số tiền cần thanh toán» → CK hiện QR MB → «Thanh toán
thành công» → «Cảm ơn quý khách» → màn chờ. Ảnh (chụp phần màn mô phỏng, kích thước thật nhỏ):

| Tự mở, màn chờ | Có đơn | Tiền mặt | QR (TK mã «MB») |
|---|---|---|---|
| ![](man-phu-khach/moi/gl_1-tu-mo-man-cho.webp) | ![](man-phu-khach/moi/gl_2-co-don.webp) | ![](man-phu-khach/moi/gl_3-thanh-toan-tien-mat.webp) | ![](man-phu-khach/moi/gl_4-qr-mb-khong-bin.webp) |

Sau khi bấm «Hoàn thành», mỗi ô cách nhau ~1,4 giây: ![](man-phu-khach/moi/gl_5-thanh-cong-cam-on-cho.webp)

**Lỗi tìm thấy khi thử, đã sửa:** ở chế độ sơ đồ bàn, ~0,8 giây sau khi thu tiền tab hiện tại trỏ sang bàn khác máy đang giữ
(còn món) → điều kiện «không có giỏ» sai → bỏ màn «Thanh toán thành công» sau ~1 giây. Sửa trong `_publishCustomerDisplay`
(cả 2 app): khi đang hiện sơ đồ bàn thì giỏ của tab khác không tính là đơn mới. Đã kiểm bằng log tạm (đã gỡ): giữ đủ 8 giây.

**Gộp thử với `fix/t2-audit`** (dc6900a2, cùng gốc e53ff333): `git merge-tree` không xung đột; nhánh đó không sửa phần màn
khách. Bản gộp: `flutter analyze` pos_sell / services / màn POS của cả 2 app không lỗi, `dotnet build` API 0 lỗi. Gộp thử bằng
commit tạm, không đổi nhánh nào.

**Ghi chú khi build thử:** `flutter_pos` đọc `--dart-define=API_BASE` (không phải `API_BASE_URL`); truyền sai tên thì app gọi
máy chủ thật sboxhrm.com.

**Khi gộp với `fix/payment-qr-audit`** (worktree `E:\gtmp\wt-pay-audit`, phiên phân tích chuyển khoản báo 14/12; chưa commit):
1. `pos_payment_gateway_listener.dart` (2 app): lấy bản nhánh này (bộ nghe không đẩy «đã nhận» lên màn khách — bao luôn
   trường hợp `needsCashier` của nhánh kia).
2. `pos_sell_screen.dart` (2 app), khối «Khách chuyển khoản thiếu» trong `_onTingeePaymentConfirmed`: giữ thân khối nhánh này
   (`_cdUnderpaidTab`…), nhưng đổi điều kiện thành `_tingeeEventEligibleHere(event) && _tingeeEventUnderpaid(event)` — nhánh kia
   trả `_canAutoCheckoutOnTingee` = false khi `needsCashier: true`, mà chuyển thiếu luôn kèm cờ đó. `_cdUnderpaidGot` đã đọc
   `receivedAmount` trước `amount` (sửa sẵn trên nhánh này).
3. `assets/l10n/*.json`, `tool/i18n/*.json`: gộp hai bên theo khóa, không chạy lại `i18n_build.py`.
