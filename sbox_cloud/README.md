# SBOX CLOUD

App Android + iOS quản lý thiết bị POS, dùng tài khoản của trang pos.sana.vn.

- Mã gói Android / iOS: `cloud.sboxpos.com`
- Máy chủ: `/t1lic/app/*` (mã `t1app.py` cạnh `t1lic_server.py`, không nằm trong kho này)
- Dùng Flutter ở đường dẫn **không có dấu cách** (`E:\Flutter`), nếu không bước native assets hỏng.
- Build APK trong terminal thật: `.\tool\build-apk.ps1` (thử với máy chủ khác: `-Api http://...`)
- Khóa ký: `android/key.properties` (không đưa lên git), thiếu thì ký bằng khóa thử.
- Thử: chạy máy chủ thử `apptest/seed.py 8393`, rồi `flutter test --dart-define=API=http://127.0.0.1:8393`
- iOS: workflow `ios-cloud-release` trong `codemagic.yaml`; phải điền `APP_STORE_APP_ID` trước.
- Biểu tượng: `python tool/make_icons.py`
