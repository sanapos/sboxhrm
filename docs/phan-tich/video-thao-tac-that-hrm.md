# Bộ video hướng dẫn SBOX HRM «thao tác thật» trên dữ liệu mẫu

*Phân tích ngày 15/11/2026. Số liệu lấy từ mã nguồn và từ bộ video đã làm ở `dist/guide-hrm`.*

---

## 1. Hiện trạng: đã có bộ 10 video, nhưng là ảnh tĩnh

Ngày 14/11/2026 đã làm xong bộ 10 video HRM (tổng 31 phút 50 giây, mỗi video có bản ngang và bản dọc 9:16,
nằm ở `E:\video sbox`). Cách làm của bộ này:

- Mỗi cảnh là **một ảnh màn chụp tĩnh**, dựng từ test widget (`flutter_client/test/guide_shots`) với API giả.
- Video tự vẽ khung sáng, số ①②③, vòng chạm và zoom theo lời đọc.
- Lời thoại bám giáo trình `landing-guide.json` (47 bài HRM).

So với yêu cầu «chi tiết, đúng hình ảnh thao tác, có dữ liệu mẫu», bộ cũ hụt ba chỗ:

| Hụt | Biểu hiện trong video đã giao |
|---|---|
| **Không có thao tác** | Người xem chỉ thấy màn đã điền sẵn. Không thấy bấm nút → hộp thoại mở → gõ chữ → bấm Lưu → dòng mới hiện ra trong danh sách. Người mới dùng không biết đi từ màn này sang màn kia bằng cách nào. |
| **Dữ liệu không xuyên suốt** | Mỗi test tự bịa dữ liệu riêng. Ngay trong video 6, cảnh đầu là Ngô Thanh Tâm, Lê Văn Minh, Phạm Thị Hoa; vài cảnh sau đã là Trần Minh Khoa, Nguyễn Văn An, Nguyễn Thị Hồng. Người xem thấy như hai công ty khác nhau. |
| **Không có mạch nghiệp vụ** | Nhân viên tạo ở video 1 không xuất hiện trong lịch ở video 2, cũng không có trong bảng lương ở video 7. Không chứng minh được «chấm công → tự ra lương». |

Bộ cũ vẫn dùng tốt làm **video giới thiệu nhanh** từng nhóm chức năng. Bộ mới bên dưới là **video học thao tác**.

---

## 2. Cách làm đề xuất: quay app thật, do máy điều khiển

Quay chính phần mềm SBOX HRM (bản web, cùng mã nguồn Flutter với app) chạy trên **API QA riêng** với **một công ty mẫu
dựng riêng cho video**. Chuột và bàn phím do script Playwright điều khiển theo kịch bản, không quay tay.

```
dữ liệu mẫu (snapshot DB) ──► API QA cổng riêng ──► bản web QA 1920×1080
                                                          │
kịch bản thao tác (mỗi video một tệp) ──► Playwright ──────┤
                                                          ▼
                                   khung hình + nhật ký thao tác (thời điểm, toạ độ)
                                                          │
giọng đọc edge-tts (mốc từng chữ) ──► khung dựng HTML (con trỏ, vòng chạm, zoom, phụ đề) ──► mp4
```

Vì sao để máy điều khiển thay vì quay tay:

- **Quay lại được bất cứ lúc nào.** Giao diện đổi (việc xảy ra hằng tuần) thì khôi phục DB và chạy lại kịch bản,
  không phải quay tay lại.
- **Không lỗi tay**: không gõ sai, không rê chuột lung tung, không lộ tài khoản thật.
- **Có nhật ký thao tác** (giây thứ mấy bấm vào đâu) → khung dựng tự vẽ con trỏ đẹp, vòng chạm, zoom vào ô đang gõ,
  và khớp đúng câu đọc. Khung dựng của bộ cũ (`at('khóa','cụm từ')`) dùng lại được.

### 2.1 Công ty mẫu dành riêng cho video

**Không dùng nguyên bộ cài mẫu hiện có** (`POST /api/SampleData/seed`). Bộ đó làm cho khách thử phần mềm, lên hình thì lộ:

- Tên xếp theo bảng chữ cái An, Bình, Cường, Dung, Em, **«Fương»** (sai chính tả), Giang, Hạnh…
- Số điện thoại `0901000001` … `0901000010`, email `@demo.local`, máy chấm công tên «Máy chấm công Demo».
- Chỉ 15 ngày chấm công, chỉ có ca sáng. Không có phụ cấp, bảo hiểm, KPI, tài sản, chi nhánh thứ hai,
  không có tháng nào đã chốt lương → các màn báo cáo, bảng lương lên hình rất trống.

Đề xuất viết **script dựng công ty mẫu riêng** (gọi API như người dùng thật, không chèn thẳng DB, để dữ liệu đi qua đúng
nghiệp vụ):

| Mục | Nội dung |
|---|---|
| Công ty | Một tên dễ nhớ, cùng tên ở mọi video (ví dụ «Công ty TNHH Thời Trang An Phát» — 1 xưởng may + 2 cửa hàng: đủ ca hành chính, ca xoay, lương sản phẩm). Cần người dùng chốt. |
| Nhân sự | ~20 người tên thật thường gặp, đủ nam/nữ, 4 phòng ban, 2 chi nhánh, chức vụ, ảnh đại diện (ảnh minh hoạ có bản quyền dùng được). |
| Ca | Ca hành chính, ca sáng / chiều cửa hàng, ca qua đêm cho bảo vệ. |
| Lương | Lương tháng, lương ngày, lương giờ, lương sản phẩm; phụ cấp ăn trưa / xăng xe / chuyên cần; BHXH, thuế TNCN. |
| Dữ liệu tháng trước | **Đủ 1 tháng đã chốt lương** (để video báo cáo, phiếu lương có số thật). |
| Dữ liệu tháng này | Đang chạy dở: vài người đi trễ, quên chấm, xin nghỉ đang chờ duyệt, tăng ca, ứng lương, phiếu phạt — đúng các tình huống video cần xử lý. |

Sau khi dựng xong: **chụp snapshot DB** (`pg_dump`). Trước mỗi lần quay, khôi phục snapshot → mọi video bắt đầu
từ đúng một trạng thái, quay lại không lệch số.

Lưu ý ngày tháng: dữ liệu gắn với «hôm nay». Script dựng phải tính ngày theo ngày quay, không ghi cứng, nếu không quay
lại tuần sau thì lịch, bảng công bị trống.

### 2.2 Kịch bản thao tác

Mỗi video một tệp, mỗi câu thoại ứng với một đoạn thao tác:

```js
{ say: 'b3', text: 'Bấm «Thêm nhân viên», nhập họ tên và số điện thoại.',
  do: [ ['click','Thêm nhân viên'], ['fill','Họ và tên','Trần Thị Mai'],
        ['fill','Số điện thoại','0912 345 678'], ['zoom','Họ và tên'] ] }
```

Nguyên tắc nội dung:

- **Làm mới ngay trên hình** thay vì chỉ xem dữ liệu có sẵn: video «Thêm nhân viên» tạo thật một người mới, video
  «Xếp lịch» xếp người đó vào ca, video «Chốt lương» thấy người đó trong bảng lương.
- Lời thoại vẫn **chỉ nói chức năng có trong `landing-guide.json`** (như bộ cũ) — tránh hứa quá khả năng app.
- Thao tác trong một câu dài hơn giọng đọc (chờ tải) thì tua nhanh / cắt đoạn chờ; ngắn hơn thì giữ khung.

Đã có sẵn nền móng: `E:\gtmp\pw\flow.js` điều khiển bản web Flutter bằng chữ trên nút (`click`, `fill`, `shot`),
đã dùng để test luồng nghiệp vụ. Cần thêm: ghi nhật ký thao tác có thời gian + toạ độ, và quay khung hình.

### 2.3 Quay khung hình

Hai cách, phải thử trong video thí điểm rồi chọn:

1. **CDP screencast** (Chrome tự gửi từng khung JPEG kèm thời điểm) → ghép bằng ffmpeg. Nét, đúng 1920×1080.
2. `recordVideo` có sẵn của Playwright — dễ nhất nhưng bitrate thấp, chữ nhỏ trên màn HRM dễ nhoè.

Trình duyệt chạy **headless** (khung Browser của app hay bị ẩn làm Flutter ngừng vẽ — đã gặp khi test web QA).
Con trỏ chuột headless không hiện → khung dựng tự vẽ con trỏ từ nhật ký thao tác (đẹp và đều hơn con trỏ thật).

### 2.4 Phần không quay được trên web

| Phần | Cách xử lý |
|---|---|
| App nhân viên trên điện thoại (chấm công, xin nghỉ, xem phiếu lương) | Quay bằng `adb shell screenrecord` trên giả lập Android hoặc V2s, gói `.qa` trỏ API của công ty mẫu, đặt trong khung điện thoại. |
| Chấm khuôn mặt / GPS | Giả lập Android đặt được toạ độ GPS; camera khuôn mặt dùng ảnh tĩnh từ bộ cũ. |
| Máy chấm công ZKTeco thật | Phần web (thêm máy, tải nhân sự xuống máy, xem log) quay được nếu có máy thật hoặc máy giả lập ADMS; cảnh người bấm vân tay dùng ảnh / video quay thật máy. |
| Zalo bot | Webhook cần https công khai, QA local không nhận tin → giữ cảnh ảnh của bộ cũ. |
| Trợ lý AI | Quay thật được: QA đã có khóa Gemini từ 14/11/2026, nhưng câu trả lời mỗi lần mỗi khác → ghi lại một lần đạt rồi giữ. |

---

## 3. Danh mục đề xuất: 24 video ngắn theo một tháng của công ty mẫu

Chia nhỏ hơn bộ cũ (mỗi video **một việc**, 2–4 phút) vì video thao tác thật dài hơn video ảnh tĩnh, và người xem tìm
đúng việc mình cần làm. Thứ tự đi theo đúng nhịp: lập công ty → nhân sự → ca → chấm công → đơn từ → lương → báo cáo.

| # | Video | Bài giáo trình | Người xem | Quay |
|---|---|---|---|---|
| **A. Khởi tạo** |||||
| 1 | Đăng ký và việc làm trong 7 ngày đầu | register, getting_started | Chủ | Web |
| 2 | Phòng ban, chức vụ, chi nhánh | org_structure, branches | Chủ / NS | Web |
| 3 | Thêm nhân viên (từng người và nhập Excel) | employees | NS | Web |
| 4 | Tạo tài khoản, phân quyền cho nhân viên | employee_account | Chủ / NS | Web |
| **B. Ca & lịch** |||||
| 5 | Tạo ca làm việc (ca thường, ca qua đêm) | shifts | NS | Web |
| 6 | Xếp lịch tuần đầu tiên, sao chép tuần | work_schedule_basic | Quản lý | Web |
| 7 | Nhân viên đăng ký ca, đổi ca — quản lý duyệt | work_schedule, shift_swap | Quản lý + NV | Web + điện thoại |
| 8 | Ngày lễ và ngày nghỉ đặc biệt | holidays | NS | Web |
| **C. Chấm công** |||||
| 9 | Kết nối máy chấm công ZKTeco, Gateway WiFi | device_connect, gateway_wifi | Kỹ thuật | Web + ảnh máy |
| 10 | Đưa nhân viên xuống máy, đăng ký vân tay / khuôn mặt | device_users | NS | Web + ảnh máy |
| 11 | Chấm công bằng điện thoại: WiFi, GPS, khuôn mặt | mobile_attendance, attendance_modes | NS + NV | Web + điện thoại |
| 12 | Bảng công, sửa công, bổ sung công, quên chấm | attendance_correction, raw_attendance | NS | Web |
| 13 | Chấm ngoài hiện trường và chấm cơm | field_checkin, meal | Quản lý | Web + điện thoại |
| **D. Đơn từ** |||||
| 14 | Nghỉ phép: quỹ phép, gửi đơn, duyệt | leave | NV + Quản lý | Điện thoại + web |
| 15 | Tăng ca và công tác | overtime, business_trip | NV + Quản lý | Điện thoại + web |
| **E. Lương** |||||
| 16 | Thiết lập lương từng người | salary | Kế toán | Web |
| 17 | Phụ cấp, bảo hiểm, thuế TNCN | allowance, insurance_tax | Kế toán | Web |
| 18 | Chính sách thưởng phạt, phiếu phạt đi trễ tự động | bonus, penalty, penalty_ticket, bonus_ticket | Kế toán | Web |
| 19 | Lương sản phẩm và KPI | production, kpi | Kế toán | Web |
| 20 | Ứng lương và thu chi quỹ | advance, cash | Kế toán | Web + điện thoại |
| 21 | **Chốt công và ra bảng lương tháng** | first_payroll | Kế toán / Chủ | Web |
| **F. Vận hành** |||||
| 22 | Báo cáo và quy trình hằng ngày / cuối tháng | reports, hr_analytics, daily_ops, common_hrm | Chủ | Web |
| 23 | Một ngày của nhân viên trên app | employee_self_service | NV | Điện thoại |
| 24 | Thông báo, bảng tin, góp ý, giao việc, tài sản, Zalo, trợ lý AI | communication, feedback, notifications, tasks, asset, zalo_bot, ai_assistant | Chủ | Web |

Phủ đủ 47/47 bài HRM. Ước tổng **khoảng 60–75 phút**.

Video 24 gộp nhiều mục nâng cao — nếu dài quá 4 phút thì tách đôi (giao tiếp / công cụ).

---

## 4. Lộ trình

1. **Chốt với người dùng**: tên công ty mẫu, ngành (xưởng + cửa hàng?), có cần bản dọc 9:16 không
   (màn web 1920×1080 thu vào khổ dọc chữ rất nhỏ — bản dọc nên chỉ làm cho các video quay điện thoại: 7, 11, 14, 15, 23).
2. **Script dựng công ty mẫu** + snapshot DB + API QA cổng riêng (không đụng 7070 của phiên khác).
3. **Video thí điểm: số 3 «Thêm nhân viên» và số 21 «Chốt lương»** — một video thao tác form, một video số liệu dày.
   Thử cả hai cách quay, chốt độ nét, tốc độ con trỏ, cách zoom, rồi người dùng duyệt.
4. Làm tiếp theo cụm A → B → C → D → E → F; mỗi cụm xong gửi duyệt một lần.

### Ước công

| Việc | Mức |
|---|---|
| Script dựng công ty mẫu đủ một tháng rưỡi dữ liệu | Nặng — phải đi qua API của từng nhóm chức năng |
| Mở rộng flow.js: nhật ký thao tác + quay khung hình | Vừa |
| Khung dựng: vẽ con trỏ, vòng chạm, zoom từ nhật ký | Vừa — sửa từ khung `guide-hrm/base.html` |
| Viết 24 kịch bản thao tác + lời thoại | Nặng nhất về nội dung |
| Quay điện thoại (app NV) | Vừa — đã có giả lập `boss_v2s`, gói `.qa` |
| Giọng đọc, trộn tiếng, xuất mp4 | Máy chạy (`audio.py` ~5 phút / video, chạy nền) |

---

## 5. Rủi ro và bẫy đã biết

- **Flutter web chỉ có `<input>` cho ô đang focus**; gõ ngay sau khi bấm ô có thể mất ký tự đầu (flow.js đã chờ 400 ms).
  Món/hộp thoại tự mở có thể che nút — kịch bản phải chờ theo chữ trên màn, không chờ theo giây.
- **Bản build web cũ**: `python http.server` cho bind trùng cổng → trình duyệt nhận build của phiên khác. Dùng cổng
  riêng, so `version.json` trước khi quay.
- **Mở thẳng `/`** bị tải lại vô hạn — luôn vào `/#/login-app`.
- **Chạy nhiều Chrome song song** làm server tĩnh từ chối kết nối → quay **tuần tự**.
- API QA phải chạy bằng `scripts/run-qa-api.ps1` (DB riêng); chạy exe thẳng là nối schema cũ.
- edge-tts lỗi ngẫu nhiên «No audio was received» → `tts.py` đã có thử lại; chạy lại sau vài phút.
- Giao diện đổi liên tục trong tuần → **quay các video gần nhau trong thời gian ngắn** trên cùng một bản build, ghi
  commit build vào README của bộ video.
- Màn có chữ «Chuyển bàn / Tách bàn» chưa đổi theo ngành, nút cũ «Tải hồ sơ NS» trên trang trợ giúp — rà chữ trên màn
  trước khi viết lời thoại, đừng đọc theo giáo trình cũ.
