# Chuyển khoản Tingee / loa MoMo, QR động, tự in, đơn online, order QR tại bàn, đối soát, mất kết nối — phân tích 13/12/2026

Nhánh `fix/payment-qr-audit` (worktree `E:\gtmp\wt-pay-audit`, tạo từ `e53ff333`). **Đã sửa các lỗi Cao (mục 0), chưa commit / push / deploy.**

## 0. Đã sửa các lỗi Cao (13/12, chưa commit)

- **C1** ✅ Lệnh mồ côi của loa có mã `MOMO-{tran_id}` (không giả được mã giỏ). Loa chưa có khóa: gắn `#PAY_UNVERIFIED`, không tự hoàn tất — *đổi 14/12, xem «Tự gán đơn» bên dưới*. API mới `POST /api/pos/payment-gateway/momo-speakers/key`; danh sách loa có `hasKey`; màn thiết lập (flutter_client) có nút tạo / đổi khóa. **Còn lại:** nạp khóa vào firmware loa — việc của phiên loa MoMo.
- **C2** ✅ Hết lượt: vẫn ghi tiền + khớp lệnh, gắn `#PAY_NOCREDIT`, không tự hoàn tất, loa báo thu ngân.
- **C3** ✅ Chuyển bù: dòng `#PAY_TOPUP`, cộng dồn; đủ thì xác nhận lệnh gốc và hoàn tất theo tổng.
- **C4** ✅ Chuyển trùng: dòng `#PAY_DUP`, câu «Đã nhận THÊM … hoàn tiền», đọc số hóa đơn thật.
- **C5, C6** ✅ (app) `paidByTingeeHere` cho flutter_pos; chỉ máy tạo lệnh (hoặc khách tự trả QR) mới tự chốt; sự kiện có `needsCashier` / `source` / `receivedAmount`.
- **QR1–QR3** ✅ `PosDraftPayableHelper`: một cách tính số còn phải trả (VAT nháp, phụ thu, voucher, điểm, trừ cọc) cho trang khách, lệnh chờ và lúc tiền về; `Submit` chỉ cộng phần chênh vào Total; tiền về cộng dồn vào `PaidAmount` khi có cọc. `PosDraftVatHelper` chép nguyên từ `fix/t2-audit`.
- **QR4** ✅ Không tự COD khi bật Tingee; tiền về cho đơn online đã COD chưa thu → cảnh báo, không đánh «đã thanh toán».
- **QR5** ✅ `clientRequestId` giữ theo nội dung giỏ tới khi thành công; trả HTML (502/504) thì báo tiếng Việt.

**Kiểm:**
- Test mới `PayWebhookHighFixTests` (8).
- Sửa `PosSaleRound2FixTests` test cọc theo cách tính mới.
- 67 test thanh toán + PG đạt.
- Toàn bộ: 2424 đạt. 5 lỗi có sẵn ở phần khác (máy in, SEO, BOSS).
- Chạy lại A–G trên QA 7089:

| Kịch bản | Kết quả |
|---|---|
| A | Lần bù thành `#PAY_TOPUP`, sự kiện `receivedAmount` 100000 |
| B | `#PAY_DUP`, `needsCashier` true |
| C | Không đụng giỏ chờ |
| G | Loa có khóa: khóa sai bị từ chối, khóa đúng tự khớp |
| F | 00/02/xx |

**Làm thêm 14/12:**
- **TB1** ✅ `WebhookTxGate`: tin cùng cổng + cùng mã giao dịch chạy lần lượt. Loa gửi lặp 3 lần → 1 lệnh. Tingee gửi lặp → 00/02, không bắn sự kiện hai lần.
  - Test `Concurrent_repeats_of_same_momo_tran_id_create_one_intent`: tạm bỏ hàng chờ thì test hỏng, có hàng chờ thì đạt.
  - Giới hạn: chỉ đúng khi API chạy một tiến trình, như hiện nay.
- **Dịch** ✅ 26 chuỗi mới (en/ko/ja/zh) qua `tool/i18n_*`. Kiểm 0 lỗi; gói `assets/l10n` đã build.
- **Khóa loa** → đã chuyển cho phiên loa MoMo. Loa đang chạy firmware gốc (đã gỡ tap 13/12) nên hiện chưa có gì để nạp. Khi làm lại tap thì ghép `?k=<khóa>` vào dòng POST, hoặc gửi header `X-Sbox-Speaker-Key`.

**Kiểm demopos trên sboxpos.com 14/12** (chỉ đọc CSDL):
- 21:48:52 loa gửi 9.800đ (mã 161981479159), máy chủ nhận đủ, mã 00.
- Tiền KHÔNG khớp vào đơn HD141220260002 (lệnh chờ 9.800đ tạo lúc 21:48:13) mà thành dòng riêng. Lý do: loa chưa có khóa, nên từ bản e53ff333 tiền loa không tự chốt đơn nữa.
- Thu ngân bấm «đã nhận» lúc 21:51 trên dòng riêng. Đơn vẫn mở, chưa ghi nhận tiền.
- **Giờ lùi 7 tiếng** ✅ đã sửa:
  - Nguyên nhân: cột giờ lưu UTC kiểu không múi giờ → API trả `2026-12-14T14:48:52` không có «Z». Màn Xác nhận chuyển khoản cắt chuỗi nên hiện 14:48. Màn Đối soát hiểu là giờ máy nên giờ lùi 7 tiếng, và lệnh chờ vừa tạo bị coi là hết hạn.
  - Sửa API: `MapIntent` gắn UTC (`AsUtc`). Lọc from/to quy về UTC.
  - Sửa app: Xác nhận chuyển khoản (2 app) và Đối soát đọc giờ bằng `parsePosApiUtc`. Nhờ vậy hiện đúng giờ ngay cả với máy chủ chưa cập nhật.
  - Test `TransferIntentUtcTimeTests`.

**Tự gán đơn cho loa chưa khóa + nền QR** (theo yêu cầu 14/12, sau khi đơn 9.800đ không tự thoát QR):
- ✅ Bật «tự xác nhận» thì loa **chưa có khóa** cũng tự gán vào lệnh QR **duy nhất cùng số tiền và còn hạn** (QR hết hạn sau 30 phút). Sau đó hoàn tất đơn, đóng QR, in hóa đơn như loa có khóa, cờ `#AUTO_OK` để đối soát.
  - Mọi trường hợp khác (0 hoặc ≥2 QR cùng tiền, QR quá hạn, tắt tự xác nhận) vẫn là dòng `#PAY_UNVERIFIED` chờ thu ngân.
  - Vẫn giữ chặn giả mã đơn (`MOMO-{tran_id}`).
  - **Rủi ro chấp nhận:** ai biết mã loa POST đúng số tiền của QR đang chờ là chốt được đơn đó. Khai khóa cho loa thì hết.
  - Test: `Speaker_without_key_auto_assigns_the_single_live_qr_of_same_amount`, `…does_not_assign_an_expired_qr`, `…auto_confirm_off_never_assigns`.
- ✅ Hộp QR chờ chuyển khoản (2 app): đợt đổi giao diện `a28b4dd0` thay nền mờ `Colors.black54` bằng `SboxColors.textSecondary` (xám đặc) → che kín màn hình. Đã trả lại nền mờ.

**Gộp với nhánh khác** (thử bằng `git merge-tree`, không đổi nhánh nào):
- `fix/t2-audit` (`dc6900a2`): **không xung đột**.
  - `PosDraftVatHelper.cs` giống hệt hai bên.
  - Trong `TryCompletePaidDraftAsync`, hai bên sửa hai đoạn khác nhau. Đường tiền về ghi VAT trước khi gọi hàm, nên phần VAT của t2 không cộng lần hai.
  - Đã dựng bản gộp thử và chạy 115 test (thanh toán, VAT, cọc, Tingee, PG thật): **đạt hết**. Đã xóa bản gộp thử.
- `fix/customer-display-audit` (chưa commit; chụp thư mục `E:\gtmp\wt-cdisplay` lúc 14/12) xung đột ở:
  1. `pos_payment_gateway_listener.dart` (cả 2 app): **lấy bản màn khách**. Bản đó bỏ hẳn việc đẩy «đã nhận» lên màn khách từ bộ nghe, nên đã bao luôn phần chặn `needsCashier` của nhánh này.
  2. `pos_sell_screen.dart` (cả 2 app), dòng báo thiếu tiền: lấy **thân khối của bản màn khách** (cập nhật màn khách «thiếu tiền») với **điều kiện của nhánh này**: `if (_tingeeEventEligibleHere(event) && _tingeeEventUnderpaid(event)) {`. Lý do: `_canAutoCheckoutOnTingee` nay trả false khi máy chủ báo `needsCashier`, mà chuyển thiếu luôn kèm cờ đó. Nếu giữ điều kiện cũ thì màn khách không bao giờ hiện «thiếu». Nên dùng `receivedAmount` (tổng đã nhận) thay `amount` cho `_cdUnderpaidGot`.
  3. Gói dịch `assets/l10n/*.json` (JSON một dòng) và `tool/i18n/*.json`: gộp hợp hai bên theo khóa, không chạy lại `i18n_build.py`.

## 1. Cách thử

- API dựng từ worktree, chạy cổng 7089, DB `sbox_qa`, cửa hàng QA Restaurant. Không đụng 7070 và không đụng production.
- Webhook Tingee giả ký HMAC-SHA512 bằng secret tự đặt. Loa MoMo giả gọi `POST /api/webhooks/payment/momo`, không gửi khóa — đúng như firmware thật đang làm (xem C1).
- `listen.py` nghe SignalR nhóm cửa hàng để ghi lại câu đọc loa mà máy POS nhận.
- Thử xong đã trả lại: tắt Tingee (cửa hàng + nền tảng), xóa mã loa thử, trả «tự xác nhận loa» về như cũ, hủy đơn thử `c91c8da3…`. Còn lại vô hại: secret Tingee nền tảng QA đã đổi (API không xóa được), các lệnh CK thử `POSQA…` và 30 lượt thông báo cấp thêm cho QA Restaurant.

| # | Kịch bản | Kết quả |
|---|---|---|
| A | Giỏ chờ 100.000, khách chuyển 60.000 rồi chuyển bù 40.000 | Lần 1 «Underpaid», đúng. Lần 2 thành **lệnh mồ côi** («Confirmed», `standalone`), loa đọc «Đã nhận chuyển khoản 40000 đồng **không ghi mã đơn**, chưa khớp đơn nào…» trong khi nội dung có đúng mã đơn. Đơn không tự chốt (C3) |
| B | Đơn nháp `TMP01` 45.000, khách chuyển 2 lần cùng nội dung | Lần 1 tự chốt đơn, đúng. Lần 2 thành lệnh mồ côi, loa đọc «không ghi mã đơn… Thu ngân kiểm tra rồi bấm thanh toán». **Không có** câu cảnh báo «Đã nhận THÊM… hoàn tiền» (C4) |
| C | Loa không khóa, gửi `tran_id` = mã giỏ đang chờ, `money` = đúng số tiền | Máy chủ lập lệnh «Confirmed» với **`externalOrderId` = mã giỏ** và đúng số tiền. Đây đúng là điều kiện để vòng hỏi của POS tự chốt giỏ và in (C1) |
| D | Bật «Tự xác nhận qua loa», chỉ một giỏ chờ 47.000, loa báo 47.000 | **Không tự khớp**, ra lệnh mồ côi. Loa không có khóa nên tự xác nhận không bao giờ chạy (C1) |
| E | Loa gửi 3 lần đồng thời cùng `tran_id` | Tạo **2 lệnh**, máy POS nhận 2 sự kiện, loa đọc 2 lần (TB1) |
| F | Tingee gửi 3 lần đồng thời cùng mã GD | Chỉ 1 lệnh. Một lần trả «xx» do chỉ mục duy nhất của sổ lượt — Tingee gửi lại sẽ nhận «02». Đạt |

## 2. Luồng hiện tại

```mermaid
sequenceDiagram
  participant POS as Máy POS (màn bán)
  participant API as Máy chủ
  participant NH as Tingee / loa MoMo
  POS->>API: POST transfer-intents (mã đơn, số tiền) — mỗi lần đổi dòng CK
  Note over POS: QR VietQR sinh tại máy (EMV) · nội dung = mã đơn
  POS->>API: hỏi transfer-intents mỗi 3 giây (50 lệnh mới nhất)
  NH->>API: webhook (Tingee: HMAC · MoMo: không chữ ký)
  API->>API: chống lặp theo mã GD · trừ 1 lượt (Tingee)
  API->>API: khớp lệnh chờ: mã đơn → mã trong nội dung → (MoMo) số tiền trong 2 giờ
  alt khớp, đủ tiền, đơn đã lưu (nháp)
    API->>API: hoàn tất đơn · phiếu thu · HĐĐT · đơn online → phiếu bếp
    API-->>POS: SignalR saleCompleted + tingeePaymentConfirmed (cả cửa hàng)
    POS->>API: _checkout() → «alreadyCompleted» → in hóa đơn
  else khớp nhưng thiếu
    API-->>POS: «Chuyển khoản thiếu…» (lệnh Underpaid)
  else không khớp
    API->>API: lập lệnh mồ côi Confirmed
    API-->>POS: «…chưa khớp đơn nào. Thu ngân kiểm tra rồi bấm thanh toán»
  end
```

- **Tingee** tìm cửa hàng theo VA, rồi số tài khoản ngân hàng, rồi ClientId, rồi mã trong nội dung. Mỗi giao dịch trừ 1 lượt thông báo.
- **Loa MoMo** chỉ gửi `store_id`, `tran_id`, `money` (không mã đơn, không chữ ký). Máy chủ chỉ nhận cửa hàng đã khai mã loa. Tự xác nhận chỉ chạy khi loa **đã khai khóa** và có đúng 1 lệnh chờ cùng số tiền trong 2 giờ.
- **Tự in**: máy chủ không xếp lệnh in hóa đơn. Máy POS đang mở **đúng tab** sẽ in sau khi `_checkout()` nhận «alreadyCompleted». Đơn online được máy chủ in phiếu bếp.

## 3. Lỗi mức Cao

**C1 [THỬ] Loa MoMo không có khóa: «Tự xác nhận qua loa» không bao giờ chạy, trong khi ai cũng gửi được tiền giả và chốt được giỏ.**
- Cần khóa: máy chủ chỉ cho tự xác nhận khi loa có khóa (`PosPaymentGatewayService.cs` 431-437, 580-582).
- Không có chỗ nhập khóa:
  - API `PUT momo-speakers` dựng `SpeakerEntry(MomoStoreId, BranchId)`, không có khóa (`PosPaymentGatewayController.cs:668`).
  - App không có ô nhập khóa.
  - Firmware tap trong `C:\esp_build\loa_mgr\active.bin` gửi `POST /api/webhooks/payment/momo HTTP/1.0`, không có header `X-Sbox-Speaker-Key` hay `?k=`.
- Hệ quả 1: công tắc «Tự động xác nhận qua loa» không có tác dụng. Thử D: đúng một đơn cùng tiền mà vẫn ra «chưa khớp».
- Hệ quả 2: loa không khóa vẫn được lập lệnh mồ côi «Confirmed». `externalOrderId` lấy từ `tran_id` do người gửi tự đặt (`:641-662`).
  - Thử C: gửi `tran_id` = mã đơn đang chờ, cùng số tiền. Lệnh tạo ra khớp điều kiện `identityHit` của vòng hỏi (`pos_sell_screen.dart` 3814-3833: `external == ext`, cùng số tiền).
  - POS sẽ **tự chốt giỏ và in hóa đơn** như đã nhận tiền thật. Nhánh SignalR cũng khớp theo `externalOrderId` (1381-1383).
  - Mã của đơn đã lưu (`TMP05A3F9`) chính là nội dung CK in trên QR, khách thấy được. `store_id` của loa có thể đọc được từ QR/tem loa (nghi).
  - Kể cả không chốt được đơn, câu đọc loa giả «Đã nhận chuyển khoản 500000 đồng… Có thể là Bàn 5» vẫn đủ lừa thu ngân.
- Sửa:
  1. Cấp khóa riêng cho từng loa (sinh ở máy chủ, hiện một lần, nạp vào firmware qua khối SBOXCFG1). Phần firmware do phiên loa làm.
  2. Lệnh mồ côi của loa chưa xác thực **không** nhận `externalOrderId` từ `tran_id`: đặt `MOMO-{tran_id}` hoặc gắn cờ `unverified`.
  3. App bỏ qua sự kiện / lệnh mang cờ `unverified`.
  4. Câu đọc loa thêm «(loa chưa xác thực)».

**C2 [ĐỌC] Hết lượt thông báo Tingee thì giao dịch bị bỏ hẳn.**
- Mã lỗi: `PosPaymentGatewayService.cs` 517-530, nhánh `TryConsumeOneAsync` thất bại.
- Hệ quả:
  - Máy chủ trả «xx», chỉ ghi một dòng audit.
  - Không lập lệnh, không khớp đơn, không gửi SignalR. Đơn đang chờ treo mãi.
  - Thu ngân không biết tiền đã về. Báo cáo đối soát không có dòng nào cho giao dịch đó.
- Màn thiết lập lại ghi sai sự thật: «Hết lượt thì vẫn nhận webhook nhưng không đọc thông báo» (`pos_payment_gateway_settings_screen.dart:1198`). Không có cảnh báo sắp hết lượt trên màn bán.
- Tái hiện: cửa hàng còn 0 lượt, khách quét QR Tingee, rồi xem POS (không có gì) và báo cáo «Đối soát tiền về» (không có dòng).
- Sửa:
  - Hết lượt vẫn lập lệnh và vẫn khớp đơn. Chỉ bỏ phần đọc loa / tự hoàn tất, hoặc cho nợ lượt.
  - Trả «00» để Tingee không gửi lại vô hạn.
  - Màn bán hiện dải «Còn N lượt» khi dưới 20.

**C3 [THỬ] Chuyển thiếu rồi chuyển bù: lần bù bị coi là tiền lạ và đơn không bao giờ tự chốt.**
- Lệnh thiếu chuyển sang `Underpaid` (668-672). Lần sau chỉ tìm lệnh `Waiting` (541-546, 555-558), nên lần bù thành lệnh mồ côi.
- Câu đọc loa sai: «không ghi mã đơn» trong khi nội dung có đúng mã (713-717).
- Trên app: sự kiện lần bù khớp mã giỏ nhưng 40.000 nhỏ hơn số trên dòng CK, nên app báo **lần nữa** «Khách chuyển khoản thiếu» (`pos_sell_screen.dart` 1516-1523).
- Không có QR cho phần còn thiếu. Thu ngân dễ thu thêm tiền mặt cho phần khách đã chuyển bù.
- Sửa:
  - Webhook tìm cả lệnh `Underpaid` cùng mã và cộng dồn số đã nhận. Đủ tiền thì `Confirmed` và hoàn tất.
  - Lưu `AmountReceived` thành cột thay vì bóc lại từ `RawWebhookJson`.
  - App hiện QR mới cho phần còn thiếu.

**C4 [THỬ] Khách chuyển 2 lần cho đơn đã tự chốt: không có cảnh báo hoàn tiền, loa còn bảo thu ngân «bấm thanh toán».**
- Nhánh «Đã nhận THÊM… hoàn tiền» (`PosTingeePaidOrderService.cs` 264-275) không bao giờ chạy với đơn có mã `TMP…`:
  - Lần 2 không có lệnh `Waiting`, nên thành lệnh mồ côi không có `SaleOrderId`.
  - `FulfillCoreAsync` bỏ tìm đơn theo mã TMP (182), nên trả `null`.
- Câu đọc: «Đã nhận chuyển khoản 45000 đồng không ghi mã đơn, chưa khớp đơn nào. Thu ngân kiểm tra rồi bấm thanh toán».
- Thu ngân có thể dùng khoản này để thu cho khách kế tiếp. Khách trả thừa không được hoàn.
- Đây là kịch bản thường gặp: app ngân hàng báo lỗi mạng, khách bấm chuyển lại.
- Sửa: khi không có lệnh chờ, tìm lệnh đã `Completed`/`Confirmed` cùng `ExternalOrderId` (mã có đuôi, là duy nhất) rồi gắn `SaleOrderId` để vào nhánh «chuyển trùng». Báo cáo xếp vào «Cần rà» (xem TB12).

**C5 [ĐỌC, đã kiểm lại mã] POS Android 6 (`flutter_pos`) không in hóa đơn khi máy chủ đã tự chốt, mà còn hiện hộp lỗi.**
- `flutter_pos/lib/screens/pos_sell_screen.dart` 13574-13616: `wantInvoicePrint = !alreadyPaid && …`. Bản này không có nhánh `paidByTingeeHere` như `flutter_client` (14012).
- Gần như mọi đơn bàn / TMP được webhook chốt trước, nên app nhận `alreadyCompleted` và hiện hộp «Đơn đã được thanh toán trước đó… Không thu tiền thêm».
- Kết quả: **không có bill**.
- Sửa: chép nhánh `paidByTingeeHere` sang `flutter_pos`.

**C6 [ĐỌC] (nghi, cần thử 2 máy) Hai máy cùng mở một đơn thì cả hai tự chốt và cùng in.**
- `_canAutoCheckoutOnTingee` trả true chỉ vì sự kiện khớp tab hiện tại (`pos_sell_screen.dart:1441`), không đòi máy đó đang chờ CK.
- Khóa đa máy mặc định tắt (`EnableMultiDeviceDraftLock`). Ô TMP dùng chung theo chi nhánh.
- Mỗi máy in bằng máy in riêng với `skipDedup: true` (15313).
- Máy thứ hai còn bị đổi dòng thanh toán thành Tingee (`_ensureTingeePaymentLine`).
- Sửa: chỉ tự chốt khi **chính máy này** tạo lệnh chờ. Lưu `deviceId` vào lệnh và đưa vào sự kiện.

## 4. Lỗi mức Trung bình

### Khớp tiền / máy chủ

**TB1 [THỬ] Loa gửi lặp đồng thời cùng `tran_id` tạo 2 lệnh.**
- Kiểm «đã xử lý» nằm ngoài transaction (502-515). Chỉ mục `ProviderTransactionCode` của lệnh không phải duy nhất (`PosPaymentGatewayConfiguration.cs` 76-78).
- Tingee không bị nhờ chỉ mục duy nhất của sổ lượt; MoMo không trừ lượt nên bị.
- Hệ quả: đọc loa 2 lần, đối soát có 2 khoản. Nếu lệnh khớp đơn thì 2 luồng cùng chạy hoàn tất đơn (nghi).
- Sửa: chỉ mục duy nhất `(StoreId, Provider, ProviderTransactionCode)` có lọc `Deleted`; bắt lỗi trùng thì trả «02».

**TB2 [ĐỌC] Lệnh chờ không bao giờ hết hạn, không bị hủy.**
- Không có mã nào đặt `Expired`/`Cancelled`, không có API hủy. `ExpiresAt` được ghi nhưng không ai đọc.
- Thu ngân chọn CK rồi đổi sang tiền mặt, hoặc xóa giỏ chưa lưu (`SaleOrderId = null`): lệnh vẫn `Waiting`.
- Bộ lọc «lệnh bỏ dở» (594-602) chỉ loại lệnh có đơn đã đóng; lệnh của giỏ chưa lưu thì lọt.
- Với loa MoMo (khi đã có khóa):
  - Tiền của khách khác cùng số tiền khớp vào lệnh bỏ dở.
  - Hoặc đơn thật bị tính «trùng số tiền» nên không tự chốt.
  - Bộ lọc chi nhánh (605-611) cũng để lọt lệnh chưa có đơn, nên loa chi nhánh B có thể khớp giỏ chưa lưu ở chi nhánh A.
- Sửa:
  - App gọi hủy lệnh khi bỏ dòng CK, đổi sang tiền mặt, xóa giỏ hay chốt đơn bằng cách khác.
  - Máy chủ coi lệnh quá `ExpiresAt` là hết hạn khi khớp theo số tiền.
  - Lưu `BranchId` / `DeviceId` vào lệnh.

**TB3 [ĐỌC] Sự kiện tiền về của Tingee không mang chi nhánh.**
- `tingeePaymentConfirmed` / `saleCompleted` gửi cả nhóm cửa hàng (`PosFloorRealtimeHelper.cs:31`). Chỉ tiền loa có `branchId` (736).
- Bộ lọc đọc loa theo chi nhánh của nhánh `fix/t2-audit` chỉ chạy khi sự kiện có `branchId`, nên Tingee vẫn đọc ở mọi chi nhánh.
- App `flutter_client` / `flutter_pos` không đọc `branchId` của sự kiện ở bước tự chốt.
- Sửa: lấy chi nhánh từ đơn / lệnh rồi truyền vào `Notify`.

**TB4 [ĐỌC] Máy chủ quyết «chưa tự hoàn tất» nhưng app vẫn tự chốt.**
- Hai trường hợp:
  - Bàn đã tách hóa đơn (`PosTingeePaidOrderService.cs` 209-218).
  - Thu ngân thêm món sau khi khách quét QR: tiền đủ theo lệnh nhưng thiếu theo đơn, `FulfillCoreAsync` trả `null` (198-204) và không có câu cảnh báo.
- App chỉ nhận ra «thiếu» khi câu bắt đầu bằng «chuyển khoản thiếu» hoặc số tiền nhỏ hơn dòng CK (1502-1510). Vì vậy app tự chốt giỏ (cả món mới) với dòng Tingee = tổng giỏ.
- Hệ quả: hóa đơn ghi đã nhận CK nhiều hơn số tiền thật về.
- Sửa: sự kiện mang cờ `autoCompleted` / `needsCashier` và `receivedAmount`; app chỉ tự chốt khi `autoCompleted` hoặc số nhận ≥ tổng giỏ hiện tại.

**TB5 [ĐỌC] Đơn online trả CK luôn tự xác nhận và in phiếu bếp, bỏ qua thiết lập.**
- `PosTingeePaidOrderService.cs` 277-287 luôn chuyển Pending → Preparing và in bếp.
- Luồng tay thì có xét `OnlineAutoPrintKitchen` (`PosQrTableOrderController.cs:1352`) và ngoài giờ (1894).
- Hệ quả: khách đặt trước ngoài giờ, CK lúc đêm → phiếu in khi quán đóng, sáng ra món đã «báo bếp».

### Tự in / màn bán

**TB6 [ĐỌC] Tiền về khi thu ngân không ở đúng tab thì không có bill, cũng không bù.**
- Các trường hợp: đang ở bàn khác, ở sơ đồ, khách tự trả QR tại bàn, đơn online.
- Chỉ tab hiện tại được xét (1431-1448). Vòng hỏi dừng khi đổi tab (3799-3801) và `_selectTab` không bật lại.
- Sync sau đó làm trống giỏ mà không in.
- Giỏ chưa lưu (bán lẻ) thì không ai hoàn tất: tiền đã về nhưng đơn không có.
- Sửa:
  - Máy tạo lệnh chờ in khi nhận `saleCompleted` có cờ `byGateway`.
  - Hoặc máy chủ xếp lệnh in hóa đơn tới máy in vai trò Hóa đơn.
  - Đổi lại tab đang chờ thì kiểm lệnh ngay.

**TB7 [ĐỌC] Đường dự phòng khi SignalR rớt có lỗ.**
- Vòng hỏi 3 giây gọi `listIntents()` với `limit=50` (`api_service.dart:25090`, `pos_sell_screen.dart:3805`). Mỗi tiền lạ / loa báo đều sinh lệnh, nên giờ cao điểm lệnh của đơn đang chờ bị đẩy khỏi top 50.
- Chỉ nhận `confirmed`/`completed` (3792-3795), bỏ `underpaid`: SignalR rớt mà khách chuyển thiếu thì POS vẫn chờ, không báo.
- `createIntent` bỏ `id` trả về (3763).
- Sửa: giữ `id` lệnh rồi hỏi `GET transfer-intents/{id}`; xử lý `underpaid` như nhánh sự kiện.

**TB8 [ĐỌC] Tiền đã về nhưng lúc chốt đơn mất mạng thì app báo «Mất mạng chỉ nhận TIỀN MẶT».**
- Đường đi: `_completeTingeePaidOrder` → `_checkout` → `_checkoutOffline` → `_offlinePaymentProblem` (9684-9686).
- Thu ngân hiểu là phải thu tiền mặt lại. Có mạng lại cũng không tự chốt.
- Sửa: giữ cờ «đã nhận CK» trên tab, báo «Tiền đã về — chờ có mạng để lưu đơn», tự chốt khi có mạng.

**TB9 [ĐỌC] Cờ `_forceInvoicePrintOnce` có thể kẹt.**
- Cờ chỉ xóa trong `finally` của `_checkout`. Các `return` sớm trước `try` (13818, 13852, 13864, 13867) — ví dụ hỏi «còn món chưa báo bếp» rồi bấm «Quay lại» — bỏ cờ lại.
- Lần thanh toán tay sau gặp đơn đã thu ở máy khác: hộp cảnh báo «không thu thêm» bị thay bằng toast «Đã thanh toán chuyển khoản» kèm in bill.

**TB10 [ĐỌC] Gọi tạo lệnh chờ ở mỗi phím gõ số tiền.**
- `_notifyPaymentUi` gọi `_ensureTingeeTransferIntent` mỗi lần đổi dòng thanh toán (7421-7423), không debounce.
- Hai lời gọi đầu chạy song song đều không thấy lệnh cũ (`CreateTransferIntentAsync` 230-245, không khóa / không chỉ mục duy nhất), nên ra **2 lệnh Waiting cùng mã, khác số tiền** (2.000 và 20.000…) (nghi).
- Tingee khớp lệnh mới nhất theo `CreatedAt`, có thể là lệnh số dở. Lệnh thừa gây TB2.
- Lần gọi đầu còn tải toàn bộ danh sách lệnh (3756-3762).

**TB11 [ĐỌC] (nghi) Số tiền lệnh chờ khác số tiền trên QR khi dòng CK chưa có số.**
- QR dùng `_dueAmount` (tổng − cọc) (3590-3594), lệnh dùng `_grandTotal` (3746).
- Bàn có cọc: khách chuyển đúng số trên QR nhưng máy chủ báo «Chuyển khoản thiếu». Loa MoMo không khớp được theo số tiền.

### Đối soát / lịch sử

**TB12 [ĐỌC] Báo cáo đối soát xếp sai và lọc sai.**
- Lọc theo `CreatedAt` của lệnh (`PosPaymentGatewayService.cs` 274-275) nhưng hiện giờ nhận tiền. Mốc «7/30/90 ngày» tính lùi từ lúc xem, không theo ngày kinh doanh.
- Không lọc chi nhánh:
  - Lệnh không có `BranchId`; danh sách cố ý bỏ lọc (282).
  - Mục cảnh báo loa trong `CashReconcileController.cs` 219-225 không qua `ApplyBranchScope`.
  - Nhân viên giới hạn chi nhánh vẫn xem được tiền về của cả cửa hàng.
- Khoản chuyển lần hai cho đơn đã trả (có `SaleOrderId`) bị xếp «đã khớp» (`pos_payment_reconcile_report_screen.dart` 108-116), không vào «Cần rà».
- Không có khớp tay vào đơn: chỉ có «Đánh dấu đã xử lý» kèm ghi chú. API `/complete` có nhưng app không gọi.

**TB13 [ĐỌC] «Đánh dấu đã xử lý» chỉ cần quyền `PosSell Edit`.**
- Chỗ lỗi: `PosPaymentGatewayController.cs` 239-249. Thu ngân bấm là khoản biến mất khỏi đối soát của quản lý (`CashReconcileController.cs` 230, 254).
- Chỉ lưu người sửa cuối, không có lịch sử.
- Ở app, nút trên màn cổng thanh toán (`pos_payment_gateway_settings_screen.dart` 1059-1061) không bị chặn theo quyền.

**TB14 [ĐỌC] Màn «Xác nhận CK» hiện «Không có đơn chờ xác nhận» khi mất mạng.**
- `listIntents` trả `[]` khi lỗi (`pos_payment_gateway_listener.dart:82`), nên màn không báo lỗi.

### Mất kết nối

**TB15 [ĐỌC] Màn bếp (KDS) trắng trơn sau một lần tải nền lỗi.**
- Khi SignalR rớt, KDS tải lại mỗi 8 giây. Một lần lỗi gán `_error` cả khi `silent` (`pos_kds_screen.dart` 974-979) và giấu toàn bộ phiếu (2241-2245); `flutter_pos` ở 2208.
- Sửa: giữ phiếu cũ, hiện dải nhỏ «Mất kết nối — dữ liệu lúc HH:mm».

**TB16 [ĐỌC] SignalR rớt nhưng API vẫn còn thì POS không có dấu hiệu gì.**
- Dải mất mạng chỉ theo API (`pos_offline_banner.dart:147`).
- Tiền lạ (không khớp đơn) đến lúc rớt chỉ được báo qua SignalR, không có thông báo lưu lại, nên thu ngân không bao giờ biết trừ khi mở báo cáo.
- Sửa: chấm trạng thái «thông báo trực tiếp» trên thanh trên; lưu thông báo hệ thống cho tiền lạ.

## 5. Lỗi mức Thấp

- **L1 [ĐỌC]** Câu đọc loa / thông báo in số tiền không định dạng («Nhận 300000 đồng») (`PosPaymentGatewayService.cs` 694, 705; `PosTingeePaidOrderService.cs` nhiều chỗ). Nên tách câu đọc và câu hiển thị.
- **L2 [ĐỌC]** `ExtractOrderIdFromContent` lấy từ đầu tiên bắt đầu bằng `HD/TV/DH/POS/TMP` (`TingeePaymentWebhookProvider.cs` 98-115).
  - Nội dung «HDBank chuyen tien…» cho mã «HDBank»; lệnh mồ côi mang số đơn «HDBank» và loa đọc «đơn HDBank».
  - Nội dung không có dấu cách dài ≤ 40 ký tự bị lấy nguyên chuỗi làm mã.
- **L3 [ĐỌC]** Sự kiện «tiền ra» (`debit`) ghi audit trước khi kiểm chữ ký (364-372), nên ai cũng làm phình bảng `PosPaymentWebhookEvents` được.
- **L4 [ĐỌC]** `RawWebhookJson` cắt 2000 ký tự (659, 683). Bản bị cắt bóc không ra số tiền, nên báo cáo dùng số cần thu thay cho số thật nhận (`ReceivedAmountOf` 317-331).
- **L5 [ĐỌC]** Loa: `money` đọc bằng `NumberStyles.Any` + Invariant (`MomoSpeakerWebhookProvider.cs` 31-34). «2.000» sẽ ra 2 đồng (nghi; dữ liệu thật hiện là «2000»).
- **L6 [ĐỌC]** Khớp sự kiện theo tên bàn (`pos_sell_screen.dart` 1386-1395) không xét chi nhánh: hai chi nhánh cùng nhãn «Khu A · Bàn 1» có thể khớp nhầm khi tab chưa có `draftOrderId`.
- **L7 [ĐỌC]** «Tự in» khi CK bỏ qua chip «In hóa đơn» (14085-14086). Cửa hàng không dùng bill giấy cũng bị in; nên có thiết lập riêng.
- **L8 [ĐỌC]** Thu ngân bấm tay trước webhook thì webhook vẫn gửi `saleCompleted` + thông báo hệ thống lần nữa (`PosTingeePaidOrderService.cs` 300-310). Chỉ trùng thông báo.
- **L9 [ĐỌC]** Màn «Xác nhận CK» in `confirmedAt.substring(0,16)`, tức giờ UTC thô (lệch 7 giờ, còn chữ «T») (`pos_transfer_confirm_screen.dart` 145-146).
- **L10 [ĐỌC]** `TransferReview.Apply` (46-50): nội dung gần 500 ký tự thì phần đánh dấu bị cắt. API báo thành công nhưng khoản vẫn «chưa xử lý». Nội dung CK do khách gõ được lưu nguyên, nên khách có thể ghi sẵn chuỗi `#XL:` nếu ngân hàng giữ ký tự `#` (nghi).
- **L11 [ĐỌC]** Một đơn có thể có 2 lệnh: theo mã TMP trước khi lưu, và theo mã có đuôi sau khi lưu. Lệnh TMP nằm lại «Đang chờ», làm số đếm báo cáo cao hơn thực tế.

## 6. Order QR tại bàn và đơn online

Tất cả các mục dưới đây là [ĐỌC]. Dòng trong `PosQrTableOrderController.cs` (gọi tắt «QR»), trừ khi ghi file khác.

**Luồng:**
- Khách mở `/o/{token}` → `GetMenu`. Bàn đang có nháp thì trang dựng «hóa đơn tạm», tính số phải trả bằng `QrOrderTaxHelper`, rồi **mỗi lần tải lại** ghi / gia hạn lệnh chờ Tingee (2285-2300, 2364-2370).
- `Submit` tại bàn gộp món vào phiên bàn, giữ tồn, tính lại `Total`, in bếp, ghi lệnh chờ, phát `qrOrder`.
- `SubmitOnlineAsync` tạo nháp «QR online». Có Tingee thì trả QR; không có thì tự xác nhận / tự COD theo thiết lập.
- Tiền về đi đúng luồng mục 2.

### Cao

**QR1. Trang khách thu VAT nhưng đơn không lưu VAT: loa đọc «Khách chuyển DƯ» đúng bằng tiền VAT.**
- Ba chỗ không khớp nhau:
  - Hóa đơn, QR và lệnh chờ trên trang khách có cộng VAT (2299-2300, 2369).
  - `Submit` không ghi `VatAmount` (526-535).
  - Lúc tiền về, `orderDue = PayableTotal` không có VAT (`PosTingeePaidOrderService.cs:200`), nên nhánh «DƯ» chạy (313-314).
- Tái hiện:
  1. VAT `order_total` 8%. Khách gọi món 100k, QR hiện 108k.
  2. Khách chuyển 108k.
  3. Loa đọc «DƯ 8000 — trả lại khách». Hóa đơn điện tử thiếu VAT.
- Nhánh `fix/t2-audit` (C4) đã tính VAT lúc hoàn tất nháp. **Câu «DƯ» ở `FulfillCoreAsync` vẫn tính theo `PayableTotal` cũ**, nên vẫn cần sửa.
- Sửa: một hàm máy chủ duy nhất tính «số phải trả của nháp», dùng chung cho hóa đơn khách, lệnh chờ và Fulfill.

**QR2. Số tiền trên QR khách bỏ qua phụ thu, voucher, điểm; `Submit` còn làm mất voucher / điểm thu ngân đã áp.**
- Hóa đơn khách = Σ dòng − giảm giá (2282-2284). `Submit` tính lại `Total = Σ LineTotal − Discount` (526-527).
- Bàn có phụ thu 10%, khách trả đúng số trên QR:
  - Webhook không coi là thiếu, vì bằng số của lệnh.
  - Fulfill thấy thiếu so với đơn nên trả `null` (203-204). Loa đọc «Đã nhận chuyển khoản» màu xanh, đơn vẫn nháp.
  - 3 giây sau trang khách tạo **lệnh chờ mới** (`UpsertWaitingIntentAsync` chỉ tìm lệnh `Waiting`, 100-104) và vẫn hiện «chưa thanh toán», nên khách dễ chuyển lần hai.
- Sửa: như QR1; `Submit` chỉ cộng phần chênh vào `Total`.

**QR3. Bàn nhận từ lịch đặt có cọc: QR đòi đủ tiền và cọc bị ghi đè.**
- Nháp có `PaidAmount = cọc` (`PosSellIndustryController.Reservations.cs:1033`), nhưng QR không trừ.
- `TryCompletePaidDraftAsync` ghi đè `PaidAmount = paid` (`PosOnlineOrderHelper.cs:179`).
- Ví dụ: cọc 200k, bill 1M, khách chuyển 1M → khách trả thừa 200k, không có cảnh báo, sổ quỹ ngân hàng lệch.
- Sửa: QR = phải trả − đã trả; Fulfill cộng dồn vào `PaidAmount`.

**QR4. Đơn online có Tingee bị tự hoàn tất COD khi thu ngân bấm «Xác nhận».**
- `Submit` có chặn khi Tingee bật (2024: `autoConfirm && !tingeeOn`). Nút xác nhận tay gọi `ApplyOnlineConfirmSideEffectsAsync` (1346-1364) thì không kiểm, nên `OnlineAutoPay` hoàn tất COD với `PaidAmount = 0` (1790-1794). Đã kiểm lại mã.
- Trang khách thấy «Đã thanh toán» (`GuestPayStatus`: `paid = Completed`, 746). Màn POS hiện chip «Đã thanh toán» (`isPaid`, 1752).
- Nếu khách vẫn chuyển khoản: Fulfill bỏ kiểm «đã thu tiền mặt» với đơn online (`!online`, `PosTingeePaidOrderService.cs:254`), đánh lệnh `Completed` mà không ghi phiếu thu.
- Lúc giao, `CollectCodOnDeliveredAsync` lại thu tiền mặt đủ, nên thu hai lần.
- Sửa:
  - Không tự COD khi Tingee bật.
  - Fulfill với đơn đã hoàn tất mà `PaidAmount < phải trả` thì ghi phiếu thu và cập nhật `PaidAmount`.
  - Tách «hoàn tất» khỏi «đã trả tiền».

**QR5. Trang khách gửi lại sau lỗi mạng tạo món / đơn trùng.**
- `clientRequestId` sinh mới mỗi lần bấm gửi (`wwwroot/qr-order.html:1978`; đã kiểm lại).
- Lỗi mạng hoặc nginx trả 502/504 HTML (cắt 60 giây) thì trang báo «gửi lại» và giữ giỏ (1991-1994, 2028-2030). Gặp HTML thì còn hiện nguyên đoạn HTML thô.
- Lần đầu máy chủ đã ghi rồi, nên gửi lại làm nhân đôi món và phiếu bếp. Chống trùng phía máy chủ (185-192) không có dịp dùng.
- Sửa: mã yêu cầu theo nội dung giỏ, giữ tới khi thành công; nhận diện trả HTML thì hiện câu tiếng Việt.

### Trung bình

- **QR6** Gộp vào dòng sẵn có rồi in bếp:
  - Đặt `KitchenSentQty = Line.Qty` (468, 501-503) trong khi phiếu chỉ in phần khách vừa gọi (2550, 2590).
  - Món thu ngân chưa báo bếp bị đánh dấu «đã báo» mà không ra phiếu.
- **QR7** Gộp dòng không so giá / giảm giá (454-459): món thu ngân đã tặng 0 đ hoặc sửa giá tay thì khách gọi thêm cũng ăn theo giá đó.
- **QR8** Đơn đặt trước ngoài giờ bị tự hủy sau `AutoCancelHours`, trước khi quán mở cửa (`PosQrMaintenanceBackgroundService.cs` 70-80). Khách không được báo.
- **QR9** (nghi) Hủy đơn online nháp không giành trạng thái (1241-1254, Maintenance 134-159).
  - Tiền Tingee về và hoàn tất đơn giữa lúc nạp và lúc lưu thì đơn `Completed` bị đè thành `Cancelled`, kho đã trừ, phiếu thu còn.
  - Sửa: `ExecuteUpdate … WHERE Status == Draft`.
- **QR10** Tra cứu đơn theo SĐT (`GuestMyOrders` 1686-1715) chỉ giới hạn theo token + SĐT, không theo IP. Dò được tên, địa chỉ, món của khách khác.
- **QR11** Chi nhánh:
  - `ListOnlineOrders` không qua `ApplyBranchScope` (1131-1163). Đổi trạng thái / hoàn tất / xóa không kiểm chi nhánh.
  - Các sự kiện vẫn thiếu `branchId`: `qrOnlineOrder` (2038), `qrOnlineStatus` (1416, 1553), `qrOnlineDeleted` (1650), `saleCompleted` (1505 và Tingee), `draftCancelled`, và `tingeePaymentConfirmed` của Tingee (TB3).
- **QR12** `GetMenu` tạo lệnh chờ ngay khi khách **chỉ xem thực đơn** (2364-2370).
  - Khi loa MoMo tự khớp theo số tiền, một khoản cùng số tiền ở quầy có thể chốt và đóng nhầm bàn này.
  - Cộng thêm TB2: các lệnh này không bao giờ hết hạn.

### Thấp

- **QR13** Đơn online bật tự xác nhận + Tingee: in bếp trước khi khách trả (2012-2022). Khách bỏ ngang thì bếp vẫn làm.
- **QR14** «Tra cứu đơn» mời chuyển khoản cho đơn đặt ngoài giờ không có lệnh chờ (1721-1725). Tiền về thành tiền lạ.
- **QR15** Máy thu ngân phân loại câu Tingee sai (`pos_qr_order_voice.dart` 517-519): các câu «DƯ», «ĐÃ HỦY», «ĐÃ THU TIỀN MẶT», «tách hóa đơn», «chuyển trùng» đều hiện tiêu đề xanh «Đã thanh toán».
- **QR16** `GuestPayStatus` (737) không chặn token bàn A ghi lệnh chờ cho đơn bàn B (cần biết `orderId`).
- **QR17** Link bàn cũ sau chuyển / gộp bàn:
  - Bị `RequireOpenSession` chặn (134-152).
  - Gộp nhiều bàn ghi đè `MovedFromResourceId` (`PosSellIndustryController.FloorOps.cs:869`), nên chỉ bàn nguồn cuối được chuyển hướng.
- **QR18** Lặt vặt:
  - Gửi quá 20 dòng bị cắt im lặng (340).
  - `ConfirmQrPaid` báo `order.Total`, thiếu VAT / phụ thu (711).
  - `flutter_client/web/qr-order.html` là bản cũ hơn `wwwroot` (nginx production đưa `/o/` sang API nên ít ảnh hưởng).

**Rà thấy ổn:**
- Chống trùng phía máy chủ khi trùng mã yêu cầu.
- Hai khách cùng gửi vào một bàn (RepeatableRead + thử lại).
- Giờ nhận đơn online theo giờ Việt Nam.
- Món hết hàng / khóa bị chặn ở `Submit`.
- Thu ngân thêm món sau khi khách quét QR thì Fulfill không tự hoàn tất thiếu tiền (nhưng app vẫn có thể tự chốt — TB4).

## 7. Đã có ở báo cáo khác (không lặp lại)

| Lỗi | Ở đâu |
|---|---|
| Màn khách: «đã nhận CK» bị ghi đè sau 50 ms; tiền quầy khác hiện lên màn khách quầy này; câu cho thu ngân lên màn khách; QR trên link web là SVG; số tiền to khác QR khi trả nhiều lần | `man-phu-khach-20261213.md` C1–C5 |
| Hoàn tất nháp ngoài màn bán mất VAT (Tingee) | `t2-audit` C4 (đã sửa ở nhánh) |
| Tingee / online tự hoàn tất không kiểm tồn theo chi nhánh | `t2-audit` K5 (đã sửa ở nhánh) |
| Sự kiện loa QR (gọi món, gọi thanh toán, đơn online…) thiếu `branchId` | `t2-audit` S4 (đã sửa ở nhánh; **Tingee chưa** — xem TB3) |
| Tab bàn không kéo món QR mới → lưu sau 409 | `t2-audit` TB8 |
| SignalR: `connect` khi đang kết nối; báo «đã kết nối» trước khi vào nhóm | `t2-audit` L4, S12 (đã sửa ở nhánh) |
| Màn đơn online QR không tự tải lại sau mất mạng; dải mất mạng đẩy bố cục | `t2-audit` L15, L2 |
| Đổi tài khoản ngân hàng không nạp lại nguồn thanh toán | `t2-audit` S6 (đã sửa ở nhánh) |

## 8. Đề xuất thứ tự sửa

1. **Đợt 1 — tiền và an toàn (máy chủ + app, có test PG):**
   - C1: khóa loa; lệnh mồ côi chưa xác thực không mang mã đơn. Phần nạp khóa vào firmware nhờ phiên loa MoMo.
   - C2: hết lượt vẫn lập lệnh.
   - C3: cộng dồn chuyển bù.
   - C4: nhận ra chuyển trùng.
   - TB1: chỉ mục duy nhất.
   - TB2: hủy / hết hạn lệnh chờ.
   - TB4: cờ `autoCompleted` trong sự kiện.
2. **Đợt 2 — in và mất kết nối:**
   - C5: `flutter_pos` in khi đã tự chốt.
   - C6: chỉ máy tạo lệnh tự chốt và in.
   - TB6, TB7, TB8, TB9, TB15, TB16.
3. **Đợt 3 — đối soát:**
   - TB12: lọc theo giờ nhận và ngày kinh doanh, lọc chi nhánh, khớp tay vào đơn, xếp «chuyển trùng» vào cần rà.
   - TB13: quyền và lịch sử đánh dấu.
   - TB14, các mục Thấp.
4. **Order QR / đơn online:**
   - QR1–QR3: một hàm «số phải trả của nháp».
   - QR4: không tự COD khi bật Tingee.
   - QR5: mã yêu cầu bền khi gửi lại.
   - Sau đó QR6–QR12.

Nhánh `fix/t2-audit` và `fix/customer-display-audit` đụng cùng các file (`PosPaymentGatewayService`, `pos_sell_screen.dart`, listener). Nên gộp `fix/t2-audit` trước rồi mới sửa trên nền đó.
