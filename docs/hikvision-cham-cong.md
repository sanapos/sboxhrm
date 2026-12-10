# Nối máy chấm công Hikvision vào SBOX — phương án A (21/11/2026)

Phương án A của [khảo sát](phan-tich/hikvision-cham-cong-khao-sat.md): **chỉ nhận chấm công**.
Máy Hikvision tự đẩy sự kiện ra một URL của mình (HTTP listening), nên **xuyên NAT được, không cần
IP tĩnh hay thiết bị gì ở cửa hàng** — giống cách máy ZKTeco gọi `/iclock`.

Mọi mục ghi rõ nguồn: `[đã thử]` = đã chạy trên API QA local, `[web]` = theo tài liệu Hikvision,
chưa đối chiếu máy thật.

## 1. Làm được gì, chưa làm được gì

| Việc | Trạng thái |
|---|---|
| Lượt chấm từ máy Hikvision chảy vào SBOX | ✅ `[đã thử]` |
| Ghép ca, đi trễ / về sớm, phiếu phạt, bảng công | ✅ dùng chung đường của máy ZKTeco `[đã thử]` |
| Thông báo lượt chấm (app, FCM), Google Sheet, suất ăn, hội viên gym | ✅ dùng chung `[đã thử]` |
| Ghi nhận máy Online / Offline, IP LAN của máy | ✅ `[đã thử]` |
| Thêm / xóa nhân viên, đăng ký khuôn mặt từ xa | ❌ phải làm **trên máy** (xem phương án B / C) |
| Mở cửa, khởi động lại máy từ xa | ❌ như trên |

Đăng ký nhân viên: **mã nhân viên (Employee No) gõ trên máy Hikvision phải trùng mã PIN trong SBOX**.
Lượt chấm có mã lạ vẫn được lưu nhưng không gắn vào nhân viên nào (`EmployeeId` rỗng), nên không vào bảng công.

## 2. Khai máy trên hệ thống

```
POST /api/devices/hikvision          (quyền Quản lý + Device:Create)
{ "deviceName": "Máy cửa trước", "serialNumber": null, "location": "Cửa trước", "description": "" }
```

Trả về `eventToken` và `eventUrl` — URL để cấu hình vào máy. `serialNumber` **không bắt buộc**:
máy Hikvision định tuyến bằng token trong URL, không bằng sê-ri, nên để trống thì hệ thống tự sinh
mã nội bộ `HIK-xxxxxxxxxx`.

- `GET /api/devices/{id}/hik-connection` — xem lại URL (chỉ người quản lý cửa hàng đó).
- `POST /api/devices/{id}/hik-connection/rotate` — đổi token khi bị lộ. **URL cũ chết ngay**,
  phải cấu hình lại trên máy `[đã thử]`.

Token là **bí mật**: ai có là gửi được lượt chấm cho máy đó. Vì vậy token không nằm trong
`GET /api/devices` (danh sách chung chỉ có thêm trường `brand`).

## 3. Cấu hình trên máy Hikvision

Hai cách, chọn một.

### Cách 1 — web nội bộ của máy `[web]`

`Configuration → Network → Advanced Settings → HTTP Listening`:

| Ô | Điền |
|---|---|
| Destination IP / Host Name | `sboxhrm.com` (tên miền API, **không** gõ `https://`) |
| URL | `/hik/event/<token>` |
| Port | `443` (hoặc `80` nếu HTTP) |
| Protocol | `HTTPS` (hoặc HTTP) |

Rồi đặt định dạng sự kiện là **JSON**. Máy gửi XML thì hệ thống trả về đúng câu
«Máy đang gửi XML — đặt lại định dạng sự kiện sang JSON trên máy» `[đã thử]`.

Máy dùng tên miền thì phải có DNS (`8.8.8.8`) trong phần cài đặt mạng.

### Cách 2 — gọi ISAPI từ trong mạng cửa hàng `[web]`

```
PUT http://<ip-máy>/ISAPI/Event/notification/httpHosts     (Digest auth, tài khoản admin của máy)

<HttpHostNotificationList>
  <HttpHostNotification>
    <id>1</id>
    <url>/hik/event/TOKEN</url>
    <protocolType>HTTPS</protocolType>
    <parameterFormatType>json</parameterFormatType>
    <addressingFormatType>hostname</addressingFormatType>
    <hostName>sboxhrm.com</hostName>
    <portNo>443</portNo>
    <httpAuthenticationMethod>none</httpAuthenticationMethod>
  </HttpHostNotification>
</HttpHostNotificationList>
```

`parameterFormatType` **bắt buộc** là `json`.

## 4. Kiểm tra khi đi lắp

```bash
curl https://sboxhrm.com/hik/event/<token>
```

- Token đúng → `200` và `OK · <tên máy> · đã gán cửa hàng` `[đã thử]`
- Token sai → `404 UNKNOWN DEVICE` `[đã thử]`

Chấm thử một lượt rồi xem log API:

```
[HIK IN] SN=HIK-38E7241D4E IP=1.2.3.4 ContentType=application/json Bytes=603
[HIK EVENT] SN=HIK-38E7241D4E PIN=1001 major=5 minor=75 state=0 verify=15 time=21/11/2026 07:55:03
[HIK IN] SN=HIK-38E7241D4E xử lý 1/1 lượt chấm — kết quả OK
```

Sự kiện bị bỏ cũng ghi rõ lý do (`không có mã nhân viên`, `không phải sự kiện chấm công`…).

## 5. Siết mã sự kiện sau khi thử máy thật

Mã sự kiện (`majorEventType` / `subEventType`) **khác nhau theo model và firmware**, nên mặc định
hệ thống nhận rộng: `majorEventType = 5` (Event) **và** có mã nhân viên là tính một lượt chấm.
Rủi ro: sự kiện **từ chối** (thẻ hết hạn, ngoài giờ cho phép) vẫn kèm mã nhân viên ở một số firmware
→ có thể thành lượt chấm sai `[?]`.

Chạy máy thật một hôm, xem `[HIK EVENT]` trong log để biết máy đó dùng mã nào, rồi siết bằng
cấu hình (không phải build lại):

```
Hikvision__MajorEventTypes__0=5
Hikvision__OnlySubEventTypes__0=75      # chỉ nhận mã này
Hikvision__SkipSubEventTypes__0=1       # hoặc bỏ riêng mã từ chối
```

`OnlySubEventTypes` để trống = nhận tất cả.

## 6. Hạ tầng

- nginx phải proxy `/hik/` về API — đã thêm vào `scripts/nginx-sboxhrm.com.conf` và
  `scripts/nginx-sboxpos.com.conf`. **Chưa nạp lên server**; thiếu bước này thì máy gửi vào
  trang web chứ không vào API.
- `client_max_body_size 16M` vì gói tin có thể kèm ảnh chụp lúc chấm (controller chặn ở 12 MB).
- Hai cột mới `Devices.Brand`, `Devices.EventToken` + chỉ mục `IX_Devices_EventToken` do
  `ZKTecoDbInitializer` tự thêm khi API khởi động `[đã thử]`.

## 7. Giới hạn đã biết

- **Ảnh chụp lúc chấm bị bỏ.** Gói multipart đọc được, nhưng chỉ lấy phần JSON `[đã thử]`.
- **Máy không gửi lại khi API lỗi** `[?]` — API chết thì mất lượt chấm của khoảng đó.
  Vá đủ thì phải quét `AcsEvent` qua ISAPI, tức cần cầu nối trong mạng cửa hàng (phương án B).
- **Đồng hồ máy lệch là ghi sai giờ.** Máy ZKTeco được đặt giờ trong lúc bắt tay; máy Hikvision
  phải tự đặt NTP trên máy. Máy gửi kèm múi giờ thì hệ thống quy về giờ VN `[đã thử]`.
- **Chưa thử với máy Hikvision thật** — toàn bộ phần trên kiểm bằng gói tin dựng theo tài liệu
  ISAPI. Dòng DS-K1T34x cần đối chiếu lại tên trường và mã sự kiện.
- Vai trò cửa (Cửa vào / Cửa ra) dùng chung cơ chế của máy ZKTeco; máy Hikvision gửi
  `attendanceStatus` thì lấy theo đó, không có thì coi là lượt vào và để lịch trình tự ghép.

## 8. Máy DS-K1A8503F — hỏi ngày 21/11/2026

Thông số theo datasheet `DS-K1A8503 Series V1.0 20190226`, datasheet bản EF/MF V1.3 2020 và trang
hikvision.az `[web]`:

| | |
|---|---|
| Loại máy | chấm công **vân tay**, không có camera, không nhận diện khuôn mặt |
| Đọc thẻ | bản `F` **không có đầu đọc thẻ** (bản `EF` đọc thẻ EM, `MF` đọc thẻ M1) |
| Dung lượng | 1000 người · 1000 vân tay · 100.000 lượt chấm |
| Mạng | TCP/IP 10/100 có dây, không wifi, không PoE (nguồn 5 VDC) |
| Giao thức | **ISAPI + ISUP 5.0**; datasheet 2019 ghi mục Communication là «TCP/IP, EHome» |
| Trạng thái chấm | 6 loại: vào, ra, nghỉ, hết nghỉ, OT vào, OT ra |
| Firmware thấy mới nhất | V1.4.0 (23/02/2023) |

**Phù hợp**: máy có ISAPI, có 6 trạng thái chấm nên `attendanceStatus` của sự kiện khớp đúng cột
`AttendanceState` của SBOX; không có camera nên gói tin nhẹ, không kèm ảnh.

**Chưa khẳng định được `[?]`**: dòng Value này có mở `/ISAPI/Event/notification/httpHosts` hay không,
và có cho `parameterFormatType = json` hay chỉ XML. Tài liệu ISAPI theo model nằm sau đăng nhập đối tác
của Hikvision (tpp.hikvision.com), các bản công khai chỉ nói về dòng có camera (MinMoe DS-K1T34x).
Trang sản phẩm `ds-k1a8503f` trên hikvision.com giờ chuyển về trang danh mục — model có thể đã ngừng bán,
nên đừng tính mua thêm trước khi hỏi nhà phân phối.

**Cách biết chắc trong 2 phút**, cắm máy vào mạng LAN rồi chạy từ máy tính cùng mạng:

```
python scripts/hik-probe.py <ip-máy> admin <mật-khẩu>
```

Script chỉ đọc, không đổi gì trên máy. Bước 2 trả về `200` = dùng được phương án A; `404`/`403` = máy
không mở HTTP listening, lúc đó phải đi đường ISUP 5.0 / EHome (phương án C — chính đường Nova đang dùng,
máy này lại có sẵn menu đặt địa chỉ EHome) hoặc đọc lại `AcsEvent` bằng cầu nối trong cửa hàng (phương án B).
Thêm `--set-url https://sboxhrm.com/hik/event/<token>` thì script tự ghi cấu hình và bắt máy gửi thử một gói.

## 9. Mã nguồn

| Việc | Tệp |
|---|---|
| Đường nhận sự kiện | [HikEventController.cs](../src/ZKTecoADMS.Api/Controllers/HikEventController.cs) |
| Đọc gói tin → lượt chấm | [HikvisionEventParser.cs](../src/ZKTecoADMS.Application/Commands/IClock/HikEvent/HikvisionEventParser.cs) |
| Nối vào đường chấm công cũ | [HikEventHandler.cs](../src/ZKTecoADMS.Application/Commands/IClock/HikEvent/HikEventHandler.cs) |
| Khai máy, cấp token | [AddHikDeviceHandler.cs](../src/ZKTecoADMS.Application/Commands/Devices/AddHikDevice/AddHikDeviceHandler.cs) |
| Kiểm thử gói tin mẫu | [HikvisionEventParserTests.cs](../src/ZKTecoADMS.Tests/HikvisionEventParserTests.cs) |
| Dò thử máy thật trước khi lắp | [hik-probe.py](../scripts/hik-probe.py) |
