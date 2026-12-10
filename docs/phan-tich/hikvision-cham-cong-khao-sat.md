# Khảo sát: nối máy chấm công Hikvision vào cloud SBOX (20/11/2026)

Khảo sát trên giấy — **chưa thử với máy thật**, vì chưa có model cụ thể. Mọi mục ghi rõ nguồn:
`[mã]` = đọc từ mã nguồn SBOX, `[web]` = tài liệu Hikvision / bên thứ ba trên mạng, `[?]` = chưa kiểm chứng.

## 1. Kết luận ngắn

Nối được, nhưng **không phải bằng cách cắm vào `/iclock` sẵn có** — Hikvision không nói giao thức PUSH của ZKTeco.
Phải viết thêm một đường nhận riêng. Chia làm hai chiều, độ khó rất khác nhau:

| Chiều | Làm được không | Ghi chú |
|---|---|---|
| **Lên**: máy → cloud (lượt chấm công) | ✅ Được, không cần IP tĩnh | Máy tự POST sự kiện ra URL của mình (HTTP listening) |
| **Xuống**: cloud → máy (thêm nhân viên, khuôn mặt, mở cửa) | ⚠️ Không làm thẳng từ cloud được | ISAPI cần gọi **vào** máy, mà máy nằm sau router cửa hàng |

Nghĩa là: lấy chấm công về SBOX thì rẻ; quản lý nhân viên / khuôn mặt từ xa thì đắt, phải có cầu nối đặt tại cửa hàng
hoặc chạy giao thức ISUP của Hikvision.

## 2. Hiện trạng SBOX `[mã]`

- Toàn bộ phần máy chấm công là giao thức **PUSH/ADMS của ZKTeco**, nằm ở
  [IClockController.cs](../../src/ZKTecoADMS.Api/Controllers/IClockController.cs): `GET /iclock/cdata` (bắt tay),
  `POST /iclock/cdata` (máy đẩy dữ liệu), `GET /iclock/getrequest` (máy hỏi lệnh), `POST /iclock/devicecmd` (trả kết quả).
- Máy **chủ động gọi ra** cloud, nên máy nằm sau NAT ở cửa hàng vẫn chạy. Đây là lý do mô hình hiện tại dễ triển khai.
- Nhận diện máy chỉ bằng **số sê-ri trong query string** (`?SN=…`), không có mật khẩu hay token.
- Lượt chấm đi qua đúng một cửa:
  `IAttendanceOperationService.ProcessAttendancesFromDeviceAsync(Device device, string body)`
  ([AttendanceOperationService.cs](../../src/ZKTecoADMS.Infrastructure/Services/DeviceOperations/AttendanceOperationService.cs)).
  Mọi thứ phía sau — ghép ca, tính trễ/sớm, thông báo, suất ăn, check-in hội viên phòng gym, ghi Google Sheet —
  nằm trong [PostAttendancesStrategy.cs](../../src/ZKTecoADMS.Application/Commands/IClock/CDataPost/Strategy/PostAttendancesStrategy.cs)
  và **dùng lại được nguyên vẹn** cho máy hãng khác.
- Không có một dòng mã nào về Hikvision trong dự án (đã rà toàn bộ repo).

Điểm quan trọng: vì chỗ vào là `(Device, body)`, thêm một hãng máy mới **không phải sửa lõi chấm công**,
chỉ cần dựng được đối tượng `Device` và dãy lượt chấm.

## 3. Hikvision có những đường nào `[web]`

1. **HTTP listening (đẩy sự kiện)** — mình đặt một URL, cấu hình vào máy qua
   `PUT /ISAPI/Event/notification/httpHosts`; mỗi lần có người chấm, máy **POST** sự kiện lên URL đó.
   Máy gọi ra ngoài nên **xuyên NAT được** — đây là đường tương đương PUSH của ZKTeco.
2. **ISAPI pull (đọc nhật ký)** — `POST /ISAPI/AccessControl/AcsEvent?format=json` để quét lại lượt chấm,
   vá những lần đẩy bị mất. Nhưng đây là gọi **vào** máy → chỉ dùng được từ trong mạng cửa hàng.
3. **alertStream (arming)** — mình mở kết nối dài tới máy và nghe sự kiện. Cũng gọi vào máy → cùng hạn chế.
4. **ISUP 5.0 (trước gọi EHome)** — máy tự đăng ký lên máy chủ nền tảng bằng Device ID + mật khẩu, giữ kết nối thường trực;
   nền tảng điều khiển ngược xuống máy qua kết nối đó. Đây là đường **duy nhất** làm được chiều xuống mà không cần
   thiết bị nào ở cửa hàng. Giá phải trả: ISUP là giao thức nhị phân, Hikvision phát qua SDK đóng, và tài liệu
   không khẳng định có bản Linux cho dòng chấm công `[?]`. Có một dự án cộng đồng tự hiện thực ISUP 5.0 cho
   DS-K1T342MFX, nhưng không chính thức.
5. **Hik-Connect / HikCentral OpenAPI** — đi vòng qua nền tảng của hãng. Phụ thuộc bên thứ ba, có phí,
   và dữ liệu cửa hàng đi qua hạ tầng Hikvision.

## 4. Ba phương án cho SBOX

### Phương án A — chỉ nhận chấm công (khuyên làm trước)

> **Đã làm ngày 21/11/2026** — cách khai máy, cấu hình và giới hạn: [docs/hikvision-cham-cong.md](../hikvision-cham-cong.md).

Thêm endpoint `POST /hik/event/{token}` vào API. Máy Hikvision được cấu hình đẩy sự kiện vào đó;
server đọc `employeeNoString` + `time` trong JSON, tra ra `Device` + `DeviceUser`, rồi gọi thẳng
`ProcessAttendancesFromDeviceAsync`.

- Được: chấm công Hikvision chảy vào SBOX y như máy ZKTeco — có ca, có trễ/sớm, có thông báo, có bảng lương.
- Không được: thêm/xóa nhân viên, đăng ký khuôn mặt vẫn phải làm **trên máy**.
- Đăng ký nhân viên: nhập mã nhân viên trên máy khớp với mã trong SBOX; hoặc thêm màn ghép thủ công.
- Bảo mật: khác ZKTeco, ở đây mình tự chọn URL nên **nhét token riêng cho từng máy vào đường dẫn** —
  tốt hơn hẳn kiểu chỉ có số sê-ri.
- Sự kiện Hikvision kèm ảnh (multipart), phải quyết định lưu hay bỏ.
- **Ước lượng: 2–3 ngày** cho endpoint + ánh xạ + màn khai báo máy, chưa tính thử với máy thật.

### Phương án B — A + cầu nối đặt tại cửa hàng

Thêm một tiến trình chạy trong mạng cửa hàng, gọi ISAPI tới máy để đẩy nhân viên / khuôn mặt xuống và quét `AcsEvent`
vá dữ liệu thiếu. Chỗ đặt: app **SBOX POS trên máy Android của cửa hàng** (đã luôn chạy, đã cùng mạng LAN với máy in),
hoặc một agent nhỏ như kiểu cầu nối in đã có.

- Được: gần như đủ chức năng như máy ZKTeco hiện nay.
- Mất: phụ thuộc máy POS bật; thêm một thành phần phải nâng cấp, phải gỡ lỗi từ xa.
- **Ước lượng: 1.5–2.5 tuần** trên nền phương án A.

### Phương án C — dựng máy chủ ISUP

Cloud nói ISUP 5.0 trực tiếp, không cần gì ở cửa hàng.

- Được: đúng mô hình hiện tại nhất, một mình cloud lo hết.
- Mất: SDK đóng, phải chạy thư viện nhị phân của Hikvision cạnh API .NET trong Docker; chưa chắc có bản Linux cho
  dòng chấm công; gỡ lỗi giao thức nhị phân rất tốn; rủi ro tắc giữa chừng cao nhất.
- **Ước lượng: 4–8 tuần.** (Đã bỏ đánh giá “có khả năng thất bại” — xem mục 8.2: đối thủ đang chạy ISUP
  ngoài thị trường cho đúng dòng máy này.) Chỉ nên tính khi đã bán được số lượng lớn máy Hikvision.

## 5. Khuyến nghị

Làm **A** trước. Nó rẻ, không đụng vào lõi, và trả lời ngay câu hỏi thương mại quan trọng nhất:
khách có chấp nhận "chấm công thì tự động, thêm người thì bấm trên máy" không. Nếu khách kêu, lên **B**.
Chỉ bàn tới **C** khi Hikvision thành dòng máy chính.

## 6. Cần có trước khi viết mã

1. **Model + phiên bản firmware** của máy khách đang dùng (ví dụ DS-K1T321, DS-K1T342, MinMoe…).
   Mỗi dòng hỗ trợ ISAPI khác nhau — đây là thứ quyết định phương án A có chạy không.
2. Một máy thật để thử, hoặc máy ở chỗ khách cho phép cấu hình thử.
3. Biết khách cần gì: chỉ lấy chấm công, hay cần đăng ký khuôn mặt từ xa.

## 7. Rủi ro đã thấy

- Định dạng sự kiện và cách phân trang **khác nhau theo model và firmware** `[web]` — như đã gặp với LX35
  ([LX35-ADMS.md](../LX35-ADMS.md)): tài liệu nói có lệnh, máy thật trả `-1002`.
  Đừng tin tài liệu, phải thử máy thật.
- Máy đẩy sự kiện mà không có cơ chế gửi lại khi server lỗi `[?]` → mất lượt chấm nếu API chết.
  Phương án A nên ghi log thô trước khi xử lý; vá đầy đủ thì cần `AcsEvent` ở phương án B.
- Đồng hồ máy lệch sẽ ghi sai giờ chấm; ZKTeco có `SyncTime` trong bắt tay, Hikvision phải tự đặt NTP.

## 8. Đối thủ làm thế nào — novachamcong.com (cập nhật 21/11/2026)

Lần đầu khảo sát chỉ đọc được trang quảng cáo. Nay đã **đăng nhập vào app của Nova** và đọc tài liệu trong hệ thống
(`quanly.novachamcong.com/docs.php`, bản ghi **v1.67.1**), nên phần dưới là **chữ của chính Nova**, không còn suy đoán.

### 8.1. Nova chạy ba giao thức, đúng ba đường đã nêu ở mục 3 `[đã xem]`

| Hãng máy | Giao thức Nova dùng | Máy chủ cấu hình trên máy |
|---|---|---|
| ZKTeco, Ronald Jack, Wise Eye, MitaPro | **ZKTeco ADMS / PUSH** | `quanly.novachamcong.com`, cổng 80/443 |
| **Hikvision MinMoe** (DS-K1T341/342/343/320/671/673/642/804) | **ISUP 5.0 (EHome)** | `isup.novachamcong.com`, cổng **7660**, Device ID + Key `hik12345` |
| Timmy / AiFace (TM-AI08, Ilock 680, TM-AI06/07…) | AiFace BS (HTTP/JSON) | `quanly.novachamcong.com`, cổng 80/443, heartbeat 3–5s, Server Auth OFF |

Tài liệu Nova tự nói hệ thống "hoạt động theo chuẩn giao thức ZKTeco ADMS / PUSH" và "dữ liệu đẩy tức thì qua
API endpoint **`/iclock/cdata`**" — **trùng khít đường dẫn SBOX đang có**. Tôi cũng đã thử
`GET https://quanly.novachamcong.com/iclock/cdata` và nhận về **`OK`** `[đã thử]`.
Nghĩa là phần ZKTeco của Nova **không hơn SBOX một tính năng giao thức nào**.

Phần "phần mềm đồng bộ trên máy tính (Desktop Software)" trong tài liệu của họ ghi **"Coming soon"** —
tức Nova **không có agent nào ở cửa hàng**, mọi thứ là máy nói thẳng lên cloud. Lời "không cần PC tại vị trí lắp máy"
là thật, và với Hikvision họ đạt được bằng ISUP, **chính là phương án C**.

### 8.2. Hạ tầng ISUP của họ là một tiến trình riêng `[đã thử]`

```
quanly.novachamcong.com -> 104.21.89.119, 172.67.141.221   (Cloudflare, web PHP)
isup.novachamcong.com   -> 180.93.2.116                    (IP Việt Nam, KHÔNG qua Cloudflare)
TCP 180.93.2.116:7660   -> MỞ, bắt tay TCP thành công
```

Tên miền tách riêng, IP tách riêng, không đi qua CDN, cổng TCP thô 7660 — đây là **một daemon nhị phân nằm cạnh web app**,
không phải route trong PHP. Gần như chắc chắn họ **chạy ISUP Server SDK của chính Hikvision** (bản Linux trong HiTools)
chứ không tự hiện thực giao thức.

**Đây là thông tin đổi được ước lượng ở mục 4.C.** Trước đó tôi ghi C là "4–8 tuần và có khả năng thất bại",
lý do là "chưa chắc có bản Linux cho dòng chấm công". Nova đang bán dịch vụ này ngoài thị trường cho đúng các model
DS-K1T34x → **bản Linux có tồn tại và chạy được với dòng chấm công**. C vẫn nặng, nhưng không còn là
"có thể không làm nổi"; nó thành "phải bọc SDK đóng của hãng", một việc khó nhưng có đường đi rõ.

### 8.3. Bốn chi tiết thiết kế của họ đáng chép lại

1. **Hikvision định tuyến bằng Device ID tự đặt, không bằng số sê-ri.** Người dùng khai một chuỗi tùy ý trên web
   (Nova gợi ý `[SĐT] + [số máy]`, ví dụ `09123456781`) rồi gõ **đúng chuỗi đó** vào máy. Khác hẳn ZKTeco dùng SN in trên tem.
2. **Khóa kép (Dual-Key).** Vì Device ID đổi được tùy ý, Nova lưu thêm **số sê-ri phần cứng thật trong ROM**;
   khi khách đổi Device ID, hệ thống tự di trú sang ID mới mà giữ nguyên tên máy, chủ sở hữu và lịch sử chấm công.
   Nếu SBOX làm ISUP thì phải tính chuyện này ngay từ đầu, không thì ID là khóa chính và đổi ID là mất dữ liệu.
3. **ISAPI chạy *trong* đường hầm ISUP.** Nova có nút "Khởi động lại máy từ xa" và "Cập nhật định danh & Thông số"
   (lấy Model, Firmware, MAC, serial thật về trong một giây). Tức ISUP 5.0 **tải được lệnh ISAPI qua kết nối ngược** —
   đã có ISUP thì **không cần cầu nối LAN** của phương án B nữa. Điều này làm B và C thành hai lựa chọn loại trừ nhau,
   không phải hai bậc thang.
4. **Giữ chỗ 24 giờ + tự kích hoạt.** Khách khai máy trước trên web, hệ thống giữ ID độc quyền 24 giờ (chống tranh chấp),
   máy gửi gói đầu tiên là tự vào tài khoản trong 10–30 giây. SBOX hiện nhận máy chỉ bằng `?SN=` nên cũng nên có
   lớp giữ chỗ kiểu này, bất kể có làm Hikvision hay không.

Ngoài ra có hai thứ nhỏ nhưng hữu dụng: chế độ **"Luôn thành công"** (luôn trả `OK` cho máy đời cũ hay lỗi bắt tay,
tránh nghẽn hàng đợi) và **chặn thiết bị lạ**.

### 8.4. Kết luận cho SBOX

- Về ZKTeco/Ronald Jack: **ngang nhau**, cùng `/iclock/cdata`, không có gì phải đuổi.
- Về Hikvision: Nova đi ISUP, và đó là chỗ SBOX chưa có gì. **Nhưng ISUP đã được chứng minh chạy được**
  với đúng dòng máy khách hay dùng, nên nếu Hikvision thành dòng chính thì C là đích phải tới, không phải canh bạc.
- Thứ tự làm **không đổi**: A trước (2–3 ngày, lấy được chấm công ngay). Chỉ có điều nếu đã biết sẽ phải tới C,
  thì **B mất phần lớn lý do tồn tại** — tiền của B nên dồn sang C.
- Thứ nên lấy ngay, không liên quan Hikvision: khóa kép serial thật, giữ chỗ máy 24 giờ, chặn thiết bị lạ.
- Nova còn hỗ trợ **Timmy / AiFace** bằng HTTP/JSON thường trên cổng 80 — nếu khách hỏi tới hãng này thì
  khả năng rẻ hơn Hikvision nhiều, đáng khảo sát riêng.

## Nguồn

- [Receive Alarm/Event in Listening Mode — Hikvision TPP](https://tpp.hikvision.com/Wiki/ISAPI/Access%20Control%20on%20Person/GUID-0E00BD39-BDB4-4079-A8EE-307A95871C1A.html)
- [How to get real-time alarm/event in HTTP listening mode (PDF)](https://www.hikvisioneurope.com/eu/portal/portal/Technology%20Partner%20Program/03-How%20to/How%20to%20get%20real-time%20event%20in%20listening%20mode.pdf)
- [Hikvision Open Capabilities (ISUP 5.0, Device Gateway, Push SDK)](https://tpp.hikvision.com/tpp/OpenCapabilities)
- [Configure ISUP — Hikvision](https://enpinfo.hikvision.com/hkwsen/unzip/20230410194813_20373_doc/GUID-486047D9-64D6-4E5E-B816-442AEFEFD8FD.html)
- [Manage Access Control Device (thêm máy bằng ISUP)](https://enpinfo.hikvision.com/hkwsen/unzip/20250423135944_00464_doc/GUID-FF7B85A1-EAD1-4506-A928-A9AD11917280.html)
- [Device Network SDK Linux64 — HiTools](https://www.hikvision.com/en/support/tools/hitools/clf4633a00e385d6ea/)
- [norches/hikvision-isup — ISUP 5.0 cho DS-K1T342MFX (không chính thức)](https://github.com/norches/hikvision-isup)
- [Hikvision ISAPI Access Control Events: TypeScript Example](https://shipkit.davrapps.dev/en/blog/hikvision-isapi-access-control-events)
- [Kết nối máy chấm công Hikvision từ xa bằng EHome/ISUP (cổng 7660)](https://hikvisionvietnam.net/blog-hikvision-huong-dan-su-dung-tu-van-camera-hikvision/huong-dan-ket-noi-may-cham-cong-hikvision-tu-xa-bang-giao-thuc-ehome.html)
- [novachamcong.com — trang giới thiệu, báo giá](https://novachamcong.com/)
- Nova Cloud — tài liệu trong hệ thống v1.67.1, mục 2 “Hướng dẫn kết nối các hãng máy chấm công”
  (`quanly.novachamcong.com/docs.php?section=2`, đọc 21/11/2026 bằng tài khoản của mình)
- Nova Cloud — trang Thiết bị (`devices.php`), bộ lọc hãng: `zkteco` / `hikvision` / `timy` / `virtual_mobile`
- [a1nhtu/chamcongcloud PR #21 — Hikvision qua ISAPI](https://github.com/a1nhtu/chamcongcloud/pull/21)
- [a1nhtu/chamcongcloud PR #22 — máy tự gửi lượt chấm, đẩy ảnh khuôn mặt](https://github.com/a1nhtu/chamcongcloud/pull/22)
