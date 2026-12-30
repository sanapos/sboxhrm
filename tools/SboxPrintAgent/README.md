# SBOX — Máy in cửa hàng (Windows)

Số bản lấy từ `<Version>` trong `SboxPrintAgent/SboxPrintAgent.csproj` (hiện 1.6.0). Agent báo lên server dạng `win-1.6.0`.

## UI tối giản

1. Đăng nhập cửa hàng (mật khẩu lưu dạng mã hóa DPAPI — chỉ tài khoản Windows đó giải được)
2. Thêm máy in **LAN** (quét :9100) hoặc **USB** (driver Windows)
3. Đặt tên / đổi tên / in thử / xóa
4. Xem **Online / Offline** (dò mỗi 15s, bỏ qua máy đang in; chỉ báo server khi đổi trạng thái)
5. Agent tự nhận lệnh in từ server (không cấu hình route phức tạp trên tool)
6. Khay hệ thống → «Kiểm tra bản mới»; app cũng tự hỏi khi đăng nhập và 12 giờ/lần

Gán loại phiếu chi tiết để trên **POS / server**. Tool chỉ gắn mặc định hóa đơn + bếp + tem khi thêm máy mới.

## Cách nhận lệnh (giống Agent Flutter)

- In song song theo máy in (tối đa 3); máy đang in gửi kèm `excludePrinterIds` nên máy hỏng không chặn máy khác.
- Có job → hỏi tiếp ngay; hàng đợi trống → chờ SignalR `PrintJobNew` (chỉ của máy mình phục vụ), dự phòng 10s khi nối realtime / 3s khi mất, lỗi liên tiếp giãn tới 30s.
- Heartbeat 12s kèm `onlinePrinterIds`; lỗi liên tiếp giãn tới 60s.
- Chỉ in khi server xác nhận «đang in»; «in xong» không gửi được thì lưu ở `pending-complete.json` (tối đa 24 giờ, tắt mở lại vẫn còn) và gửi lại ở nền — không bao giờ báo hỏng một phiếu đã ra giấy.
- «In lại» nhận ra bằng mốc lần gửi in (`dispatchKey`): máy chủ giao lại cùng mốc thì chỉ báo «in xong», mốc mới thì in thật.
- Máy in LAN (`LanPrinterSender.cs`, cùng cách với app): máy đang phục vụ máy bán khác thì chờ tối đa 8 giây rồi nối lại; hỏi giấy trước khi gửi; gửi xong hỏi lại để chắc máy đã đọc hết phiếu. Đứt giữa chừng → `PRINT_TIMEOUT` («có thể đã in»), không tự in lại.
- Tem TSPL / ZPL gửi nguyên byte, một lần (số bản đã nằm trong lệnh tem).
- Phiếu Agent tự vẽ (bếp / test / chữ cũ) đẩy giấy + cắt theo `feedBeforeCut` / `partialCut` của máy in.

## In thẳng từ trình duyệt cùng máy (Chrome, Edge, Cốc Cốc…)

POS web chạy trên chính máy Windows cài Agent gửi lệnh in thẳng tới `http://127.0.0.1:17370` (cổng đầu tiên còn trống trong 17370–17374), không qua máy chủ. Không in thẳng được → POS gửi qua máy chủ như cũ.

- `GET /v1/status`, `POST /v1/print` (`printerId`, `documentType`, `payloadFormat`, `payload`, `copies`) — `LocalBridgeServer.cs`.
- Phải kèm `X-Sbox-Key` (khóa Agent tự tạo, lưu ở `settings.json`, gửi lên máy chủ cùng heartbeat; máy chủ chỉ trả cho tài khoản cùng cửa hàng có gói «Máy in cloud»).
- Chỉ nhận trang sboxpos.com / sboxhrm.com / sbox.sana.vn (+ `http://localhost:*` khi chạy thử); trang khác → 403.
- Chrome / Edge (bản 142+) hỏi quyền «truy cập ứng dụng và dịch vụ trên thiết bị này» (loopback) một lần cho mỗi trang. Bấm Chặn thì POS vẫn in qua máy chủ.
- In thẳng xong, trình duyệt ghi một lệnh «Completed» không nội dung (`POST /api/pos/print-jobs/local-log`) để hàng đợi in / lịch sử vẫn đủ.
- Lệnh máy chủ và lệnh trình duyệt dùng chung khóa từng máy in nên không chen nhau.

## Build 2 bản theo server

```powershell
.\build-agents.ps1                             # dist\hrm (sboxhrm.com) + dist\pos (sboxpos.com)
..\..\scripts\deploy-print-agent.ps1 -Site pos
..\..\scripts\deploy-print-agent.ps1 -Site hrm
```

Trước khi deploy, nâng `versionName` / `versionCode` trong `src/ZKTecoADMS.Api/wwwroot/downloads/sbox-print-agent-release.json` (tệp không nằm trong git) cho khớp `<Version>` — máy đang chạy bản cũ hơn sẽ được hỏi cập nhật.

Bản POS (`-p:SboxServer=pos`) lưu cấu hình ở `%LOCALAPPDATA%\SboxPrintAgent-POS` và khóa khởi động riêng, nên cài song song được với bản HRM.
