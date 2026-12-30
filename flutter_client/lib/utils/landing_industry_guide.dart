import 'package:flutter/material.dart';

import 'landing_usage_guide.dart';

import '../theme/sbox_tokens.dart';
/// Hướng dẫn chi tiết theo ngành hàng (tab «Ngành hàng» trên trang Hướng dẫn).
/// Mỗi ngành: chọn ngành → khai báo hàng / dịch vụ → quy trình bán → tình huống hay gặp.
const landingIndustrySteps = <LandingUsageGuideStep>[
  LandingUsageGuideStep(
    id: 'ind_choose',
    icon: Icons.category_rounded,
    title: 'Chọn ngành hàng & ý nghĩa từng ngành',
    desc:
        'Ngành hàng quyết định màn bán hàng hiện gì: sơ đồ bàn/ghế/phòng, tính giờ, gửi bếp, gói buổi, hoa hồng. '
        'Chọn đúng ngành trước khi nhập hàng hóa.',
    bullets: [
      'Mở: Thiết lập SBOX → Ngành hàng → chọn ngành → Đổi ngành (lưu ngay, bật sẵn cấu hình mặc định của ngành)',
      'Bán lẻ / Siêu thị — quầy bán, quét mã vạch, cân điện tử, tồn kho. Không có sơ đồ bàn',
      'Nhà hàng / Cafe — sơ đồ bàn, thực đơn, gửi bếp / KDS, QR order tại bàn, hỏi số khách khi mở bàn',
      'Karaoke / Bi-a / Phòng giờ — sơ đồ phòng, tính tiền giờ theo block, gói giờ đếm ngược, tạm dừng / chốt giờ. Bắt buộc chọn phòng khi bán',
      'Salon / Spa / Nail — sơ đồ ghế, dịch vụ, gói liệu trình nhiều buổi, chọn nhân viên làm & hoa hồng',
      'Gym / Yoga — bán thẻ tập (tháng/quý/năm) hoặc gói buổi, check-in hội viên bằng máy chấm công hoặc tại quầy',
      'Khách sạn / Lưu trú — sơ đồ phòng, nhận / trả phòng, tính theo giờ hoặc theo đêm, folio tạm tính, dịch vụ kèm',
      'Sau khi đổi ngành vẫn bật / tắt riêng từng tính năng ở Thiết lập SBOX → nhóm Bán hàng: Màn hình bán hàng (tạm tính, bán khi mất mạng), Bàn, phòng & tính giờ, Ca thu ngân & ngày bán, Hoa hồng & gói buổi. Không nhớ nằm ở đâu thì gõ tên vào ô «Tìm thiết lập»',
    ],
    tip:
        'Đổi ngành xong hãy đóng và mở lại màn Bán hàng. Không thấy sơ đồ bàn / tính giờ → kiểm tra lại ngành và các công tắc ở Thiết lập SBOX → Bàn, phòng & tính giờ.',
    accent: SboxColors.brand600,
    shots: [
      GuideShot('ind-choose-1', afterBullet: 1, caption: '① Ngành đang dùng (có dấu tích). ② Chạm ngành khác để đổi.'),
      GuideShot('ind-choose-2', afterBullet: 1, caption: '① Bấm «Đổi ngành» — lưu ngay và bật sẵn cấu hình mặc định của ngành.'),
      GuideShot('ind-choose-3', afterBullet: 8, caption: '① Ô tìm: gõ tên thiết lập (vd «tạm tính», «số liên») là ra đúng chỗ. ② Nhóm «Bán hàng»: mỗi mục ghi rõ bên trong có gì.'),
    ],
  ),
  LandingUsageGuideStep(
    id: 'ind_retail',
    icon: Icons.shopping_basket_rounded,
    title: 'Bán lẻ / Siêu thị / Tạp hóa',
    desc:
        'Bán nhanh tại quầy: quét mã → thanh toán → in hóa đơn. Quản lý tồn kho, giá vốn, lô / hạn dùng, cân điện tử.',
    bullets: [
      'Thiết lập SBOX → Màn hình bán hàng: Chế độ bán mặc định «Bán nhanh — quét mã, thanh toán ngay» (hoặc «Bán thường» khi cần nhập khách, ghi chú)',
      'Hàng hóa: nhập mã vạch cho từng sản phẩm; nhiều đơn vị (lon / thùng) khai quy đổi và giá riêng',
      'Cân điện tử: Thiết lập SBOX → Tồn kho & cân điện tử, bật «Đọc mã vạch cân điện tử», nhập Đầu mã của cân (vd 20, 21) và Số chữ số mã hàng (PLU) — quét tem cân ra đúng hàng + trọng lượng / thành tiền',
      'Bán hàng: quét hoặc gõ tên (F3) → chỉnh số lượng → F9/Thanh toán → chọn tiền mặt / chuyển khoản / QR → in',
      'Nhiều khách cùng lúc: bấm + để mở hóa đơn mới (HĐ1, HĐ2…), chuyển qua lại không mất giỏ',
      'Khách quen: chọn khách trước khi thanh toán để tích điểm / ghi công nợ',
      'Hết hàng: mặc định chặn khi tồn khả dụng không đủ (tồn trừ phần đang nằm ở hóa đơn tạm HĐ1, HĐ2… chưa thanh toán); muốn bán trước nhập sau thì bật «Cho phép bán khi hết hàng / tồn âm»',
      'Cuối ngày: Báo cáo POS → Tổng kết cuối ngày; bật «Ca thu ngân» nếu nhiều thu ngân giao ca',
    ],
    tip:
        'Nhập hàng NCC (Nhà cung cấp → Nhập hàng) trước khi bán để giá vốn và lợi nhuận đúng.',
    accent: SboxColors.successText,
    shots: [
      GuideShot('ind-retail-1', afterBullet: 1, caption: '① Chế độ bán mặc định: «Bán nhanh — quét mã, thanh toán ngay».'),
      GuideShot('ind-retail-2', afterBullet: 3, caption: '① Bật «Đọc mã vạch cân điện tử». ② Số chữ số mã hàng (PLU). ③ Đầu mã của cân (vd 20, 21).'),
    ],
  ),
  LandingUsageGuideStep(
    id: 'ind_restaurant',
    icon: Icons.restaurant_rounded,
    title: 'Nhà hàng / Cafe / Trà sữa',
    desc:
        'Bán theo bàn: mở bàn → gọi món → gửi bếp → tạm tính → thanh toán. Hỗ trợ topping, ghi chú nhanh, QR order tại bàn, màn hình bếp.',
    bullets: [
      'Tạo bàn: Thiết lập SBOX → Sơ đồ bàn / ghế / phòng → «Tạo bàn nhanh» hoặc «Thêm bàn», chia theo khu (Tầng 1, Sân vườn…); chạm vào bàn để sửa / xóa',
      'Thực đơn: món + nhóm món; món có topping (thêm trân châu, size…) và «Hàng thành phần — định lượng» để trừ kho nguyên liệu',
      'Mở bàn: chạm bàn trống → nhập Số khách (nếu bật hỏi số khách) → Vào chọn món / dịch vụ',
      'Báo bếp: gọi món xong bấm «Báo bếp»; gọi thêm chỉ gửi phần mới. Bếp xem trên Màn hình bếp (KDS): bắt đầu nấu bấm «Bắt đầu làm», xong bấm «Ra món»',
      'Tạm tính: in phiếu tạm tính cho khách xem trước khi trả tiền (cần bật «Cho phép tạm tính»)',
      'Chuyển bàn, Gộp bàn vào đây, Tách bàn / Tách hóa đơn: bấm «⋯» trên ô bàn để mở menu thao tác',
      'QR order tại bàn: khách quét QR trên bàn gọi món; tùy chọn chỉ gọi khi đã mở bàn, giới hạn GPS trong quán, xác nhận order, tự in phiếu bếp',
      'Kho: món đã gọi ở bàn chưa trừ kho, chỉ giữ chỗ (bàn khác không bán được phần đó); thanh toán bàn mới trừ nguyên liệu / hàng',
      'Thanh toán xong bàn tự về trống; «Trả về bàn trống» khi khách đi mà chưa gọi món',
    ],
    tip:
        'Nhiều máy (thu ngân + điện thoại phục vụ) cùng bán: bật «Khóa đơn tạm đa máy» để 2 người không sửa cùng một bàn.',
    accent: Color(0xFFC62828),
    shots: [
      GuideShot('ind-restaurant-1', afterBullet: 1, caption: '① Đặt tên nhóm / khu (vd Tầng 2); muốn bàn có tên riêng thì gõ «Tên bàn» (vd VIP). ② Chọn số bàn trong nhóm và số bắt đầu. ③ Bấm «Tạo» — hệ thống tạo sẵn cả dãy bàn.'),
      GuideShot('ind-restaurant-2', afterBullet: 3, caption: '① Chạm bàn trống → chọn số khách. ② Bấm «Mở bàn» rồi vào chọn món.'),
    ],
  ),
  LandingUsageGuideStep(
    id: 'ind_room_hourly',
    icon: Icons.mic_external_on_rounded,
    title: 'Karaoke / Bi-a / Phòng giờ',
    desc:
        'Tính tiền giờ theo phòng / bàn: đếm giờ từ lúc mở, làm tròn theo block, cộng đồ uống. Có gói giờ bán trước đếm ngược, tạm dừng và chốt tiền giờ.',
    bullets: [
      'Tạo dịch vụ tính giờ: Hàng hóa → Thêm dịch vụ → mục «Tính tiền theo thời gian (phòng / bàn)» → bật «Số lượng tính theo thời gian sử dụng?», chọn «Giá tính theo» Giờ / Phút; tính theo block thì bật «Giá bán được thiết lập cho từng block?» (karaoke / bi-a)',
      'Khai báo: giá mỗi giờ (hoặc block), Phí mở phòng + số phút đã gồm, block làm tròn (vd 15 phút), phút tối thiểu, ân hạn',
      'Thiết lập SBOX → Bàn, phòng & tính giờ: chọn «Món tính giờ tự thêm khi mở phòng» → mở phòng là có sẵn dòng tiền giờ',
      'Mở phòng: chạm phòng trống → đồng hồ bắt đầu chạy, ô phòng hiện thời gian đã dùng; tiền giờ tự cập nhật trên hóa đơn',
      'Tạm dừng tính giờ / Tiếp tục tính giờ: khách ra ngoài, mất điện… khoảng dừng không tính tiền',
      'Chốt tiền giờ: khách xin tính tiền nhưng còn ngồi — đồng hồ dừng tại giờ chốt, ô phòng hiện «Chốt hh:mm». «Mở chốt giờ» để tính tiếp (khoảng đã chốt không tính)',
      'Gói giờ đếm ngược (vd gói 1 giờ): dịch vụ nhập «Thời lượng gói (phút)», «Báo trước khi hết» và «Dịch vụ tính quá giờ». Trên hóa đơn bấm ▶ Bắt đầu → đếm ngược; sắp hết máy báo, hết giờ báo và tự thêm dòng quá giờ',
      'Đồng hồ riêng từng dòng: mỗi dòng dịch vụ tính giờ có nút Bắt đầu / Dừng / Kết thúc / Tính tiếp — dùng khi 1 phòng có nhiều bàn bi-a hoặc thêm giờ riêng',
      'Chuyển phòng giữ nguyên giờ đã dùng; thanh toán xong phòng về trống',
    ],
    tip:
        'Ô phòng: xanh = đang chạy, vàng = sắp hết gói, đỏ = hết giờ / quá giờ, tím = đã chốt giờ.',
    accent: Color(0xFF6A1B9A),
    shots: [
      GuideShot('ind-room-hourly-3', afterBullet: 1, caption: '① Bật «Số lượng tính theo thời gian sử dụng?». ② Giá bán 1 giờ, tính theo giờ hoặc phút. ③ Block làm tròn (vd 15 phút) và số phút tính tối thiểu.'),
      GuideShot('ind-room-hourly-1', afterBullet: 4, caption: '① Phòng đang hát: đồng hồ chạy, tiền giờ tự cộng. ② Phòng đã chốt tiền giờ (tím): đồng hồ dừng ở giờ chốt. ③ Phòng tạm dừng tính giờ (vàng).'),
      GuideShot('ind-room-hourly-2', afterBullet: 5, caption: '① Bấm «⋯» trên ô phòng đang mở. ② «Chốt tiền giờ» khi khách xin tính tiền nhưng còn ngồi. ③ «Tạm dừng tính giờ» khi khách ra ngoài.'),
    ],
  ),
  LandingUsageGuideStep(
    id: 'ind_salon',
    icon: Icons.spa_rounded,
    title: 'Salon / Spa / Nail / Barber',
    desc:
        'Sơ đồ ghế / giường, lịch hẹn, dịch vụ theo lần hoặc liệu trình nhiều buổi, chọn nhân viên làm để tính hoa hồng.',
    bullets: [
      'Ghế / giường: tạo ở Thiết lập SBOX → Sơ đồ bàn / ghế / phòng (loại Ghế); Lịch hẹn: đặt theo ngày – giờ – dịch vụ – khách',
      'Dịch vụ lẻ: Cách tính «Giá cố định» (cắt, gội) hoặc tính giờ (massage theo giờ) — dịch vụ tính giờ có đồng hồ Bắt đầu / Dừng / Kết thúc trên từng dòng',
      'Gói liệu trình: dịch vụ chọn «Cách tính giá dịch vụ: Theo buổi / liệu trình», nhập «Số buổi trong gói» (vd 10) và «Hạn gói (ngày)». Bán gói có gắn khách → khách được cộng buổi',
      'Combo liệu trình: tạo Combo gồm nhiều dịch vụ (vd 10 buổi massage + 5 buổi đắp mặt) — mỗi thành phần có số buổi riêng',
      'Trừ buổi: trên màn bán bấm nút «Trừ buổi» → chọn khách → chọn gói → chọn NV làm buổi → xác nhận trừ 1 buổi',
      'Chọn nhân viên: bấm «Chọn NV hoa hồng» dưới tên dịch vụ trên hóa đơn → chọn NV; combo chọn NV cho từng dịch vụ thành phần. Bật «Bắt buộc chọn NV trên dịch vụ» nếu muốn bắt buộc',
      'Tạm dừng / chốt giờ trên sơ đồ ghế có sẵn khi cửa hàng bật tính tiền giờ',
      'Xem hoa hồng: Báo cáo POS → Hoa hồng nhân viên (theo NV, theo dịch vụ, xuất Excel)',
    ],
    tip:
        'Khách mua gói phải được chọn trên hóa đơn — không có khách thì không cộng buổi được.',
    accent: Color(0xFFAD1457),
    shots: [
      GuideShot('ind-salon-1', afterBullet: 1, caption: '① «Tạo ghế nhanh» (cả dãy theo khu) hoặc «Thêm ghế» (từng ghế / giường). ② Ghế đang phục vụ hiện thời gian làm và tiền tạm tính.'),
      GuideShot('ind-salon-2', afterBullet: 3, caption: '① Cách tính giá: «Theo buổi / liệu trình», nhập số buổi trong gói (vd 10). ② Hạn dùng gói (ngày).'),
    ],
  ),
  LandingUsageGuideStep(
    id: 'ind_commission',
    icon: Icons.volunteer_activism_rounded,
    title: 'Hoa hồng nhân viên: tính 1 lần hay mỗi buổi',
    desc:
        'Mỗi hàng hóa / dịch vụ / combo tự khai cách tính hoa hồng. Gói liệu trình chọn tính 1 lần khi bán hoặc tính cho người làm từng buổi.',
    bullets: [
      'Bật: Thiết lập SBOX → Hoa hồng & gói buổi → «Chọn nhân viên làm dịch vụ khi bán»',
      'Sản phẩm → mục «Hoa hồng nhân viên»: % trên doanh thu dòng / phần combo, Số tiền cố định / 1 lần, hoặc % trên giá niêm yết',
      '«1 lần khi bán»: hoa hồng ghi ngay khi thanh toán cho NV được chọn trên hóa đơn. Combo: tiền combo chia theo giá niêm yết từng thành phần, mỗi thành phần tính theo NV được chọn',
      '«Mỗi buổi làm»: lúc bán gói không cần chọn NV. Mỗi lần trừ buổi, NV làm buổi đó nhận hoa hồng; tiền 1 buổi = tiền bán gói (hoặc phần combo) ÷ số buổi',
      'Ví dụ: gói 10 buổi giá 3.000.000đ, hoa hồng 10% «Mỗi buổi làm» → mỗi buổi NV làm nhận 30.000đ',
      'Tiền cố định khi chọn «Mỗi buổi làm» là số tiền cho mỗi buổi',
      'Combo chọn «Mỗi buổi làm»: chỉ các liệu trình nhiều buổi tính theo buổi; hàng hóa và dịch vụ 1 lần trong combo vẫn tính lúc bán',
      'Báo cáo hoa hồng lọc theo ngày làm buổi (không theo ngày bán gói)',
    ],
    tip:
        'Thẻ tập theo tháng / năm (gym) không chia được theo buổi — hãy dùng «1 lần khi bán».',
    accent: Color(0xFF00838F),
    shots: [
      GuideShot('ind-commission-2', afterBullet: 1, caption: '① Bật «Chọn nhân viên làm dịch vụ khi bán» ở Thiết lập SBOX → Hoa hồng & gói buổi.'),
      GuideShot('ind-commission-1', afterBullet: 2, caption: '① Cách tính hoa hồng (vd % trên doanh thu dòng) và mức %. ② Gói nhiều buổi: tính «1 lần khi bán» hoặc «Mỗi buổi làm».'),
    ],
  ),
  LandingUsageGuideStep(
    id: 'ind_gym',
    icon: Icons.fitness_center_rounded,
    title: 'Gym / Yoga / Fitness',
    desc:
        'Bán thẻ tập theo thời gian hoặc gói buổi, hội viên check-in bằng vân tay / khuôn mặt trên máy chấm công ZKTeco (tách riêng chấm công nhân viên).',
    bullets: [
      'Thẻ tháng / quý / năm: dịch vụ bật «Thẻ tập theo thời gian (không giới hạn buổi)» và nhập hạn dùng (30 / 90 / 365 ngày). Mua thêm tự gia hạn nối tiếp',
      'Gói buổi (vd 12 buổi PT): nhập Số buổi + hạn dùng; mỗi lần tập trừ 1 buổi',
      'Bán thẻ: chọn khách (hội viên) → thêm thẻ → thanh toán → khách được cộng thẻ / buổi',
      'Check-in hội viên: menu Check-in hội viên → tab «Hội viên trên máy» → đẩy hội viên lên máy chấm công (mã PIN = số điện thoại bỏ số 0 đầu; không có số di động → mã từ 90000001, không lẫn với nhân viên) → đăng ký vân tay / khuôn mặt',
      'Hội viên chấm máy: hệ thống tự kiểm tra thẻ còn hạn / còn buổi, ghi lượt tập và trừ buổi (thẻ thời gian chỉ ghi lượt)',
      'Check-in tại quầy: tìm hội viên và bấm Check-in khi khách quên thẻ / máy lỗi',
      'Tab «Lượt tập»: ai vào tập lúc nào; tab «Tổng hợp»: số lượt, thẻ / gói còn lại, ngày hết hạn để gọi gia hạn',
      'Máy chấm công dùng chung: lượt chấm của hội viên không vào bảng công nhân viên',
      'Bảo lưu thẻ (ốm, công tác): thẻ hội viên → «Thẻ / gói» → Bảo lưu N ngày; hết bảo lưu hạn thẻ tự cộng thêm',
      'Thẻ sáng / giờ thấp điểm: nhập «Khung giờ tập» (vd 05:00-16:00) ở dịch vụ thẻ — quét ngoài giờ không vào được',
      'Nhắc gia hạn: tab «Hội viên trên máy» → «Cần nhắc gia hạn» → gọi / Zalo kèm tin nhắn soạn sẵn',
      'Vé tập thử / vé ngày: dịch vụ gói 1 buổi, hạn 1 ngày; buổi PT: gói buổi riêng + trừ buổi có chọn huấn luyện viên (tính hoa hồng)',
    ],
    tip:
        'Hội viên check-in bị từ chối: xem thông báo «cần kiểm tra» — thường do thẻ hết hạn hoặc hết buổi.',
    accent: Color(0xFFEF6C00),
    shots: [
      GuideShot('ind-gym-1', afterBullet: 1, caption: '① Bật «Thẻ tập theo thời gian (không giới hạn buổi)». ② Hạn thẻ (ngày): 30 / 90 / 365.'),
      GuideShot('ind-gym-3', afterBullet: 4, caption: '① Hội viên trên máy: thẻ / gói còn hạn, số vân tay / khuôn mặt, nút lấy vân tay, lấy khuôn mặt, gỡ khỏi máy. ② «Cần nhắc gia hạn»: hội viên sắp hết thẻ. ③ Thêm hội viên lên máy chấm công.'),
      GuideShot('ind-gym-2', afterBullet: 6, caption: '① Hôm nay: đang tập, lượt tập, hội viên, cần kiểm tra — chạm để lọc. ② Lượt bị từ chối (thẻ hết hạn) hiện đỏ kèm lý do. ③ «Check-in tại quầy» khi khách quên thẻ / máy lỗi.'),
    ],
  ),
  LandingUsageGuideStep(
    id: 'ind_hotel',
    icon: Icons.hotel_rounded,
    title: 'Khách sạn / Nhà nghỉ / Homestay',
    desc:
        'Sơ đồ phòng, nhận phòng – trả phòng, tính theo giờ hoặc theo đêm, folio cộng dồn dịch vụ (minibar, giặt ủi), khai báo khách lưu trú.',
    bullets: [
      'Dịch vụ tiền phòng: bật «Số lượng tính theo thời gian sử dụng?», «Giá tính theo» chọn «Ngày / đêm» cho qua đêm, «Giờ» cho nghỉ giờ — mỗi hạng phòng một dịch vụ giá riêng',
      'Tính theo đêm: Thiết lập SBOX → Bàn, phòng & tính giờ, bật «Tính tiền phòng theo đêm», đặt Giờ nhận phòng / Giờ trả phòng và «Ân hạn (phút)» để trả trễ ít phút không tính thêm đêm. Tắt = tính theo khối 24 giờ kể từ lúc nhận',
      '«Bán qua nửa đêm» (Thiết lập SBOX → Ca thu ngân & ngày bán): đặt ngày bán bắt đầu lúc 12:00 để doanh thu đêm không bị chia 2 ngày',
      'Nhận phòng: chạm phòng trống → nhập số khách → thêm tiền phòng; «Khách lưu trú (tạm trú)» để lưu thông tin giấy tờ khách',
      'Trong thời gian ở: thêm minibar, giặt ủi… vào folio; in tạm tính cho khách xem',
      'Đặt phòng trước: Lịch đặt phòng — giữ phòng, nhận cọc; hủy đặt có xử lý cọc',
      'Trả phòng: mở folio → kiểm tra số đêm / giờ tự tính → thanh toán → phòng về trống',
      'Chuyển phòng giữ nguyên folio và giờ nhận phòng',
    ],
    tip: 'Mỗi hạng phòng (đơn, đôi, VIP) nên là một dịch vụ riêng để báo cáo doanh thu theo hạng phòng.',
    accent: Color(0xFF4E342E),
    shots: [
      GuideShot('ind-hotel-3', afterBullet: 1, caption: '① Dịch vụ tiền phòng: bật «Số lượng tính theo thời gian sử dụng?». ② Giá 1 đêm và «Giá tính theo: Ngày / đêm» — bảng xem trước cho biết ở bao lâu tính mấy đêm.'),
      GuideShot('ind-hotel-4', afterBullet: 2, caption: '① Bật «Tính tiền phòng theo đêm». ② Giờ nhận phòng, giờ trả phòng, trả muộn tính ½ đêm, ân hạn (phút).'),
      GuideShot('ind-hotel-1', afterBullet: 4, caption: '① Phòng trống — chạm để nhận phòng. ② Phòng đang có khách: thời gian ở, tiền phòng + dịch vụ, số khách.'),
      GuideShot('ind-hotel-2', afterBullet: 4, caption: '① Bấm «⋯» trên ô phòng đang ở. ② «Khách lưu trú (tạm trú)» để lưu thông tin giấy tờ khách.'),
    ],
  ),
  LandingUsageGuideStep(
    id: 'ind_docs_log',
    icon: Icons.fact_check_rounded,
    title: 'Mẫu hợp đồng / Word & Lịch sử thao tác',
    desc:
        'Dùng cho mọi ngành: in hợp đồng, phiếu dịch vụ từ file Word của bạn; tra lại ai đã bán, sửa, xóa gì trong 30 ngày.',
    bullets: [
      'Mẫu Word: Thiết lập SBOX → Mẫu in → Thêm mẫu → «Tải file Word của bạn» (.docx; file PDF hãy mở bằng Word rồi Lưu thành .docx). Hệ thống giữ nguyên bố cục gốc và AI tự gợi ý chỗ gắn trường dữ liệu (tên khách, SĐT, ngày, tổng tiền, bảng hàng…)',
      'Các tab: «Mẫu gốc» (file bạn tải) · «Soạn mẫu» (bấm vào chữ để chèn / đổi / bỏ trường) · «Mẫu gắn trường» · «Bản in thử» (điền dữ liệu mẫu) — không cần sửa code',
      'In từ hóa đơn: chọn mẫu Word khi in; ảnh (logo, chữ ký) và bảng hàng tự điền',
      'Lịch sử thao tác: menu Lịch sử thao tác — lọc theo ngày, nhân viên, chức năng, loại thao tác (thêm / sửa / xóa), xem giá trị trước và sau, xuất Excel',
      'Lịch sử lưu 30 ngày, tách riêng từng cửa hàng',
    ],
    tip: 'Kết hợp Lịch sử thao tác với Lịch sử hủy / trả để đối chiếu khi lệch tiền cuối ca.',
    accent: Color(0xFF37474F),
    shots: [
      GuideShot('ind-docs-log-1', afterBullet: 1, caption: '① Mẫu in → «Thêm mẫu» → «Tải file Word của bạn» (.docx).'),
      GuideShot('ind-docs-log-2', afterBullet: 4, caption: '① Lọc theo người thao tác và chức năng. ② Mỗi dòng: thêm / sửa / xóa gì, ai làm, lúc nào. ③ Xuất Excel.'),
      GuideShot('ind-docs-log-3', afterBullet: 4, caption: '① Ai thao tác, vai trò, thiết bị. ② Giá trị trước → sau của từng trường.'),
    ],
  ),
];

/// Từ khóa tìm nhanh cho tab Ngành hàng.
const landingIndustryKeywords = <String, List<String>>{
  'ind_choose': ['ngành hàng', 'đổi ngành', 'chế độ bán', 'cấu hình ngành'],
  'ind_retail': ['bán lẻ', 'siêu thị', 'tạp hóa', 'mã vạch', 'cân điện tử', 'plu', 'tồn âm'],
  'ind_restaurant': ['nhà hàng', 'cafe', 'quán', 'trà sữa', 'bàn', 'gửi bếp', 'kds', 'qr order', 'topping'],
  'ind_room_hourly': [
    'karaoke', 'bi-a', 'bida', 'phòng giờ', 'tính giờ', 'block', 'gói giờ', 'đếm ngược',
    'quá giờ', 'chốt giờ', 'tạm dừng', 'playstation',
  ],
  'ind_salon': ['salon', 'spa', 'nail', 'barber', 'tóc', 'liệu trình', 'trừ buổi', 'lịch hẹn', 'ghế'],
  'ind_commission': ['hoa hồng', 'commission', 'nhân viên làm', 'mỗi buổi', 'tour', 'kỹ thuật viên'],
  'ind_gym': ['gym', 'yoga', 'fitness', 'thẻ tập', 'hội viên', 'check-in', 'pt', 'gói buổi'],
  'ind_hotel': ['khách sạn', 'nhà nghỉ', 'homestay', 'nhận phòng', 'trả phòng', 'theo đêm', 'folio', 'lưu trú'],
  'ind_docs_log': ['hợp đồng', 'mẫu word', 'docx', 'lịch sử thao tác', 'nhật ký', 'ai sửa', 'ai xóa'],
};
