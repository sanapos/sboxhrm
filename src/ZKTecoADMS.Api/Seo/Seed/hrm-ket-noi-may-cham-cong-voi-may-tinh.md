---
site: hrm
slug: cach-ket-noi-may-cham-cong-voi-may-tinh
title: Cách kết nối máy chấm công với máy tính qua LAN, WiFi, Internet và sửa lỗi không kết nối được
metaTitle: Cách kết nối máy chấm công với máy tính qua LAN, WiFi
metaDescription: Hướng dẫn kết nối máy chấm công với máy tính: đặt IP cùng dải mạng, ping thử, khai báo cổng 4370 và Comm Key trong phần mềm, sửa lỗi không kết nối được.
keywords: kết nối máy chấm công với máy tính, cài đặt kết nối máy chấm công với máy tính, cách kết nối máy chấm công, không kết nối được máy chấm công, máy chấm công không kết nối được phần mềm, đặt ip máy chấm công, kết nối máy chấm công qua wifi, kết nối máy chấm công qua mạng lan
summary: Muốn tải dữ liệu bằng phần mềm thì máy chấm công và máy tính phải "nhìn thấy" nhau trên cùng một mạng. Bài viết hướng dẫn từng bước đặt IP cho máy, kiểm tra bằng lệnh ping, khai báo máy trong phần mềm, các lỗi khiến phần mềm báo không kết nối được và khi nào nên bỏ hẳn máy tính trung gian để máy gửi dữ liệu thẳng lên Internet.
category: Máy chấm công
cover: /images/blog/cach-ket-noi-may-cham-cong-voi-may-tinh.jpg
sortOrder: 116
---
Máy chấm công lưu lượt chấm trong bộ nhớ của nó. Muốn đưa số liệu đó vào phần mềm để tính công, bạn phải **kết nối máy chấm công với máy tính** — hoặc với một máy chủ trên Internet. Phần lớn lỗi "phần mềm báo không kết nối được" không nằm ở máy hay phần mềm, mà ở chỗ hai thiết bị không cùng mạng, sai mật khẩu kết nối hoặc bị tường lửa chặn. Bài này đi lần lượt từ cách kết nối phổ biến nhất (mạng LAN trong văn phòng) đến cách không cần máy tính trung gian.

## Có mấy cách kết nối máy chấm công với máy tính?

| Cách kết nối | Máy cần có | Phù hợp khi |
|---|---|---|
| Cáp mạng LAN (TCP/IP) | Cổng mạng RJ45 | Máy tính và máy chấm công cùng một văn phòng |
| WiFi | Mô-đun WiFi trên máy | Khó kéo dây mạng tới vị trí lắp máy |
| USB (chép file) | Cổng USB trên máy | Chỉ cần lấy dữ liệu, không cần kết nối thường xuyên |
| Internet (ADMS / Cloud Server) | Chức năng ADMS hoặc Push | Muốn xem công từ xa, nhiều chi nhánh, không muốn để máy tính bật |

USB thực chất không phải "kết nối" mà là chép file bằng tay, chi tiết ở bài [lấy dữ liệu máy chấm công ra Excel](/bai-viet/cach-lay-du-lieu-may-cham-cong-ra-excel). Phần dưới tập trung vào LAN và WiFi — hai cách mà phần mềm cài trên máy tính dùng để kéo dữ liệu.

## Chuẩn bị trước khi kết nối

- Máy tính Windows đã cài phần mềm chấm công đi kèm máy (nếu chưa có, xem [tải phần mềm máy chấm công](/bai-viet/tai-phan-mem-may-cham-cong) để chọn đúng bản).
- Máy chấm công đã cắm dây mạng vào cùng modem hoặc switch với máy tính, hoặc đã có tên và mật khẩu WiFi văn phòng.
- Mật khẩu quản trị để vào menu của máy chấm công.
- Biết **dải mạng** của văn phòng: trên máy tính, mở Command Prompt, gõ `ipconfig`, xem dòng IPv4 Address. Ví dụ `192.168.1.25` thì dải mạng là `192.168.1.x`.

## Kết nối máy chấm công với máy tính qua mạng LAN: 5 bước

1. **Đặt IP cho máy chấm công cùng dải với máy tính.** Vào Menu → Kết nối (Comm.) → Ethernet (tên mục khác nhau tùy dòng máy). Chọn một địa chỉ cùng dải nhưng chưa thiết bị nào dùng, ví dụ `192.168.1.201` nếu máy tính là `192.168.1.25`. Mặt nạ mạng `255.255.255.0`, cổng mặc định là địa chỉ modem (thường `192.168.1.1`). Nên tắt DHCP để IP không tự đổi sau khi mất điện.
2. **Ghi lại mật khẩu kết nối (Comm Key).** Cũng trong menu Kết nối. Mặc định thường là `0`. Nếu đã đổi, phần mềm phải nhập đúng con số này, nếu không sẽ báo lỗi kết nối dù mạng thông.
3. **Kiểm tra đường mạng bằng lệnh ping.** Trên máy tính, mở Command Prompt, gõ `ping 192.168.1.201`. Có dòng "Reply from…" nghĩa là hai thiết bị đã thấy nhau; "Request timed out" hoặc "Destination host unreachable" nghĩa là sai dải IP, sai dây hoặc máy chưa nhận cấu hình (thử khởi động lại máy chấm công).
4. **Thêm máy trong phần mềm.** Vào mục quản lý thiết bị / máy chấm công, chọn thêm mới, kiểu kết nối TCP/IP, nhập IP vừa đặt, cổng `4370` (cổng mặc định của máy ZKTeco và Ronald Jack) và mật khẩu kết nối. Bấm kết nối: phần mềm báo thành công và hiện số người dùng, số bản ghi trên máy.
5. **Tải người dùng và dữ liệu chấm công lần đầu.** Tải danh sách người dùng về để ghép với tên nhân viên, sau đó tải lượt chấm. Từ lần sau chỉ cần bấm tải dữ liệu mới.

## Kết nối máy chấm công qua WiFi

Với máy có WiFi, vào Menu → Kết nối → WiFi (hoặc Mạng không dây), chọn tên mạng và nhập mật khẩu. Sau khi máy nhận mạng, xem IP máy được cấp trong cùng mục, đặt IP cố định nếu máy cho phép, rồi làm tiếp từ bước 3 như trên. Hai lưu ý riêng cho WiFi:

- Máy phải bắt **cùng mạng WiFi với máy tính** (không phải mạng WiFi khách, vốn thường bị cách ly với mạng nội bộ).
- Vị trí lắp máy cần sóng ổn định. Sóng yếu khiến kết nối chập chờn, lúc tải được lúc không; khi đó nên kéo dây mạng hoặc thêm bộ phát.

## Phần mềm báo không kết nối được máy chấm công: 8 nguyên nhân thường gặp

| Dấu hiệu | Nguyên nhân hay gặp | Cách xử lý |
|---|---|---|
| Ping không thông | IP máy chấm công khác dải với máy tính | Đặt lại IP cùng dải, cùng mặt nạ mạng |
| Ping lúc được lúc không | Trùng IP với thiết bị khác (camera, máy in) | Đổi sang IP chưa dùng, tắt DHCP |
| Ping thông, phần mềm vẫn báo lỗi | Sai mật khẩu kết nối (Comm Key) | Nhập đúng Comm Key trong phần mềm |
| Ping thông, phần mềm vẫn báo lỗi | Tường lửa Windows hoặc phần mềm diệt virus chặn | Cho phép phần mềm chấm công qua tường lửa |
| Hôm qua chạy, hôm nay mất | Mất điện, máy nhận IP mới do DHCP | Đặt IP cố định cho máy |
| Kết nối được nhưng không tải dữ liệu | Một phần mềm khác đang giữ kết nối với máy | Đóng phần mềm hoặc máy tính khác đang kết nối |
| Máy tính dùng WiFi, máy dùng dây | Hai thiết bị ở hai mạng khác nhau (ví dụ hai modem) | Đưa về cùng một modem / mạng nội bộ |
| Không kết nối được dù mọi thứ đúng | Dây mạng, đầu RJ45 hoặc cổng switch hỏng | Thay dây, cắm cổng khác, nhìn đèn mạng trên máy |

Nếu đã thử hết mà vẫn không được, ghi lại IP máy tính, IP máy chấm công và thông báo lỗi của phần mềm để kỹ thuật kiểm tra nhanh hơn.

## Kết nối máy chấm công với máy tính ở xa có được không?

Cách kết nối LAN ở trên chỉ chạy khi máy tính và máy chấm công **cùng một mạng nội bộ**. Muốn máy tính ở văn phòng chính kéo dữ liệu từ máy ở chi nhánh, bạn phải mở NAT port trên modem chi nhánh và có IP tĩnh hoặc DDNS — cách làm và rủi ro được phân tích kỹ trong bài [4 cách lấy dữ liệu máy chấm công ở nhiều chi nhánh](/bai-viet/cach-lay-du-lieu-may-cham-cong-nhieu-chi-nhanh).

Đơn giản hơn là đảo chiều kết nối: máy có chức năng **ADMS** tự gửi dữ liệu ra Internet lên phần mềm online, nên không cần máy tính trung gian, không cần mở port. Đây là cách [phần mềm máy chấm công SBOX HRM](/tinh-nang/phan-mem-quan-ly-may-cham-cong) hoạt động: bạn chỉ khai báo địa chỉ máy chủ trên máy chấm công một lần, sau đó xem công trên trình duyệt hoặc điện thoại ở bất kỳ đâu. Hướng dẫn cấu hình ADMS từng bước có trong bài [kết nối máy chấm công ZKTeco qua Internet](/bai-viet/ket-noi-may-cham-cong-zkteco-qua-internet).

## Nên giữ máy tính trung gian hay chuyển sang kết nối Internet?

- **Giữ máy tính trung gian** nếu chỉ có một văn phòng, đã có người phụ trách tải dữ liệu định kỳ và máy chấm công đời cũ không có ADMS.
- **Chuyển sang kết nối Internet** nếu bạn muốn xem công khi không ở văn phòng, có từ hai địa điểm, hay mệt vì máy tính hỏng, cài lại Windows là mất phần mềm và dữ liệu.

Khi mua máy mới, hãy hỏi người bán máy có ADMS không. SBOX đang lắp đặt các mẫu kết nối Internet được, xem tại trang [lắp đặt máy chấm công](/lap-dat-may-cham-cong).

## Câu hỏi thường gặp

### Máy chấm công dùng cổng nào để kết nối với máy tính?
Máy ZKTeco và Ronald Jack dùng cổng `4370` cho kết nối TCP/IP với phần mềm trên máy tính. Khi kết nối trong cùng mạng nội bộ, bạn không cần mở cổng này trên modem.

### Không biết IP máy chấm công thì xem ở đâu?
Vào Menu → Kết nối → Ethernet (hoặc WiFi) trên máy chấm công, IP hiện ngay trong mục đó. Một số máy hiện IP ở màn hình thông tin hệ thống.

### Kết nối máy chấm công với máy tính có cần Internet không?
Không. Kết nối LAN chỉ cần máy tính và máy chấm công cùng modem hoặc switch, kể cả khi đường Internet bị đứt. Chỉ cách kết nối ADMS mới cần Internet.

### Một máy chấm công kết nối được với mấy máy tính?
Nhiều máy tính có thể khai báo cùng một máy chấm công, nhưng nên để một máy tính tải dữ liệu tại một thời điểm, vì hai phần mềm cùng kết nối dễ báo bận hoặc lỗi.

### Kết nối máy chấm công với MacBook được không?
Phần mềm đi kèm máy hầu hết chỉ chạy trên Windows. Với MacBook, cách thuận tiện là dùng phần mềm chấm công online chạy trên trình duyệt — xem bài [phần mềm chấm công cho MacBook](/bai-viet/xem-cham-cong-tren-macbook).
