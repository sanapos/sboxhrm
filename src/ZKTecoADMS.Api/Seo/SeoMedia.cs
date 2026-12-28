namespace ZKTecoADMS.Api.Seo;

/// <summary>
/// Hình và gợi ý hành động cho từng bài viết / trang tính năng: ảnh mở bài (người thật đang làm đúng việc của bài),
/// hình minh họa trong bài (màn phần mềm thật, máy thật), bước hướng dẫn liên quan và câu mời để lại số.
/// Ảnh dùng chung với trang chủ mới (/trang-chu-hrm, /trang-chu-pos). Ảnh bìa có chữ (CoverImageUrl) chỉ còn dùng khi
/// chia sẻ liên kết (og:image): đặt trong trang thì lặp lại đúng tiêu đề ngay phía trên.
/// Bài mới chưa khai ở đây vẫn có hình theo chuyên mục.
/// </summary>
public static class SeoMedia
{
    /// <param name="At">Giây trong clip trùng đúng ảnh chờ: phát từ đó thì ảnh chuyển thành phim không bị giật hay chồng hình.</param>
    /// <param name="Kind">photo = ảnh chụp; phone = trọn màn điện thoại; screen = màn máy tính; device = máy đã tách nền.</param>
    public sealed record Picture(string Src, int W, int H, string Alt, string Kind = "photo", string? Clip = null,
        double At = 0, int Focus = 24)
    {
        /// <summary>Điểm giữ lại khi cắt ảnh ngang cho thẻ (phần trăm từ trên xuống).</summary>
        public string FocusStyle => Focus == 24 ? "" : $" style=\"object-position:50% {Focus}%\"";
    }

    public sealed record Pick(Picture Hero, Picture? Figure, string? StepId);

    /// <summary>Câu mời trong bài: hỏi đúng việc người đọc đang tìm, chỉ cần số điện thoại.</summary>
    public sealed record Ask(string Title, string Text, string Button);

    static Picture V(string dir, string name, int w, int h, string alt, double at = 0, int focus = 24) =>
        new($"/trang-chu-{dir}/v/{name}.webp", w, h, alt, "photo", $"/trang-chu-{dir}/v/{name}.mp4", at, focus);

    static Picture I(string dir, string name, int w, int h, string alt, string kind = "photo", int focus = 24) =>
        new($"/trang-chu-{dir}/i/{name}.webp", w, h, alt, kind, Focus: focus);

    static readonly Dictionary<string, Picture> HrmPics = new()
    {
        ["dt"] = V("hrm", "cham-dt", 640, 768, "Nhân viên giao hàng quét khuôn mặt trên điện thoại để chấm công", 3.16, focus: 12),
        ["vt"] = V("hrm", "cham-vt", 640, 768, "Ngón tay đặt lên máy chấm công vân tay, màn hình máy báo vào ca", 3.28, focus: 18),
        ["km"] = V("hrm", "cham-km", 640, 768, "Đầu bếp nhìn vào máy chấm công khuôn mặt treo ở cửa bếp", 3.16, focus: 16),
        ["lap"] = V("hrm", "lap-may", 540, 784, "Bàn giao máy chấm công vừa lắp tại văn phòng", 1.84),
        ["cua"] = V("hrm", "ha-cham", 690, 1024, "Nhân viên văn phòng chấm vân tay ở cửa ra vào", 1.72, focus: 20),
        ["phieu"] = V("hrm", "ha-phieu", 634, 1024, "Nhân viên xem phiếu lương trên điện thoại", 2.84, focus: 14),
        ["ketoan"] = V("hrm", "lan-luong", 690, 1024, "Kế toán đối chiếu bảng lương trên máy tính", 1.2),
        ["chu"] = V("hrm", "minh-xem", 660, 1020, "Chủ doanh nghiệp xem bảng công trên điện thoại", 3, focus: 20),
        ["cafe"] = V("hrm", "quan-cafe", 540, 822, "Chủ quán cà phê và nhân viên trong ca", 2),
        ["shop"] = V("hrm", "cua-hang", 540, 822, "Nhân viên cửa hàng đang phục vụ khách", 2),
        ["spa"] = V("hrm", "spa", 540, 822, "Kỹ thuật viên spa đang chăm sóc khách", 2, focus: 0),
        ["duong"] = V("hrm", "thi-truong", 560, 794, "Nhân viên thị trường trên xe máy", 1),
        ["gps"] = new("/trang-chu-hrm/v/tuan-gps.webp", 540, 822, "Nhân viên làm ngoài công ty chấm công bằng điện thoại"),
        ["vp"] = V("hrm", "van-phong", 540, 802, "Nhân viên văn phòng làm việc cùng nhau", 2.52, focus: 62),
        ["xuong"] = I("hrm", "xuong", 640, 889, "Công nhân may trong xưởng sản xuất"),
        ["l02"] = I("hrm", "lap-02", 560, 602, "Máy chấm công lắp ở cửa kính văn phòng"),
        ["l03"] = I("hrm", "lap-03", 560, 747, "Máy chấm công khuôn mặt ZKTeco vừa mở hộp"),
        ["l04"] = I("hrm", "lap-04", 560, 747, "Máy chấm công vân tay đã treo tường và cấp nguồn"),
        ["l05"] = I("hrm", "lap-05", 560, 747, "Máy chấm công vân tay cài đặt xong, chờ lắp", focus: 45),
        ["l06"] = I("hrm", "lap-06", 560, 747, "Máy chấm công treo tường cạnh ổ cắm điện", focus: 42),
        ["l08"] = I("hrm", "lap-08", 560, 552, "Máy chấm công lắp ở lối vào văn phòng"),
        ["l09"] = I("hrm", "lap-09", 560, 747, "Máy chấm công khuôn mặt lắp cạnh cửa phòng làm việc", focus: 52),
        ["l10"] = I("hrm", "lap-10", 560, 747, "Máy chấm công khuôn mặt lắp trên vách gỗ", focus: 42),
        ["m-mat"] = I("hrm", "may-senseface", 169, 449, "Máy chấm công khuôn mặt ZKTeco SenseFace 2A", "device"),
        ["m-tay"] = I("hrm", "may-lx35", 640, 457, "Máy chấm công vân tay ZKTeco", "device"),
        ["s-cong"] = I("hrm", "app-cong", 1440, 800, "Bảng tổng hợp chấm công theo ca trên SBOX HRM", "screen"),
        ["s-luong"] = I("hrm", "app-luong", 1440, 800, "Bảng tổng hợp lương trên SBOX HRM", "screen"),
        ["s-ca"] = I("hrm", "app-xep-ca", 1440, 800, "Bảng xếp ca theo tuần trên SBOX HRM", "screen"),
        ["s-map"] = I("hrm", "app-ban-do", 1440, 800, "Bản đồ nhân viên đang làm ngoài công ty trên SBOX HRM", "screen"),
        ["p-lich"] = I("hrm", "dt-lich", 640, 1387, "Lịch làm việc trong tuần trên app SBOX HRM", "phone"),
        ["p-cham"] = I("hrm", "dt-cham", 640, 1387, "Màn chấm công trên app SBOX HRM", "phone"),
        ["p-mat"] = I("hrm", "dt-mat", 640, 1387, "Màn quét khuôn mặt để chấm công trên app SBOX HRM", "phone"),
        ["p-cong"] = I("hrm", "dt-congluong", 640, 1387, "Mục Công và lương trên app SBOX HRM", "phone"),
        ["p-duyet"] = I("hrm", "dt-duyet", 640, 1387, "Duyệt đơn đổi ca, nghỉ phép trên app SBOX HRM", "phone"),
        ["p-phieu"] = I("hrm", "dt-phieu", 640, 1387, "Phiếu lương trên app SBOX HRM", "phone"),
    };

    static readonly Dictionary<string, Picture> PosPics = new()
    {
        ["bep"] = V("pos", "bep", 600, 914, "Đầu bếp xem món cần làm trong bếp"),
        ["bida"] = V("pos", "bida", 682, 720, "Khách chơi trong quán bi-a"),
        ["cafe"] = V("pos", "cafe", 720, 760, "Chủ quán cà phê và nhân viên"),
        ["chu"] = V("pos", "chu-xem", 600, 914, "Chủ cửa hàng xem doanh thu trên điện thoại", focus: 30),
        ["goi"] = V("pos", "goi-mon", 600, 914, "Nhân viên ghi món tại bàn bằng điện thoại", focus: 55),
        ["nha"] = V("pos", "nha-hang", 720, 760, "Nhân viên nhà hàng nhận món từ khách"),
        ["qr"] = V("pos", "quet-qr", 600, 914, "Khách quét mã QR tại bàn để gọi món"),
        ["spa"] = V("pos", "spa", 720, 760, "Kỹ thuật viên spa đang chăm sóc khách", focus: 12),
        ["ngan"] = V("pos", "thu-ngan", 600, 914, "Thu ngân bấm máy bán hàng", focus: 16),
        ["thu"] = V("pos", "thu-tien", 600, 914, "Khách đưa điện thoại quét mã thanh toán tại quầy"),
        ["tap"] = new("/trang-chu-pos/v/tap-hoa.webp", 960, 1013, "Quét mã vạch hàng hóa trên kệ"),
        ["ao"] = new("/trang-chu-pos/v/thoi-trang.webp", 960, 1013, "Kệ quần áo trong cửa hàng thời trang"),
        ["mon"] = I("pos", "bv-gia-von", 840, 494, "Đĩa bánh sừng bò trên bàn gỗ"),
        ["quan"] = I("pos", "bv-quan", 840, 494, "Người pha chế đứng sau quầy"),
        ["s-bida"] = I("pos", "s-bida", 1200, 612, "Sơ đồ bàn bi-a tính giờ trên SBOX POS", "screen"),
        ["s-cafe"] = I("pos", "s-cafe", 1200, 612, "Màn bán hàng quán cà phê trên SBOX POS", "screen"),
        ["s-nha"] = I("pos", "s-nha-hang", 1200, 612, "Sơ đồ bàn nhà hàng trên SBOX POS", "screen"),
        ["s-spa"] = I("pos", "s-spa", 1200, 612, "Sơ đồ giường spa trên SBOX POS", "screen"),
        ["s-tap"] = I("pos", "s-tap-hoa", 1200, 612, "Màn bán hàng tạp hóa trên SBOX POS", "screen"),
        ["s-ao"] = I("pos", "s-thoi-trang", 1200, 612, "Màn bán hàng thời trang trên SBOX POS", "screen"),
        ["s-bao"] = I("pos", "pc-bao-cao", 1440, 776, "Báo cáo doanh thu trên SBOX POS", "screen"),
        ["g-kiem"] = new("/images/guide/pos-stock-count-3.webp", 1920, 1200, "Phiếu kiểm kho: tồn trên máy, đếm thực tế và chênh lệch", "screen"),
        ["g-hddt"] = new("/images/guide/pos-einvoice-manage-1.webp", 1920, 1200, "Màn quản lý hóa đơn điện tử trên SBOX POS", "screen"),
        ["g-phong"] = new("/images/guide/ind-hotel-1.webp", 1920, 1200, "Sơ đồ phòng khách sạn, nhà nghỉ trên SBOX POS", "screen"),
        ["g-khach"] = new("/images/guide/pos-customers-1.webp", 1920, 1200, "Danh sách khách hàng, điểm và công nợ trên SBOX POS", "screen"),
        ["p-bep"] = I("pos", "dt-bep", 640, 1387, "Màn hình bếp trên app SBOX KDS", "phone"),
        ["p-boss"] = I("pos", "dt-boss", 640, 1387, "Doanh thu hôm nay trên app SBOX BOSS", "phone"),
        ["p-chon"] = I("pos", "dt-chon", 640, 1387, "Chọn món trên app SBOX POS", "phone"),
        ["p-thu"] = I("pos", "dt-thu", 640, 1387, "Màn thanh toán trên app SBOX POS", "phone"),
        ["m-imin"] = I("pos", "m-imin", 1000, 904, "Máy tính tiền màn cảm ứng chạy SBOX POS", "device"),
        ["m-in"] = I("pos", "m-in-bill", 720, 666, "Máy in hóa đơn nhiệt đang in bill", "device"),
        ["m-may"] = I("pos", "may", 1200, 1209, "Máy bán hàng hai màn hình", "device"),
        ["m-v2s"] = I("pos", "m-v2s", 437, 1197, "Máy bán hàng cầm tay có máy in chạy SBOX POS", "device"),
    };

    // slug | ảnh mở bài | hình trong bài | bước hướng dẫn
    static readonly Dictionary<string, string[]> HrmMap = Parse("""
phan-mem-quan-ly-may-cham-cong|cua|s-cong|device_connect
quan-ly-may-cham-cong-tren-dien-thoai|chu|p-cong|device_connect
tai-phan-mem-may-cham-cong|chu|s-cong|device_connect
cach-ket-noi-may-cham-cong-voi-may-tinh|l05|l04|device_connect
nha-cung-cap-may-cham-cong|lap|l08|device_connect
may-cham-cong-van-tay|vt|l04|device_users
may-cham-cong-khuon-mat|km|l10|device_users
cach-lay-du-lieu-may-cham-cong-nhieu-chi-nhanh|cua|s-cong|branches
cach-lap-dat-may-cham-cong|lap|l06|device_connect
may-cham-cong-khong-nhan-van-tay-loi-thuong-gap|vt|l05|device_users
cach-lay-du-lieu-may-cham-cong-ra-excel|ketoan|s-cong|reports
huong-dan-su-dung-may-cham-cong-zkteco|vt|l05|device_users
cac-loai-may-cham-cong|km|l03|device_connect
cach-xem-du-lieu-may-cham-cong-tren-dien-thoai|chu|p-cong|raw_attendance
phan-mem-quan-ly-may-cham-cong-la-gi|cua|s-cong|device_connect
quan-ly-may-cham-cong-nhieu-chi-nhanh|cafe|s-cong|branches
may-cham-cong-khong-can-may-tinh|l09|s-cong|device_connect
chuyen-phan-mem-cham-cong-cai-may-sang-online|ketoan|s-cong|device_connect
may-cham-cong-zkteco-mat-ket-noi|l10|l06|device_connect
ket-noi-may-cham-cong-zkteco-qua-internet|l03|s-cong|device_connect
kinh-nghiem-chon-mua-may-cham-cong-zkteco|km|l03|device_connect
chi-phi-lap-dat-may-cham-cong|lap|l02|device_connect
phan-mem-cham-cong-macbook|vp|s-cong|raw_attendance
phan-mem-cham-cong-cloud|chu|s-cong|device_connect
phan-mem-cham-cong-zkteco|cua|l04|device_connect
cham-cong-khuon-mat-dien-thoai|dt|p-mat|mobile_attendance
phan-mem-cham-cong-mien-phi|shop|p-cham|register
cham-cong-online-la-gi|dt|s-cong|mobile_attendance
xem-cham-cong-tren-macbook|vp|s-cong|reports
cham-cong-cloud-co-an-toan-khong|chu|s-cong|employee_account
mau-bang-cham-cong-excel|ketoan|s-cong|attendance_modes
cham-cong-khuon-mat-hay-van-tay|km|l04|device_users
cach-chong-cham-cong-ho|dt|p-mat|mobile_attendance
tieu-chi-chon-phan-mem-cham-cong|vp|s-cong|getting_started
phan-mem-tinh-luong|ketoan|s-luong|first_payroll
phan-mem-may-cham-cong-tinh-luong|cua|s-luong|first_payroll
cach-tinh-luong-di-lam-ngay-tet|phieu|p-phieu|holidays
cach-tinh-luong-theo-ngay-cong|ketoan|s-luong|salary
cach-tinh-thue-tncn-tu-tien-luong|ketoan|p-phieu|insurance_tax
tam-ung-luong-quy-dinh-quy-trinh|phieu|p-cong|advance
mau-bang-luong-excel|ketoan|s-luong|first_payroll
luong-toi-thieu-vung|vp|s-luong|salary
cach-tinh-luong-tang-ca|phieu|p-phieu|overtime
muc-dong-bhxh-cach-tinh-bao-hiem-xa-hoi|vp|p-phieu|insurance_tax
phan-mem-quan-ly-nhan-su|vp|s-cong|employees
quan-ly-ca-lam-viec|cafe|s-ca|shifts
cach-xep-ca-xoay-cho-nhan-vien|cafe|s-ca|work_schedule
quan-ly-nghi-phep-tang-ca|phieu|p-duyet|leave
quan-ly-nhan-su-la-gi|vp|s-cong|org_structure
ho-so-nhan-su-gom-nhung-gi|ketoan|p-cong|employees
quy-trinh-onboarding-nhan-vien-moi|vp|p-lich|employees
quy-dinh-di-muon-ve-som|cua|s-cong|penalty_ticket
app-sbox-hrm|phieu|p-cham|employee_self_service
xac-thuc-dien-thoai-khi-cham-cong|dt|p-cham|mobile_attendance
cham-cong-wifi-tren-dien-thoai|shop|p-cham|mobile_attendance
cham-cong-qr-code-co-nen-dung|shop|p-mat|mobile_attendance
cham-cong-khuon-mat-bang-dien-thoai|dt|p-mat|mobile_attendance
cham-cong-gps-tren-dien-thoai|duong|s-map|field_checkin
cham-cong-tinh-luong-xuong-san-xuat-nha-may|xuong|s-ca|production
cham-cong-tinh-luong-van-phong-cong-ty|vp|s-cong|leave
cham-cong-tinh-luong-spa|spa|s-ca|work_schedule
cham-cong-nhan-vien-sale-thi-truong|duong|s-map|field_checkin
cham-cong-tinh-luong-quan-nhau|shop|s-ca|work_schedule
cham-cong-tinh-luong-nha-hang|km|s-ca|meal
cham-cong-nhan-vien-ky-thuat-lam-ngoai-cong-ty|gps|s-map|field_checkin
cham-cong-tinh-luong-quan-cafe|cafe|s-ca|work_schedule
cham-cong-tinh-luong-quan-bida-qua-dem|shop|s-ca|shifts
giai-phap-cham-cong-tinh-luong-theo-nganh|xuong|s-ca|getting_started
cach-tinh-ngay-phep-nam|phieu|p-duyet|leave
""");

    static readonly Dictionary<string, string[]> PosMap = Parse("""
phan-mem-quan-ly-khach-san-homestay|chu|g-phong|ind_hotel
phan-mem-quan-ly-quan-bida-karaoke|bida|s-bida|ind_room_hourly
phan-mem-quan-ly-spa-salon|spa|s-spa|ind_salon
phan-mem-quan-ly-kho-hang|tap|g-kiem|pos_inventory
phan-mem-quan-ly-quan-cafe|cafe|s-cafe|ind_restaurant
phan-mem-quan-ly-nha-hang|nha|s-nha|pos_tables
goi-mon-qr-tai-ban|qr|p-chon|pos_qr_order
phan-mem-ban-hang-cua-hang-ban-le|tap|s-tap|ind_retail
phan-mem-quan-ly-tiem-banh|mon|s-cafe|pos_bom
phan-mem-ban-hang-quan-an|goi|s-nha|pos_tables
phan-mem-tinh-tien|thu|s-cafe|pos_sale_pay
phan-mem-pos-la-gi|ngan|m-may|pos_sales
phan-mem-quan-ly-quan-tra-sua-topping|quan|s-cafe|pos_toppings
phan-mem-ban-hang-quan-nhau-lau-nuong|nha|s-nha|pos_kitchen
cach-lam-chuong-trinh-khuyen-mai-ban-hang|thu|p-thu|pos_sale_pay
giai-phap-phan-mem-ban-hang-theo-nganh|cafe|s-tap|ind_choose
cach-tinh-tien-gio-quan-bida-karaoke|bida|s-bida|ind_room_hourly
quan-ly-spa-lich-hen-goi-lieu-trinh|spa|s-spa|ind_salon
van-hanh-nha-hang-gio-cao-diem-so-do-ban-phieu-bep|bep|p-bep|pos_kds
kinh-nghiem-mo-quan-cafe|quan|s-cafe|pos_setup
cach-tinh-gia-von-mon-an|mon|s-bao|pos_bom
kinh-nghiem-chon-phan-mem-ban-hang-cho-quan-cafe-nha-hang|goi|s-nha|pos_setup
phan-mem-quan-ly-shop-quan-ao|ao|s-ao|pos_products
phan-mem-thu-ngan|ngan|s-cafe|pos_eod
quan-ly-phong-gym-the-tap-hoi-vien|chu|g-khach|ind_gym
phan-mem-ban-hang-tiem-nail-barber-salon|spa|s-spa|ind_salon
quan-ly-han-su-dung-lo-hang-trong-cua-hang|tap|s-tap|pos_lots
ban-hang-online-giao-hang-thu-ho-cod|chu|p-boss|pos_shipping
quan-ly-cong-no-khach-hang-tich-diem-voucher|thu|g-khach|pos_customers
cach-quan-ly-kho-va-gia-von-cua-hang-ban-le|tap|s-tap|pos_stock_card
kiem-ke-kho-cuoi-thang|tap|g-kiem|pos_stock_count
quan-ly-chuoi-cua-hang-nhieu-chi-nhanh|chu|s-bao|pos_reports
quan-ly-ca-thu-ngan-chot-ca|ngan|s-bao|pos_eod
may-tinh-tien-cho-cua-hang|thu|m-imin|pos_devices
phan-mem-ban-hang-tren-dien-thoai|goi|p-chon|pos_sales
thanh-toan-qr-chuyen-khoan-tu-dong-doi-soat|thu|p-thu|pos_bank_account
may-pos-android-man-hinh-phu-cho-cua-hang|thu|m-may|pos_customer_display
chon-may-in-hoa-don-nhiet|ngan|m-in|pos_printers
tai-app-sbox|chu|p-boss|pos_setup
app-sbox-pos|ngan|p-chon|pos_sales
app-sbox-nhan-vien|goi|p-chon|pos_sales
app-sbox-kds|bep|p-bep|pos_kds
app-sbox-boss|chu|p-boss|pos_reports
hoa-don-dien-tu-khoi-tao-tu-may-tinh-tien|thu|g-hddt|pos_einvoice
""");

    static readonly Dictionary<string, string[]> ByCategory = Parse("""
hrm:Máy chấm công|vt|l04|device_connect
hrm:Chấm công|cua|s-cong|raw_attendance
hrm:Chấm công điện thoại|dt|p-cham|mobile_attendance
hrm:Tính lương|ketoan|s-luong|first_payroll
hrm:Theo ngành|shop|s-ca|work_schedule
hrm:Ca làm việc|cafe|s-ca|shifts
hrm:Nghỉ phép|phieu|p-duyet|leave
hrm|vp|s-cong|getting_started
pos:Thiết bị bán hàng|ngan|m-may|pos_devices
pos:Kho hàng|tap|g-kiem|pos_inventory
pos:Bán lẻ|tap|s-tap|ind_retail
pos:Nhà hàng & quán ăn|nha|s-nha|pos_tables
pos:Cà phê & đồ uống|cafe|s-cafe|ind_restaurant
pos:Bi-a & karaoke|bida|s-bida|ind_room_hourly
pos:Spa, salon & gym|spa|s-spa|ind_salon
pos|ngan|s-bao|pos_sales
""");

    static Dictionary<string, string[]> Parse(string table) => table
        .Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
        .Select(l => l.Split('|')).ToDictionary(p => p[0], p => p[1..]);

    public static Pick For(string site, string slug, string? category)
    {
        var pics = site == "pos" ? PosPics : HrmPics;
        var map = site == "pos" ? PosMap : HrmMap;
        var row = map.GetValueOrDefault(slug) ?? ByCategory.GetValueOrDefault($"{site}:{category}") ?? ByCategory[site];
        return new Pick(pics[row[0]], pics.GetValueOrDefault(row[1]), row[2]);
    }

    // Ảnh thay khi nhiều thẻ trên cùng trang trùng ảnh, xếp theo độ hợp chủ đề.
    static readonly Dictionary<string, string[]> Pools = Parse("""
hrm:Máy chấm công|vt|km|l03|l04|l09|l10|l02|l05|l06|l08|lap|cua
hrm:Chấm công|cua|vp|l09|chu|dt|l04|shop|l02
hrm:Chấm công điện thoại|dt|duong|gps|shop|chu|phieu|cafe
hrm:Tính lương|ketoan|phieu|vp|chu|xuong|shop|cafe
hrm:Theo ngành|xuong|spa|cafe|shop|km|duong|gps|vp
hrm:Ca làm việc|cafe|shop|spa|xuong|vp
hrm|vp|cua|chu|phieu|ketoan|shop|cafe|xuong|spa|duong|dt|km|vt|l03|l09|gps|l10|l04|l02|lap|l08|l05|l06
pos:Thiết bị bán hàng|ngan|thu|goi|chu
pos:Bán lẻ|tap|ao|thu|chu
pos:Nhà hàng & quán ăn|nha|goi|bep|qr|mon
pos:Cà phê & đồ uống|cafe|quan|qr|goi|mon
pos|ngan|thu|chu|goi|quan|cafe|nha|tap|mon|bep|qr|ao|spa|bida
""");

    /// <summary>Ảnh cho một loạt thẻ trên cùng trang: giữ ảnh riêng của bài, trùng thì đổi sang ảnh cùng chủ đề chưa dùng.</summary>
    public static List<Picture> Covers(string site, IReadOnlyList<(string Slug, string? Category)> items, string? onPage = null)
    {
        var pics = site == "pos" ? PosPics : HrmPics;
        var used = new HashSet<string>();
        if (onPage != null) used.Add(onPage);
        var own = items.Select(x => For(site, x.Slug, x.Category).Hero).ToList();
        var result = new List<Picture>();
        for (var i = 0; i < items.Count; i++)
        {
            var pick = own[i];
            if (used.Contains(pick.Src))
                pick = (Pools.GetValueOrDefault($"{site}:{items[i].Category}") ?? []).Concat(Pools[site])
                    .Select(k => pics[k]).FirstOrDefault(x => !used.Contains(x.Src) && !own.Contains(x)) ?? pick;
            used.Add(pick.Src);
            result.Add(pick);
        }
        return result;
    }

    public static IEnumerable<string> MappedSlugs(string site) => (site == "pos" ? PosMap : HrmMap).Keys;

    public static IEnumerable<Picture> Pictures(string site) => (site == "pos" ? PosPics : HrmPics).Values;

    /// <summary>File Excel đúng việc của bài (đổi lấy số điện thoại), null khi bài không cần file.</summary>
    public static SeoResources.Resource? ResourceFor(string site, string slug, string? title, string? category)
    {
        var own = SeoResources.ForSite(site).FirstOrDefault(r => r.ArticleSlug == slug);
        if (own != null) return own;
        var t = $"-{slug}- {category}".ToLowerInvariant();
        bool Has(params string[] keys) => keys.Any(k => t.Contains(k));
        var want = site == "pos"
            ? Has("-kho-", "han-su-dung", "ban-le", "-shop-", "bán lẻ") ? "mau-quan-ly-kho-nhap-xuat-ton"
            : Has("gia-von", "cafe", "tra-sua", "tiem-banh", "quan-an", "lau-nuong", "mo-quan") ? "mau-dinh-luong-gia-von-mon"
            : Has("thu-ngan", "chot-ca", "chuoi") ? "mau-chot-ca-thu-ngan" : null
            : Has("tinh-luong", "luong-", "thue-tncn", "bhxh", "tính lương") && !Has("phan-mem", "theo ngành") ? "mau-bang-luong-excel-2026"
            : Has("bang-cham-cong", "ra-excel", "ngay-phep", "di-muon", "xep-ca") ? "mau-bang-cham-cong-excel"
            : Has("nhan-su", "quản lý nhân sự") && !Has("phan-mem") ? "checklist-onboarding-nhan-vien-moi" : null;
        return want == null ? null : SeoResources.Find(site, want);
    }

    /// <summary>Câu mời để lại số theo chủ đề bài (dùng khi bài không có file tải).</summary>
    public static Ask AskFor(string site, string slug, string? category)
    {
        var t = $"-{slug}- {category}".ToLowerInvariant();
        bool Has(params string[] keys) => keys.Any(k => t.Contains(k));
        if (site == "pos")
        {
            if (Has("may-in", "may-pos", "may-tinh-tien", "thiết bị"))
                return new("Chưa biết máy nào hợp với quán?", "Để lại số, SBOX gọi lại gợi ý máy theo cách bán của bạn, kể cả dùng lại máy đang có.", "Tư vấn máy cho tôi");
            if (Has("hoa-don-dien-tu"))
                return new("Cần nối hóa đơn điện tử?", "Để lại số, SBOX hướng dẫn nối nhà cung cấp bạn đang dùng.", "Hướng dẫn tôi");
            if (Has("bida", "karaoke", "khach-san", "spa", "gym", "nail", "salon"))
                return new("Muốn xem đúng ngành của bạn?", "Để lại số, SBOX gọi lại và cho bạn xem đúng màn hình của ngành mình.", "Cho tôi xem thử");
            return new("Muốn thử trên cửa hàng của bạn?", "Để lại số, SBOX gọi lại hướng dẫn nhập hàng và bán thử đơn đầu tiên.", "Gọi lại cho tôi");
        }
        if (Has("chi-phi", "chon-mua", "nha-cung-cap", "lap-dat", "cac-loai", "van-tay", "khuon-mat-hay"))
            return new("Cần báo giá máy chấm công?", "Để lại số, SBOX báo giá theo số nhân viên và nơi lắp. Mua máy được lắp miễn phí.", "Báo giá cho tôi");
        if (Has("mat-ket-noi", "loi-thuong-gap", "ket-noi", "huong-dan-su-dung"))
            return new("Máy chưa chạy đúng ý?", "Để lại số, kỹ thuật SBOX gọi lại xem máy của bạn đang vướng ở đâu.", "Gọi kỹ thuật");
        if (Has("may-cham-cong", "máy chấm công"))
            return new("Máy đang dùng có nối được không?", "Để lại số, SBOX kiểm giúp mẫu máy của bạn trước khi bạn đổi phần mềm.", "Kiểm máy giúp tôi");
        if (Has("dien-thoai", "gps", "wifi", "khuon-mat", "chong-cham-cong-ho"))
            return new("Muốn chấm thử bằng điện thoại?", "Để lại số, SBOX gọi lại hướng dẫn bật chấm công điện thoại và chấm thử.", "Cho tôi chấm thử");
        if (Has("tinh-luong", "tính lương", "luong"))
            return new("Muốn lương tự tính từ bảng công?", "Để lại số, SBOX gọi lại và chỉ bạn cài kỳ lương đầu tiên.", "Chỉ cho tôi");
        return new("Cần người chỉ cho nhanh?", "Để lại số, SBOX gọi lại và hướng dẫn bạn bước đầu tiên.", "Gọi lại cho tôi");
    }
}
