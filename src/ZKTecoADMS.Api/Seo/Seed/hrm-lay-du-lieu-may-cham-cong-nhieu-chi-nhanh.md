---
site: hrm
slug: cach-lay-du-lieu-may-cham-cong-nhieu-chi-nhanh
title: 4 cách lấy dữ liệu máy chấm công ở nhiều chi nhánh: thủ công, USB, NAT port và SBOX HRM
metaTitle: Lấy dữ liệu máy chấm công nhiều chi nhánh: USB, NAT, ADMS
metaDescription: So sánh 4 cách lấy dữ liệu máy chấm công từ các chi nhánh: tải thủ công, USB, mở NAT port 4370 với IP tĩnh/DDNS và máy tự gửi qua Internet về SBOX HRM.
keywords: lấy dữ liệu máy chấm công nhiều chi nhánh, lấy dữ liệu máy chấm công từ xa, nat port máy chấm công, mở port máy chấm công 4370, máy chấm công ip tĩnh, ddns máy chấm công, tải dữ liệu máy chấm công qua internet, kết nối máy chấm công từ xa
summary: Mỗi chi nhánh một máy chấm công thì cuối tháng lấy dữ liệu bằng cách nào? Bài viết so sánh chi tiết 4 cách đang được dùng: chi nhánh tự tải rồi gửi file, chép USB, mở NAT port để phần mềm ở văn phòng kéo dữ liệu từ xa, và để máy tự gửi lên SBOX HRM qua Internet — kèm hướng dẫn cấu hình, rủi ro và cách chọn.
category: Máy chấm công
cover: /images/blog/cach-lay-du-lieu-may-cham-cong-nhieu-chi-nhanh.jpg
sortOrder: 115
---
Khi doanh nghiệp có từ hai địa điểm trở lên, câu hỏi khó nhất không phải là mua máy chấm công nào, mà là **lấy dữ liệu máy chấm công ở các chi nhánh về văn phòng bằng cách nào** cho nhanh, đủ và không sai. Hiện có bốn cách phổ biến: chi nhánh tải thủ công rồi gửi file, chép bằng USB, mở NAT port để phần mềm ở văn phòng kéo dữ liệu từ xa, và để máy tự gửi lên phần mềm online như SBOX HRM.

Bài viết đi qua từng cách: làm thế nào, tốn gì, hỏng ở đâu và hợp với mô hình nào. Phần NAT port có hướng dẫn cấu hình cụ thể vì đây là cách nhiều kỹ thuật viên vẫn dùng nhưng cũng là cách hay lỗi nhất.

## Vì sao máy chấm công ở chi nhánh khó lấy dữ liệu?

Máy chấm công đời cũ (và cả nhiều máy đời mới nếu không cấu hình) chỉ **chờ được hỏi**: phần mềm trên máy tính phải kết nối vào địa chỉ IP của máy trong mạng nội bộ, thường là `192.168.1.201` cổng `4370`, rồi mới tải được lượt chấm. Máy tính ở văn phòng và máy chấm công ở chi nhánh nằm ở **hai mạng khác nhau**, cách nhau bởi modem của hai nhà mạng, nên phần mềm ở văn phòng không "nhìn thấy" máy ở chi nhánh.

Mọi cách dưới đây đều là một lời giải cho bài toán đó: hoặc mang dữ liệu đi bằng tay, hoặc đục một đường từ văn phòng vào mạng chi nhánh, hoặc đảo chiều để máy tự gửi ra ngoài.

## Cách 1: Chi nhánh tự tải dữ liệu rồi gửi file (thủ công)

Mỗi chi nhánh có một máy tính cài phần mềm đi kèm máy chấm công. Cuối kỳ, người phụ trách ở chi nhánh tải dữ liệu qua mạng LAN, xuất Excel rồi gửi email hoặc Zalo về văn phòng. Kế toán gom các file lại thành bảng công chung.

**Ưu điểm**
- Không cần cấu hình mạng gì thêm, máy cũ đời nào cũng làm được.
- Chi phí thấp nếu chi nhánh đã có sẵn máy tính.

**Nhược điểm**
- Phụ thuộc vào người ở chi nhánh: nghỉ phép, quên gửi, gửi nhầm kỳ là thiếu dữ liệu.
- Mỗi chi nhánh xuất một kiểu file, cột khác nhau, ghép bằng tay rất dễ lệch.
- File Excel sửa được trước khi gửi, khó kiểm soát gian lận công.
- Văn phòng không biết máy ở chi nhánh hỏng cho đến khi nhận file trống.

**Phù hợp**: 2–3 chi nhánh, ít nhân viên, có người tin cậy ở mỗi nơi.

## Cách 2: Chép dữ liệu bằng USB

Gần như máy chấm công nào cũng có cổng USB. Người phụ trách cắm USB vào máy, vào **Menu → Quản lý USB (USB Manager) → Tải xuống → Dữ liệu chấm công**, máy ghi ra file (thường là `attlog.dat` hoặc file có số serial máy), rồi mang USB về máy tính để nhập vào phần mềm. Cách làm chi tiết từng bước có trong bài [3 cách lấy dữ liệu máy chấm công ra Excel](/bai-viet/cach-lay-du-lieu-may-cham-cong-ra-excel).

**Ưu điểm**
- Không cần mạng, không cần máy tính ở chi nhánh.
- Dùng được khi máy mất kết nối hoàn toàn, là cách "cứu dữ liệu" cuối cùng.

**Nhược điểm**
- Phải có người đến tận máy mỗi kỳ; chuỗi cửa hàng ở nhiều tỉnh thì gần như không khả thi.
- Một số máy kén USB (chỉ nhận định dạng FAT32, dung lượng nhỏ).
- File thô cần phần mềm của hãng đọc, không mở thẳng bằng Excel được.
- Không xem được công trong tháng, chỉ biết khi đã chép về.

**Phù hợp**: dự phòng khi các cách khác gặp sự cố, hoặc chi nhánh rất nhỏ không có mạng.

## Cách 3: Mở NAT port để lấy dữ liệu máy chấm công từ xa

Đây là cách "đục đường" từ văn phòng vào chi nhánh: cấu hình modem ở chi nhánh chuyển tiếp (NAT, port forwarding) một cổng từ Internet vào máy chấm công. Phần mềm cài trên máy tính ở văn phòng sẽ kết nối tới **địa chỉ IP công cộng của chi nhánh** và cổng đó để tải dữ liệu như thể máy chấm công nằm ngay trong văn phòng.

### Cấu hình NAT port máy chấm công từng bước

1. **Đặt IP tĩnh nội bộ cho máy chấm công**: vào **Menu → Kết nối (Comm.) → Ethernet**, tắt DHCP, đặt IP cố định (ví dụ `192.168.1.201`), mặt nạ mạng `255.255.255.0`, cổng mặc định (gateway) là địa chỉ modem, thường `192.168.1.1`. Nếu để DHCP, mỗi lần modem khởi động lại máy có thể nhận IP khác và đường NAT bị gãy.
2. **Đặt mật khẩu kết nối (Comm Key)**: cũng trong menu Kết nối, đổi mật khẩu kết nối khác `0`. Khi đã mở cổng ra Internet, đây là lớp bảo vệ duy nhất của máy.
3. **Mở port trên modem**: đăng nhập trang quản trị modem, vào mục NAT / Port Forwarding / Virtual Server, tạo một quy tắc: cổng ngoài (ví dụ `4371`) → IP `192.168.1.201` cổng trong `4370`, giao thức TCP và UDP. Chi nhánh có hai máy thì máy thứ hai dùng cổng ngoài khác (`4372` → máy thứ hai cổng `4370`).
4. **Có địa chỉ cố định từ Internet**: hầu hết gói cước gia đình, cửa hàng dùng **IP động**, đổi sau mỗi lần khởi động lại modem. Có hai lựa chọn: đăng ký **IP tĩnh** với nhà mạng (thường phải lên gói doanh nghiệp, có phí hàng tháng), hoặc dùng **DDNS** (tên miền động) — modem hay một dịch vụ DDNS tự cập nhật tên miền theo IP mới, phần mềm kết nối bằng tên miền thay vì IP.
5. **Khai báo trên phần mềm ở văn phòng**: thêm máy chấm công với địa chỉ là IP tĩnh hoặc tên miền DDNS của chi nhánh, cổng là cổng ngoài vừa mở (`4371`), mật khẩu kết nối như bước 2. Bấm kết nối, tải dữ liệu.

### Những lỗi hay gặp khi dùng NAT port

- **Nhà mạng dùng CGNAT**: một số gói cước không cấp IP công cộng thật cho modem, IP ở cổng WAN của modem là dạng nội bộ (thường bắt đầu bằng `100.64.` đến `100.127.`, hoặc `10.`). Khi đó mở port trên modem không có tác dụng; phải đề nghị nhà mạng cấp IP công cộng hoặc đổi gói.
- **Modem bị reset hoặc thay mới**: kỹ thuật nhà mạng đến sửa, thay modem là mất toàn bộ quy tắc NAT, đến cuối tháng mới phát hiện.
- **Hai lớp modem**: chi nhánh có modem nhà mạng và thêm một router WiFi phía sau, phải mở port ở cả hai lớp hoặc chuyển modem sang chế độ bridge.
- **Kết nối chập chờn**: giao thức của máy chấm công vốn thiết kế cho mạng nội bộ, đi qua Internet hay bị ngắt khi tải dữ liệu lớn.
- **Phải có máy tính bật ở văn phòng** để phần mềm kéo dữ liệu; máy tính tắt thì không có dữ liệu mới.

### Rủi ro bảo mật cần biết

Mở cổng `4370` ra Internet nghĩa là **bất kỳ ai dò được IP và cổng đều có thể thử kết nối vào máy chấm công**. Với mật khẩu kết nối mặc định, người ngoài có thể đọc danh sách nhân viên, tải hoặc xóa dữ liệu chấm công, thậm chí đổi giờ máy. Giao thức này không mã hóa, nên dữ liệu đi qua Internet ở dạng có thể đọc được. Tối thiểu phải đặt mật khẩu kết nối, dùng cổng ngoài khác `4370`, và nếu modem hỗ trợ thì chỉ cho phép IP của văn phòng truy cập cổng đó.

Một biến thể an toàn hơn là **VPN giữa các chi nhánh** (site-to-site): các modem/router hỗ trợ VPN nối mạng chi nhánh về văn phòng như một mạng nội bộ chung, không phải mở cổng máy chấm công ra Internet. Đổi lại cần router hỗ trợ VPN ở mọi chi nhánh và người có kiến thức mạng để cấu hình, bảo trì.

**Phù hợp**: doanh nghiệp đã có IP tĩnh hoặc đội IT riêng, ít chi nhánh, máy chấm công không hỗ trợ kết nối đám mây.

## Cách 4: Máy chấm công tự gửi dữ liệu lên SBOX HRM qua Internet (ADMS)

Cách thứ tư **đảo chiều kết nối**: thay vì văn phòng đi vào chi nhánh để hỏi dữ liệu, máy chấm công **tự gửi từng lượt chấm ra máy chủ** phần mềm qua Internet có sẵn ở chi nhánh. Máy ZKTeco có chức năng **ADMS / Push / Cài đặt máy chủ đám mây** đều làm được việc này.

Vì kết nối đi từ trong ra ngoài, giống như điện thoại vào mạng xem web:

- **Không cần IP tĩnh, không cần DDNS, không mở port** modem ở bất kỳ chi nhánh nào.
- **Không cần máy tính** bật ở văn phòng hay chi nhánh; dữ liệu nằm trên máy chủ, xem bằng điện thoại, MacBook, trình duyệt.
- Lượt chấm về **sau vài giây**, không phải chờ cuối tháng.
- Mất mạng thì máy lưu lại và **tự gửi bù** khi có mạng.
- Phần mềm báo **máy nào đang mất kết nối**, lần gửi dữ liệu gần nhất, để xử lý ngay trong ngày.

### Các bước làm với SBOX HRM

1. Kiểm tra máy: vào **Menu → Kết nối (Comm.)**, nếu có mục **Cài đặt máy chủ đám mây** (Cloud Server Setting) hoặc **ADMS** là dùng được.
2. Cho máy vào mạng bằng dây LAN hoặc WiFi, để DHCP tự nhận IP (không cần IP tĩnh như cách NAT).
3. Khai báo địa chỉ máy chủ SBOX trên máy, gắn máy vào đúng chi nhánh trên phần mềm bằng số serial. Hướng dẫn chi tiết: [kết nối máy chấm công ZKTeco qua Internet](/bai-viet/ket-noi-may-cham-cong-zkteco-qua-internet).
4. Tải danh sách người dùng trên máy về, ghép với hồ sơ nhân viên. Từ đây, thêm, xóa nhân viên trên máy làm luôn từ phần mềm.
5. Lặp lại cho các chi nhánh còn lại. Các bước tổ chức chi nhánh, mã nhân viên chung toàn chuỗi xem trong bài [quản lý máy chấm công nhiều chi nhánh](/bai-viet/quan-ly-may-cham-cong-nhieu-chi-nhanh).

Dữ liệu từ mọi chi nhánh về chung một bảng công, tự ghép với [ca làm việc](/tinh-nang/quan-ly-ca-lam-viec) để tính đi trễ, về sớm, tăng ca và chuyển thẳng sang [bảng lương](/tinh-nang/phan-mem-tinh-luong).

**Phù hợp**: chuỗi cửa hàng, nhà hàng, công ty nhiều văn phòng, đặc biệt khi chi nhánh ở xa và không có người kỹ thuật.

## So sánh 4 cách lấy dữ liệu máy chấm công nhiều chi nhánh

| Tiêu chí | Thủ công gửi file | USB | NAT port | ADMS qua SBOX HRM |
|---|---|---|---|---|
| Cần máy tính ở chi nhánh | Có | Không | Không | Không |
| Cần máy tính bật ở văn phòng | Có | Có | Có | Không |
| Cần IP tĩnh / DDNS | Không | Không | Có | Không |
| Mở port modem | Không | Không | Có | Không |
| Dữ liệu cập nhật | Cuối kỳ | Cuối kỳ | Khi phần mềm kéo | Vài giây |
| Biết máy hỏng ngay | Không | Không | Khi kéo bị lỗi | Có |
| Rủi ro sửa dữ liệu | Cao (file Excel) | Trung bình | Thấp | Thấp |
| Rủi ro bảo mật mạng | Thấp | Thấp | Cao nếu cấu hình sơ sài | Thấp |
| Yêu cầu với máy | Máy nào cũng được | Có cổng USB | Có cổng LAN | Có ADMS / Cloud Server |

## Chi nhánh dùng máy cũ không có ADMS thì sao?

Không bắt buộc thay hết máy cùng lúc. Có thể đi theo lộ trình:

- **Chi nhánh có máy hỗ trợ ADMS**: kết nối lên SBOX HRM ngay.
- **Chi nhánh máy cũ, ít người**: cho nhân viên [chấm công bằng điện thoại](/tinh-nang/cham-cong-khuon-mat-dien-thoai) có xác minh khuôn mặt, GPS hoặc WiFi cửa hàng; bản ghi về cùng bảng công, không cần đợi thay máy.
- **Chi nhánh máy cũ, đông người**: thay bằng máy có ADMS khi máy cũ hết bảo hành hoặc hay lỗi. Tham khảo [máy chấm công không cần máy tính](/bai-viet/may-cham-cong-khong-can-may-tinh) để biết dòng nào dùng được.

Cần thêm máy cho chi nhánh mới? SBOX [cung cấp và lắp đặt máy chấm công](/lap-dat-may-cham-cong) có sẵn ADMS, cấu hình kết nối lên phần mềm ngay khi lắp. Kỹ thuật hỗ trợ qua Zalo 0973 024 042, hoặc [đăng ký dùng thử miễn phí](/register) để kết nối thử một chi nhánh trước.

Ngoài lấy dữ liệu, phần mềm còn phải quản lý chính các máy ở chi nhánh: máy nào mất kết nối, nhân viên mới đã có trên máy chưa, người nghỉ việc đã bị xóa chưa. Xem đầy đủ ở trang [phần mềm máy chấm công online](/tinh-nang/phan-mem-quan-ly-may-cham-cong).

## Câu hỏi thường gặp

### Máy chấm công dùng cổng nào để kết nối từ xa?
Máy ZKTeco dùng cổng 4370 cho phần mềm kéo dữ liệu qua mạng nội bộ. Muốn kéo từ xa phải mở NAT cổng này trên modem chi nhánh. Nếu dùng ADMS, máy gửi ra ngoài qua cổng web thông thường nên không cần mở cổng nào trên modem.

### Không có IP tĩnh có lấy dữ liệu máy chấm công từ xa được không?
Được, bằng hai cách: dùng DDNS để có tên miền theo IP động khi mở NAT port, hoặc dùng máy có ADMS tự gửi dữ liệu lên phần mềm online. Cách ADMS không cần IP tĩnh, DDNS hay mở port.

### Đã mở port đúng mà phần mềm vẫn không kết nối được máy chấm công?
Kiểm tra IP ở cổng WAN của modem: nếu là dạng 100.64.x.x đến 100.127.x.x hoặc 10.x.x.x thì nhà mạng đang dùng CGNAT, mở port không có tác dụng. Kiểm tra thêm router thứ hai phía sau modem, IP nội bộ của máy chấm công có bị đổi và mật khẩu kết nối (Comm Key) trên phần mềm có khớp máy không.

### Mở port máy chấm công ra Internet có an toàn không?
Có rủi ro: ai dò được IP và cổng đều có thể thử kết nối, đọc hoặc xóa dữ liệu nếu máy để mật khẩu kết nối mặc định. Nếu buộc phải dùng, hãy đặt mật khẩu kết nối, đổi cổng ngoài và giới hạn IP truy cập; an toàn hơn là dùng VPN hoặc ADMS.

### Dữ liệu chấm công ở nhiều chi nhánh có ghép được vào một bảng lương không?
Có, nếu tất cả máy gửi về cùng một tài khoản phần mềm và mỗi nhân viên dùng một mã chấm công duy nhất trên toàn chuỗi. SBOX HRM tổng hợp bảng công theo từng chi nhánh hoặc toàn chuỗi và tính lương tự động từ đó.
