# Phân tích kết nối app giao đồ ăn: ShopeeFood, GrabFood, Xanh SM Ngon

Ngày: 12/11/2026 · Phạm vi: SBOX POS (API .NET + flutter_pos / flutter_client)

## 1. Tóm tắt

| | GrabFood | ShopeeFood | Xanh SM Ngon |
|---|---|---|---|
| API công khai | **Có** — developer.grab.com, SDK chính thức Go/Java | **Không** công khai, cấp theo hợp tác | **Không** công khai, cấp theo hợp tác |
| Cách xin | Nộp form Food trên developer portal + email Grab VN → staging → quán pilot | Liên hệ BD ShopeeFood VN (không có portal tự đăng ký) | Liên hệ GSM / Xanh SM Merchant |
| Đối thủ đã làm | Sapo (self-serve 5 phút), iPOS FABi, KiotViet FnB | Sapo, iPOS, KiotViet FnB | Mới thấy **Sapo** |
| Độ khó kỹ thuật | Trung bình (tài liệu đầy đủ) | Chưa biết tới khi có tài liệu | Chưa biết tới khi có tài liệu |
| SBOX hiện tại | Đã soạn hồ sơ + email, **chưa nộp**, chưa có code | Chưa có gì | Chưa có gì |

**Kết luận:** chỉ GrabFood là bắt đầu được ngay (giấy tờ). Hai hãng kia bị chặn ở khâu thương mại, không phải kỹ thuật. Nên làm **một lớp “kênh giao đồ ăn” chung** trong SBOX rồi cắm từng hãng vào, và có **phương án tạm (nhập tay nhanh)** để quán dùng ngay trong lúc chờ hãng duyệt.

## 2. Hiện trạng trong code SBOX

Đã có, dùng lại được:

- `PosSaleOrder.SalesChannel` (chuỗi, 100 ký tự) — báo cáo đã nhóm doanh thu/lãi theo kênh (`PosReportsController.cs:706`, `PosReportsController.Profit.cs:219`). Hiện các giá trị: «Bán trực tiếp», «Tại chỗ», «QR bàn», «QR online», «Tách bill».
- Luồng **đơn online QR** (`PosQrTableOrderController`, `QrOnlineOrderStatuses`: pending → confirmed → preparing → shipping → delivered / cancelled) + màn `pos_qr_online_orders_screen.dart` — gần đúng hình dạng đơn GrabFood/ShopeeFood (nhận đơn, xác nhận, làm món, giao).
- **KDS / báo bếp** (`PosKdsController`) đã mang `SalesChannel` lên phiếu bếp.
- **Bảng giá** `PosPriceList` theo cửa hàng — dùng làm «giá kênh» (món trên Grab thường đắt hơn 20–30% để bù phí sàn).
- Hạ tầng **webhook hãng ngoài**: `ShippingWebhookController` (`api/webhooks/shipping/{carrier}`) cho GHN/GHTK/ViettelPost/SPX/AhaMove — mẫu để viết webhook Grab (xác thực, ghi log, idempotent).
- Đẩy realtime xuống máy POS: `PosFloorRealtimeHelper` (SignalR).
- Hồ sơ đối tác: `docs/partners/grabfood/HOSO-NAP-GRABFOOD.md`, `EMAIL-GUI-GRAB.md` (còn các ô [ĐIỀN] tên pháp nhân, MST, PIC, quán pilot).

Chưa có:

- Không có entity/bảng nào cho đơn bên sàn, mã quán bên sàn, liên kết món SBOX ↔ món sàn.
- Không có lựa chọn kênh GrabFood/ShopeeFood/Xanh SM khi bán tay (chỉ một mẫu công việc ở `TaskIndustryPacks.cs:140` có chữ «GrabFood / ShopeeFood»).
- Không có báo cáo đối soát tiền sàn trả (giá bán − hoa hồng − khuyến mãi quán chịu).

## 3. Từng hãng

### 3.1 GrabFood

- Tài liệu: developer.grab.com/docs/grabfood; SDK chính thức `grab/grabfood-api-sdk-go`, `grab/grabfood-api-sdk-java` (có thể sinh client C# từ OpenAPI cùng nguồn).
- Auth: OAuth2 client credentials, scope `food.partner_api`; API gọi vào `https://partner-api.grab.com/grabfood/...`.
- Hai chiều:
  - **Grab gọi SBOX (webhook):** lấy token đối tác, đẩy menu Grab, trạng thái tích hợp, lấy menu, trạng thái đồng bộ menu, **gửi đơn**, **đẩy trạng thái đơn**. Phải trả lời trong **10 giây**.
  - **SBOX gọi Grab:** self-serve journey (chủ quán tự liên kết), báo cập nhật menu / sửa món, danh sách đơn, sửa đơn, **đánh dấu sẵn sàng** (`POST /partner/v1/orders/mark`), hủy đơn, tạm đóng quán, xem trạng thái quán.
- Quy tắc: một quán Grab chỉ gắn **một** POS đối tác — quán đang dùng Sapo/iPOS phải gỡ ra mới gắn SBOX.
- Lộ trình theo hồ sơ: nộp → Grab mời staging → dev 3–6 tuần → test trên portal 1–2 tuần → pilot 1 quán 1–2 tuần.

### 3.2 ShopeeFood

- Không có tài liệu công khai cho Việt Nam. Các POS VN (Sapo, iPOS, KiotViet) đều có kết nối → ShopeeFood **có** API đối tác nhưng cấp theo hợp đồng.
- Theo mô tả của Sapo, những gì có thể làm: chủ quán quét QR xác thực liên kết (không chờ duyệt 48 giờ như cách thủ công), đẩy menu + topping + **giá riêng kênh** từ POS lên ShopeeFood, đơn tự về POS, nhận/hủy đơn trên POS (có tự nhận sau 2 phút), theo dõi tài xế lấy hàng / giao xong, đánh dấu sẵn sàng, thống kê doanh thu.
- Việc cần làm: liên hệ BD ShopeeFood Việt Nam (qua kênh đối tác nhà hàng / Shopee Partner), xin tài liệu và tài khoản sandbox.
- **Không** dùng cách «cào» trang Merchant hay giữ mật khẩu chủ quán: vi phạm điều khoản, dễ bị khóa, và SBOX phải giữ mật khẩu người khác.

### 3.3 Xanh SM Ngon (GSM)

- Dịch vụ còn mới (ra mắt Hà Nội rồi TP.HCM), quán quản lý bằng app **Xanh SM Merchant**. Không có tài liệu API công khai.
- Mới thấy Sapo kết nối: đẩy món/topping/thực đơn từ Sapo lên, đơn tự hiện trên máy bán hàng, báo cáo doanh thu theo đối tác giao hàng; Sapo còn cho **mở gian hàng Xanh SM Ngon ngay trên Sapo**, miễn phí.
- Cơ hội: GSM đang chạy chính sách miễn phí cho nhà hàng mới và còn ít POS đối tác → dễ đàm phán hơn Grab/Shopee. SBOX POS đang dùng màu chủ đạo Xanh SM, nhưng **không** được dùng tên/logo Xanh SM trong sản phẩm khi chưa có thỏa thuận.
- Lưu ý: Xanh SM Ngon có mặt chủ yếu Hà Nội / TP.HCM; khách SBOX ở Đà Nẵng có thể chưa dùng được — cần kiểm tra vùng phủ trước khi ưu tiên.

## 4. Thiết kế đề xuất trong SBOX

### 4.1 Mô hình dữ liệu (mới)

```
PosDeliveryPlatformLink      — 1 cửa hàng ↔ 1 quán trên sàn
  StoreId, Platform (grabfood|shopeefood|xanhsm), ExternalStoreId,
  Status (pending|active|paused|error), AutoAccept, AutoAcceptSeconds,
  PriceListId (giá kênh), CredentialsJson (mã hóa), LastMenuSyncAt, LastError

PosDeliveryPlatformItemMap   — món SBOX ↔ món sàn
  LinkId, ProductId / VariantId / ModifierId, ExternalItemId, ExternalModifierId

PosDeliveryPlatformOrder     — bản gốc đơn sàn (idempotent theo Platform + ExternalOrderId)
  LinkId, ExternalOrderId, ShortCode (mã đơn tài xế đọc), RawJson,
  PlatformStatus, SaleOrderId (PosSaleOrder sinh ra), DriverName, DriverPhone,
  Subtotal, PlatformDiscount, MerchantDiscount, Commission, NetPayout, ReceivedAt
```

`PosSaleOrder.SalesChannel` = «GrabFood» / «ShopeeFood» / «Xanh SM Ngon» để báo cáo kênh có sẵn chạy luôn. Không thu tiền tại quầy: đơn được ghi là đã thanh toán bằng phương thức «Ví sàn» (sàn chuyển tiền sau), để két tiền mặt không lệch.

### 4.2 Luồng đơn

```
Sàn ──webhook──▶ /api/partners/{platform}/orders   (trả 200 < 10 s, xử lý nền)
                    │ lưu PosDeliveryPlatformOrder (bỏ trùng)
                    │ map món → tạo PosSaleOrder (SalesChannel = sàn, giá kênh)
                    ▼
               SignalR → máy POS: chuông + thẻ «Đơn GrabFood mới» (dùng lại màn đơn online)
                    │ Nhận (hoặc tự nhận sau N giây) → in bếp / KDS
                    │ Bếp xong → «Sẵn sàng» → gọi API sàn mark-ready
                    ▼
               Tài xế lấy (webhook trạng thái) → Hoàn tất; Hủy từ sàn → hủy đơn + hoàn kho
```

- Món chưa map: vẫn tạo đơn với dòng «món ngoài danh mục» theo tên + giá sàn, báo đỏ cho quản lý map sau — không được từ chối đơn.
- Hết món trên POS → đẩy hết món lên sàn; tạm đóng quán từ POS.
- Một interface chung `IDeliveryPlatformClient` (giống các `*ShippingClient` sẵn có): `AcceptAsync`, `RejectAsync`, `MarkReadyAsync`, `PushMenuAsync`, `SetItemAvailabilityAsync`, `PauseStoreAsync`. Mỗi hãng một lớp.

### 4.3 Màn hình

- Thiết lập SBOX → **Kênh giao đồ ăn**: liên kết quán, chọn bảng giá kênh, tự nhận đơn, map món.
- POS: tab/bộ lọc đơn sàn trong màn đơn online, logo kênh trên phiếu bếp và tem, mã đơn ngắn in to.
- Báo cáo: **Đối soát sàn** theo kỳ: doanh thu gộp, hoa hồng, khuyến mãi quán chịu, thực nhận.

### 4.4 Phương án tạm (làm ngay, không cần hãng duyệt)

Thêm chọn kênh nhanh «GrabFood / ShopeeFood / Xanh SM Ngon» trên màn bán hàng + bảng giá kênh + phương thức thanh toán «Ví sàn» + % hoa hồng mỗi kênh trong thiết lập. Nhân viên vẫn gõ lại đơn từ tablet sàn, nhưng báo cáo doanh thu theo kênh, kho và đối soát đã đúng. Phần này cũng là nền cho tích hợp thật (cùng `SalesChannel`, bảng giá, báo cáo).

## 5. Lộ trình đề xuất

| Bước | Việc | Phụ thuộc | Ước lượng |
|---|---|---|---|
| 0 | Điền [ĐIỀN] trong hồ sơ Grab, nộp form developer.grab.com + email | Chủ doanh nghiệp | 1 ngày |
| 0 | Liên hệ BD ShopeeFood VN và GSM (Xanh SM Merchant) xin chương trình đối tác POS | Chủ doanh nghiệp | — |
| 1 | Phương án tạm: kênh nhanh + giá kênh + Ví sàn + báo cáo đối soát | Không | 1–1,5 tuần |
| 2 | Lớp chung: 3 bảng mới, webhook khung, màn đơn sàn, map món | Bước 1 | 1,5–2 tuần |
| 3 | GrabFood: OAuth, webhook đơn/menu, mark ready, pause, self-serve | Grab cấp staging | 3–4 tuần + test portal |
| 4 | ShopeeFood / Xanh SM: viết client theo tài liệu được cấp | Hãng cấp tài liệu | 2–3 tuần mỗi hãng |
| 5 | Pilot 1 quán mỗi sàn, rồi mở rộng | Hãng duyệt | 1–2 tuần mỗi sàn |

## 6. Rủi ro

- **Thương mại > kỹ thuật**: Grab/Shopee ưu tiên POS lớn; cần số quán F&B đang dùng SBOX và một quán pilot có sẵn gian hàng.
- **Một quán một POS đối tác**: quán đang gắn Sapo/iPOS/KiotViet phải gỡ ra — ảnh hưởng chuyển đổi khách.
- **Hạ tầng**: webhook phải HTTPS công khai, trả lời < 10 giây, chạy 24/7. Môi trường QA local không nhận được webhook (giống Zalo Bot) → cần host staging công khai hoặc giả lập webhook có ký (như cách đang thử Tingee).
- **Nhầm giá / tồn**: đồng bộ menu một chiều SBOX → sàn; sửa menu trên app sàn sẽ bị ghi đè — phải nói rõ với quán.
- **Bảo mật**: khóa API sàn lưu mã hóa, không trả về client; repo GitHub công khai → không commit khóa, không commit tài liệu đối tác có điều khoản bảo mật (NDA).

## Nguồn

- GrabFood: developer.grab.com/docs/grabfood; github.com/grab/grabfood-api-sdk-go; github.com/grab/grabfood-api-sdk-java
- Sapo kết nối ShopeeFood: sapo.vn/cap-nhat-tinh-nang/ket-noi-shopeefood
- Sapo kết nối Xanh SM Ngon: sapo.vn/cap-nhat-tinh-nang/ket-noi-xanh-sm-ngon
- Sapo GrabFood self-serve: sapo.vn/blog/ket-noi-grabfood-voi-luong-tich-hop-self-serve
- Sapo đánh dấu sẵn sàng: sapo.vn/cap-nhat-tinh-nang/danh-dau-don-hang-san-sang
- iPOS × GrabFood: baodautu.vn/iposvn-bat-tay-grabfood-giam-rao-can-chi-phi-thuc-day-doanh-nghiep-fnb-tang-toc-d574468.html
- Xanh SM Merchant: greensm.com/vn-vi/xanhsm-merchant
