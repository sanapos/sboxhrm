# Phân tích: video quảng cáo SBOX HRM trên Facebook và TikTok

*14/11/2026, dựa trên kho video trong `dist/promo-hrm` và trang `sboxhrm.com`.*

## 1. Kết luận nhanh

- **Kho video đã đủ về số lượng nhưng chưa ở dạng chạy quảng cáo.** Có 1 bản giới thiệu 90 giây, 5 video theo ngành, 5 video ngắn dọc. Tất cả là đồ họa chuyển động kèm giọng máy đọc, không có người thật. Video ngành chỉ có bản ngang 16:9.
- **3 việc sửa nhanh, tận dụng pipeline sẵn có:** dời phụ đề ra khỏi vùng bị giao diện che, cắt bản 15–30 giây với 3 câu mở khác nhau cho mỗi ý, xuất thêm khổ 4:5 cho bảng tin Facebook.
- **2 việc làm video ra chất "chuyên nghiệp" thật:** thay giọng edge-tts bằng giọng người, và thêm cảnh người thật (chủ quán / kế toán nói 3–5 giây đầu). TikTok ưu tiên phân phối video trông như nội dung thường, không giống quảng cáo dựng sẵn.
- **Chặn trước khi chi tiền:** web chưa có Meta Pixel / TikTok Pixel và chưa ghi sự kiện "đăng ký doanh nghiệp". Không có tín hiệu này thì cả hai nền tảng không tối ưu được theo khách đăng ký, chỉ tối ưu được theo lượt xem / lượt bấm.

## 2. Hiện trạng kho video

| Video | Độ dài | Khổ | Ghi chú |
|---|---|---|---|
| Giới thiệu tổng (`SBOX-HRM-gioi-thieu-90s`, `-doc-9x16`) | 90s | 16:9 + 9:16 | 14 tính năng liên tiếp, quá dài cho quảng cáo, hợp ghim đầu trang / YouTube |
| Trước – sau (`truoc-sau`) | 27s | 16:9 + 9:16 | Ý mạnh nhất cho quảng cáo: so sánh trực quan, độ dài vừa |
| Hướng dẫn ZKTeco (`huong-dan-ZKTeco`) | 69s | 16:9 | Đúng nỗi đau cụ thể, hợp nhóm khách đã có máy |
| Nhà máy / Nhà hàng – cà phê / Chuỗi | 46–48s | 16:9 | Chưa có bản dọc; bảng tin di động hiển thị 16:9 rất nhỏ |
| 5 video ngắn (`shorts/`) | 15–24s | 9:16 | Chấm hộ, ZKTeco, đơn từ, phiếu lương, nhiều chi nhánh; đúng độ dài, câu mở là câu hỏi nỗi đau |

**Điểm mạnh nên giữ:** pipeline tự động (đổi câu → giọng → dựng lại trong vài phút), ảnh màn thật của app, phụ đề chạy theo chữ, nhạc tự tổng hợp nên không dính bản quyền, mỗi ngành có kịch bản riêng.

## 3. Đối chiếu với chuẩn quảng cáo Facebook / TikTok

1. **Không có người thật.** 100% đồ họa + ảnh stock. Trên TikTok, video dựng kiểu "slide quảng cáo" bị lướt nhanh; video có mặt người nói thẳng vào camera, quay bằng điện thoại thường giữ người xem tốt hơn. Phần mềm B2B càng cần mặt người để tạo tin cậy.
2. **Giọng máy đọc (edge-tts HoaiMy).** Người dùng mạng xã hội Việt nhận ra ngay giọng này, gắn với video "reup" chất lượng thấp → giảm độ tin cậy, nhất là với chủ doanh nghiệp. Pipeline đã nhận file mp3 theo từng khóa câu, nên chỉ cần thu giọng người thật theo `script.txt` rồi chạy lại `timeline.py`.
3. **3 giây đầu còn chậm.** Bản 9:16 tổng mở bằng chữ "Chủ doanh nghiệp ơi!" trên ảnh mờ, tới giây thứ 2–3 mới có xung đột. Short "chấm hộ" làm tốt hơn (thông báo "Lan chấm giùm Hà · 07:59" bật ra ngay). Quy tắc: khung đầu tiên đã phải có tình huống hoặc con số.
4. **Phụ đề nằm trong vùng bị che.** Phụ đề đang ở ~77% chiều cao (y ≈ 1480/1920). Meta Reels khuyến nghị để trống 35% dưới đáy; TikTok che khoảng 400–480px dưới cùng (tên tài khoản, mô tả, nút CTA) và cột nút bên phải. → Phụ đề phải lên khoảng 60–65% chiều cao.
5. **Sai khổ cho từng vị trí.** 16:9 trên bảng tin Facebook điện thoại chỉ chiếm ~1/3 màn hình. Bảng tin nên dùng 4:5 (1080×1350), Reels / Stories / TikTok dùng 9:16.
6. **CTA chung chung, không có lý do hành động ngay.** "Dùng thử miễn phí tại sboxhrm.com" bắt người xem tự gõ địa chỉ. Quảng cáo đã có nút CTA của nền tảng, nên câu kết nên là lời hứa cụ thể: *"Để lại số điện thoại — SBOX cài đặt và nhập nhân viên giúp anh chị miễn phí"* (chỉ nói nếu đội hỗ trợ làm được thật).
7. **Thiếu bằng chứng xã hội.** Không có số khách hàng, logo khách, câu nói của chủ quán thật, số liệu "tiết kiệm X giờ". Đây là yếu tố chuyển đổi mạnh nhất ở tầng cuối phễu.
8. **Một vài câu khẳng định tuyệt đối** ("Chấm hộ là không được!", "chặn tận gốc"). Quảng cáo dễ bị khiếu nại / bị hỏi bằng chứng; nên đổi thành mô tả cơ chế: "khuôn mặt + đúng WiFi cửa hàng mới chấm được".

## 4. Facebook khác TikTok thế nào với phần mềm HRM

| | Facebook / Instagram | TikTok |
|---|---|---|
| Ai đang ở đó | Chủ doanh nghiệp 30–55 tuổi, kế toán, nhóm hội "chủ quán", "kế toán – nhân sự" | Chủ quán F&B / bán lẻ trẻ, quản lý ca, nhân viên văn phòng 22–35 |
| Vai trò trong phễu | Chuyển đổi chính: Lead Ads, tin nhắn, đăng ký | Nhận biết + kéo lượt xem rẻ; chuyển đổi kém hơn với B2B |
| Phong cách thắng | Demo rõ ràng, trước–sau, lời chứng thực, 4:5 có phụ đề (nhiều người xem tắt tiếng) | Nội dung trông như video thường: người nói, mẹo, tình huống hài, xu hướng; luôn bật tiếng |
| Độ dài nên dùng | 15–30s (Reels), 30–60s (bảng tin, demo) | 15–34s |
| Dạng quảng cáo nên thử | Lead Ads (form tức thì: tên, SĐT, số nhân viên, ngành), Click-to-Messenger | Spark Ads (đẩy bài đăng tự nhiên của kênh), Lead Generation |
| Nhắm đối tượng | Để rộng + để video tự lọc người xem (Advantage+); thêm tệp tương tự từ khách cũ | Rộng theo độ tuổi + quốc gia; video là bộ lọc chính |

**Khuyến nghị:** Facebook là kênh chính để ra khách đăng ký; TikTok xây kênh tự nhiên trước (chuỗi "mẹo nhân sự cho chủ quán"), bài nào lên tốt thì đẩy bằng Spark Ads.

## 5. Chuẩn kỹ thuật

| Mục | Facebook Reels / Stories | Facebook bảng tin | TikTok |
|---|---|---|---|
| Khổ | 9:16, 1080×1920 | 4:5, 1080×1350 | 9:16, 1080×1920 |
| Vùng an toàn | Trống 14% trên, 35% dưới, 6% hai bên | Gần như toàn khung | Trống ~150px trên, ~450px dưới, ~140px bên phải |
| Phụ đề | Bắt buộc (đốt cứng vào hình) | Bắt buộc | Nên có |
| Âm lượng | −14 LUFS (pipeline đang dùng, giữ nguyên) | | |
| Khung đầu | Phải tự đứng được như ảnh bìa: chữ to nêu nỗi đau + mặt người hoặc màn app | | |

## 6. Khung kịch bản cho mỗi video quảng cáo 15–30 giây

1. **0–3s Câu mở:** một tình huống / con số / câu hỏi đúng nỗi đau, có hình động ngay khung đầu.
2. **3–8s Khuấy nỗi đau:** hậu quả cụ thể (mất 3 ngày cộng công, nhân viên khiếu nại, trả lương cho người vắng).
3. **8–22s Giải pháp:** 1 tính năng duy nhất, quay màn app thật, 2–3 bước.
4. **22–27s Bằng chứng:** con số hoặc câu nói của khách thật.
5. **27–30s CTA:** lời hứa cụ thể + hotline.

Mỗi video **một ý**. Bản 90s nói 14 ý là để giới thiệu, không phải để chạy quảng cáo.

### Câu mở đề xuất (chỉ dùng tính năng có trong `landing-guide.json`)

| # | Câu mở | Tính năng phía sau |
|---|---|---|
| 1 | "Cuối tháng rồi — ai còn ngồi cộng công bằng Excel?" | Bảng lương tự tính |
| 2 | "Lan bấm chấm công giùm Hà lúc 7 giờ 59…" (dựng như tin nhắn) | Khuôn mặt + WiFi / GPS |
| 3 | "Máy chấm công ZKTeco mà tháng nào cũng phải cắm USB?" | Chấm qua Internet, gửi bù khi mất mạng |
| 4 | "Đừng mua máy chấm công vội — xem cái này trước." | Chấm công trên điện thoại |
| 5 | "Nhân viên hỏi: sao lương em thiếu 2 tiếng tăng ca?" | Phiếu lương trên app |
| 6 | "Ca đêm 22 giờ tới 6 giờ sáng — phần mềm của bạn tính thành 2 công?" | Ca qua ngày ghép đúng 1 công |
| 7 | "Quán 12 nhân viên, tuần nào cũng có người xin đổi ca." | Đổi ca trên app, quản lý duyệt |
| 8 | "5 chi nhánh, 5 file chấm công. Hôm nay ai vắng?" | Xem tập trung cả chuỗi |
| 9 | "7 giờ sáng, điện thoại chủ quán nhận tin: hôm qua 3 người trễ." | Bản tin trợ lý AI |
| 10 | "Nhân viên thị trường báo đang ở chỗ khách — kiểm chứng sao?" | Chấm công tại điểm, có ảnh + vị trí |
| 11 | "Sắp Tết — công cả năm chốt kịp chưa?" (Tết 2027: 06/02) | Bảng công, ngày lễ hệ số. **Không** hứa lương tháng 13 / quyết toán thuế năm: kho hướng dẫn chưa có mục này |

## 7. Bộ video đợt 1 (đề xuất)

**4 ý × 3 câu mở × 2 khổ = 24 file**, dựng từ cảnh đã có:

| Ý | Tầng phễu | Nguồn cảnh có sẵn |
|---|---|---|
| Chấm hộ / chấm trên điện thoại | Đầu phễu | short `chamho` + cảnh `face` |
| ZKTeco khỏi cắm USB | Giữa phễu (khách đã có máy) | `more/zk` rút còn 30s |
| Trước – sau tính lương | Giữa phễu | `more/truocsau` |
| Quán ăn / cà phê xếp ca | Đầu → giữa phễu | `more/nhahang` dựng lại bản dọc |

**Bổ sung cần người dùng quay (điện thoại, 1–2 buổi):**
- 3–4 câu mở có mặt người: chủ quán / kế toán nói thẳng vào camera 3–5 giây, ghép vào trước phần đồ họa.
- 1–2 lời chứng thực của khách thật (xin phép bằng văn bản). Dùng cho nhóm cuối phễu: người đã xem ≥50% video hoặc đã vào web.
- Thu giọng người cho toàn bộ `script.txt` (1 người, khoảng 30 phút).

**Sửa trong pipeline:**
1. `stage_916.html` / CSS phụ đề: dời `#cap` lên ~62% chiều cao; thêm lớp vạch vùng an toàn vào `stills.sh` để soát.
2. Thêm khổ 4:5: biến thể `PORT` như bản 9:16 (VW=1080, VH=1350).
3. `shorts.py` đã ghép câu mở `h_*` + cảnh: mở rộng để sinh 3 câu mở cho mỗi ý.
4. Khung cuối: hotline + "Tư vấn cài đặt miễn phí" thay vì chỉ địa chỉ web.

## 8. Đo lường — cần làm trước khi chạy tiền

Hiện `flutter_client/web/home.html` chỉ nạp Google Analytics (`injectGtag`). Không có:
- **Meta Pixel + Conversions API**, **TikTok Pixel + Events API**.
- **Sự kiện chuyển đổi** khi đăng ký doanh nghiệp thành công (trang đăng ký nằm trong app Flutter, không phải trang tĩnh).

Đề xuất: bắn sự kiện `CompleteRegistration` / `Lead` ở phía máy chủ (API) khi tạo doanh nghiệp xong, kèm `event_id` để khử trùng với Pixel phía trình duyệt; gắn UTM theo từng video để biết video nào ra khách. Nếu chạy Lead Ads (form trên Facebook / TikTok) thì khách không qua web: cần người gọi lại trong ngày, và nên nối form về CRM / Zalo.

## 9. Ngân sách thử và chỉ số theo dõi

*Số liệu dưới đây là mức tham khảo thường gặp ở thị trường Việt Nam, phải đo lại sau tuần đầu.*

- **Giai đoạn thử 14 ngày:** Facebook ~500.000đ/ngày, TikTok ~500.000đ/ngày (TikTok yêu cầu tối thiểu khoảng 20 USD/ngày cho mỗi nhóm quảng cáo). Tổng khoảng 14 triệu đồng.
- Mỗi nhóm 3–5 video; sau 3–4 ngày tắt video kém, giữ video tốt và làm thêm biến thể câu mở cho nó.

| Chỉ số | Ý nghĩa | Mức nên đạt |
|---|---|---|
| Tỷ lệ xem 3 giây / lượt hiển thị | Câu mở có giữ người không | ≥ 25–30% |
| Tỷ lệ xem hết 15 giây | Thân video có giữ người không | ≥ 10–15% |
| CTR (bấm liên kết) | Lời hứa / CTA có đủ hấp dẫn không | ≥ 0,8–1% |
| Chi phí / khách để lại SĐT | Hiệu quả chung | Đặt ngưỡng sau tuần đầu, so với giá trị 1 khách trả phí |

Câu mở kém → thay câu mở. Giữ người tốt nhưng ít bấm → sửa CTA / lời hứa. Bấm nhiều nhưng ít đăng ký → vấn đề nằm ở trang đích hoặc form.

## 10. Rủi ro chính sách / pháp lý cần rà

- **Luật Quảng cáo (bản sửa đổi có hiệu lực 2026):** tránh "nhất / duy nhất / tuyệt đối / chặn tận gốc" khi không có bằng chứng. Nếu thuê KOC/KOL đọc quảng cáo thì người đó phải ghi rõ là quảng cáo. Nên nhờ người am hiểu luật rà lại câu chữ trước đợt chạy lớn.
- **"Miễn phí":** phải đúng với gói dùng thử thật (thời hạn, giới hạn). Câu chữ cần khớp với trang đăng ký.
- **Dữ liệu khuôn mặt / vị trí:** là dữ liệu cá nhân nhạy cảm theo luật bảo vệ dữ liệu cá nhân. Cảnh quét mặt trong video nên dùng diễn viên / nhân viên đã đồng ý. Trang đích nên có mục giải thích dữ liệu khuôn mặt được lưu và dùng thế nào.
- **Ảnh stock (Pexels):** được dùng thương mại; tránh ảnh có logo hãng khác (bẫy đã gặp ở video POS).
- **Gắn nhãn AI:** đồ họa + giọng tổng hợp hiện không phải "người thật giả lập" nên rủi ro thấp. Nếu sau này dùng người dẫn / giọng AI giống người thật thì bật nhãn nội dung AI trên TikTok và Meta.
- **Nhạc:** nhạc tự tổng hợp là an toàn. Trên TikTok, nếu dùng nhạc xu hướng thì chỉ lấy trong thư viện nhạc thương mại (Commercial Music Library).

## 11. Lộ trình 4 tuần

| Tuần | Việc |
|---|---|
| 1 | Lắp Pixel / CAPI + sự kiện đăng ký; sửa vùng an toàn phụ đề; xuất 4:5; dựng 24 file đợt 1 bằng giọng hiện có; người dùng quay câu mở có mặt người + thu giọng |
| 2 | Chạy thử 14 ngày trên cả hai nền tảng; mở kênh TikTok tự nhiên, đăng 1 video/ngày từ kho short |
| 3 | Đọc chỉ số, tắt video kém; làm lại 2 ý tốt nhất bằng giọng người + mặt người; thêm video chứng thực cho nhóm cuối phễu |
| 4 | Dồn ngân sách vào 2–3 video thắng; làm loạt "sắp Tết – chốt công cuối năm" chạy từ đầu tháng 12 |
