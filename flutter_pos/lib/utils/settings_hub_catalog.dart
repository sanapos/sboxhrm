import 'package:flutter/material.dart';

import '../l10n/app_tr.dart';
import '../models/pos_sell_industry.dart';
import '../models/settings_hub_sidebar_config.dart';
import 'pos_lite_mode.dart';
import '../theme/sbox_tokens.dart';
import '../widgets/sbox/sbox_command_palette.dart';

/// Định nghĩa một mục trong Thiết lập SBOX.
class SettingsHubItemDef {
  const SettingsHubItemDef({
    required this.index,
    required this.code,
    required this.icon,
    required this.label,
    required this.desc,
    required this.groupTitle,
    this.moduleCode,
    this.healthKey,
    this.keywords = const [],
    this.packageModule,
    this.altModuleCodes = const [],
    this.requiresEdit = false,
    this.splitFrom,
  });

  /// Mục cấu hình gắn với chức năng tự phục vụ (xin phép, chấm công, đăng ký ca) — nhân viên nào cũng
  /// có quyền Xem, nên chỉ hiện khi có quyền Sửa (máy chủ cũng chỉ cho lưu khi có quyền Sửa).
  final bool requiresEdit;

  /// Mã số cố định (lưu thứ tự / ẩn hiện / mở gần đây trên máy). Không đổi khi sắp xếp lại.
  final int index;

  /// Mã chữ cố định để mở thẳng một mục từ chỗ khác: `SettingsHubScreen.openCode('printers')`.
  final String code;

  /// Mã quyền thay thế: có quyền một trong các mã này cũng thấy mục (vd Máy in = thiết bị hoặc cloud).
  final List<String> altModuleCodes;
  final IconData icon;
  final String label;

  /// Trong trang có gì — một dòng ngắn hiện dưới tên mục, để khách biết có chức năng đó hay không.
  final String desc;
  final String groupTitle;
  final String? moduleCode;

  /// Khóa tình trạng từ /api/settings-health (null = không theo dõi).
  final String? healthKey;

  /// Từ khóa tìm kiếm thêm (viết thường, có dấu).
  final List<String> keywords;

  /// Gói dịch vụ phải có chức năng này mục mới hiện (vd mục chỉ dành cho bán hàng → PosSell).
  final String? packageModule;

  /// Mục này tách ra từ mục cũ mang số này: cửa hàng đã ẩn mục cũ thì mục mới cũng ẩn theo.
  final int? splitFrom;

  /// Chuỗi tìm kiếm: tên + mô tả + nhóm + từ khóa.
  String get searchText => '$label $desc $groupTitle ${SettingsHubCatalog.keywordText(keywords)}'.toLowerCase();

  SettingsHubItemDef copyWith({IconData? icon, String? label, String? desc}) => SettingsHubItemDef(
        index: index,
        code: code,
        icon: icon ?? this.icon,
        label: label ?? this.label,
        desc: desc ?? this.desc,
        groupTitle: groupTitle,
        moduleCode: moduleCode,
        healthKey: healthKey,
        keywords: keywords,
        packageModule: packageModule,
        altModuleCodes: altModuleCodes,
        requiresEdit: requiresEdit,
        splitFrom: splitFrom,
      );
}

/// Màn vận hành (Bảng giá, Khuyến mãi, Thiết lập lương…) khách hay vào Thiết lập để tìm: hiện cuối nhóm,
/// bấm là mở đúng màn đó. Không phải mục Thiết lập — không ẩn / sắp xếp, không có trang riêng ở đây.
class SettingsHubLinkDef {
  const SettingsHubLinkDef({
    required this.code,
    required this.icon,
    required this.label,
    required this.desc,
    required this.groupTitle,
    required this.moduleCode,
    this.navModule,
    this.keywords = const [],
    this.fnbOnly = false,
  });

  final String code;
  final IconData icon;
  final String label;
  final String desc;
  final String groupTitle;
  final String moduleCode;

  /// Mở bằng điều hướng menu chính (màn nhân sự — gói SBOX Bán Hàng không được chứa mã các màn này).
  final String? navModule;
  final List<String> keywords;

  /// Chỉ nhà hàng / cafe dùng (topping, màn hình bếp).
  final bool fnbOnly;

  String get searchText => '$label $desc $groupTitle ${SettingsHubCatalog.keywordText(keywords)}'.toLowerCase();
}

/// Nhóm thiết lập theo nghiệp vụ.
class SettingsHubGroup {
  const SettingsHubGroup(this.title, this.icon, Color color, {this.hrm = false})
      : color = SboxColors.posApp ? SboxColors.brand600 : color;
  final String title;
  final IconData icon;
  final Color color;

  /// Nhóm chỉ dành cho nhân sự (ẩn ở app POS độc lập).
  final bool hrm;
}

/// Danh mục Thiết lập SBOX — mọi cấu hình của cửa hàng, tối đa 2 tầng (nhóm → mục), xếp theo việc khách làm:
/// mỗi thiết lập nằm ở đúng một trang, tên mục nói đúng thứ bên trong.
/// Cài đặt cá nhân (hồ sơ, mật khẩu, giao diện, ngôn ngữ, phiên bản) nằm ở «Cài đặt», không ở đây.
/// Màn vận hành (Bảng giá, Khuyến mãi, Thiết lập lương, Màn hình bếp…) là [links], không phải mục.
class SettingsHubCatalog {
  SettingsHubCatalog._();

  static const gStore = 'Cửa hàng';
  static const gSell = 'Bán hàng';
  static const gMoney = 'Thanh toán & thuế';
  static const gPrint = 'Máy in & thiết bị';
  static const gCustomer = 'Khách hàng & khuyến mãi';
  static const gGoods = 'Hàng hóa & kho';
  static const gAccount = 'Nhân viên & phân quyền';
  static const gHr = 'Nhân sự & chấm công';
  static const gPay = 'Lương & chính sách';
  static const gIntegr = 'Thông báo & kết nối';

  static const groups = <SettingsHubGroup>[
    SettingsHubGroup(gStore, Icons.storefront_rounded, SboxColors.brand600),
    SettingsHubGroup(gSell, Icons.point_of_sale_rounded, SboxColors.success),
    SettingsHubGroup(gMoney, Icons.account_balance_rounded, SboxColors.warning),
    SettingsHubGroup(gPrint, Icons.print_rounded, SboxColors.slate600),
    SettingsHubGroup(gCustomer, Icons.people_alt_rounded, SboxColors.violet),
    SettingsHubGroup(gGoods, Icons.inventory_2_rounded, SboxColors.brand700),
    SettingsHubGroup(gAccount, Icons.admin_panel_settings_rounded, SboxColors.danger),
    SettingsHubGroup(gHr, Icons.schedule_rounded, SboxColors.brand700, hrm: true),
    SettingsHubGroup(gPay, Icons.payments_rounded, SboxColors.violet, hrm: true),
    SettingsHubGroup(gIntegr, Icons.hub_rounded, SboxColors.brand500),
  ];

  static SettingsHubGroup groupOf(String title) =>
      groups.firstWhere((g) => g.title == title, orElse: () => const SettingsHubGroup('Khác', Icons.folder_outlined, SboxColors.slate500));

  static const List<SettingsHubItemDef> allItems = [
    // ── Cửa hàng
    SettingsHubItemDef(
      index: 37, code: 'setupWizard', icon: Icons.rocket_launch_outlined, label: 'Bắt đầu bán hàng', groupTitle: gStore,
      desc: 'Làm lần lượt: ngành, món, bàn, máy in', moduleCode: 'SettingsHub',
      packageModule: 'PosSell', requiresEdit: true,
      keywords: ['hướng dẫn', 'bắt đầu', 'thiết lập nhanh', 'cửa hàng mới', 'cài đặt ban đầu', 'wizard', 'nhận tiền', 'nhập excel', 'nhập hàng hóa'],
    ),
    SettingsHubItemDef(
      index: 17, code: 'store', icon: Icons.store_outlined, label: 'Thông tin cửa hàng', groupTitle: gStore,
      desc: 'Tên, địa chỉ, logo, con dấu, mã số thuế', moduleCode: 'SettingsHub',
      keywords: ['logo hóa đơn', 'cửa hàng', 'điều khoản', 'số điện thoại', 'công ty', 'tên quán', 'tên shop', 'đổi tên cửa hàng'],
    ),
    SettingsHubItemDef(
      index: 16, code: 'industry', icon: Icons.category_outlined, label: 'Ngành hàng', groupTitle: gStore,
      desc: 'Cafe, bán lẻ, salon, karaoke, khách sạn', moduleCode: 'SettingsHub', packageModule: 'PosSell',
      keywords: ['ngành', 'nhà hàng', 'cách bán', 'đổi ngành', 'spa', 'bi-a', 'siêu thị', 'gym', 'thẩm mỹ viện'],
    ),
    SettingsHubItemDef(
      index: 13, code: 'branch', icon: Icons.account_tree_outlined, label: 'Chi nhánh', groupTitle: gStore,
      desc: 'Danh sách chi nhánh, người quản lý', moduleCode: 'Branch', healthKey: 'branch',
      keywords: ['cây chi nhánh', 'cơ sở', 'kho', 'trụ sở', 'thêm cửa hàng', 'giờ mở cửa'],
    ),
    SettingsHubItemDef(
      index: 45, code: 'sampleData', icon: Icons.dataset_outlined, label: 'Dữ liệu mẫu', groupTitle: gStore,
      desc: 'Cài hàng, bàn mẫu để thử rồi xóa', moduleCode: 'SystemSettings', requiresEdit: true, splitFrom: 9,
      keywords: ['dùng thử', 'demo', 'xóa dữ liệu mẫu'],
    ),
    // ── Bán hàng
    SettingsHubItemDef(
      index: 38, code: 'sellScreen', icon: Icons.point_of_sale_outlined, label: 'Màn hình bán hàng', groupTitle: gSell,
      desc: 'Nhóm hàng, tạm tính, bán khi mất mạng', moduleCode: 'SettingsHub', packageModule: 'PosSell',
      splitFrom: 16,
      keywords: ['cách bán', 'màn bán hàng', 'bán nhanh', 'khóa đơn', 'nhiều máy', 'offline', 'chế độ bán', 'vị trí nhóm', 'giao diện'],
    ),
    SettingsHubItemDef(
      index: 39, code: 'tableRules', icon: Icons.timer_outlined, label: 'Bàn, phòng & tính giờ', groupTitle: gSell,
      desc: 'Bật bàn, số khách, tiền giờ, nhận phòng', moduleCode: 'SettingsHub', packageModule: 'PosSell',
      splitFrom: 16,
      keywords: ['karaoke', 'bi-a', 'ghế', 'khách sạn', 'phòng hát', 'tiền giờ', 'theo block', 'hỏi số khách', 'trả phòng'],
    ),
    SettingsHubItemDef(
      index: 19, code: 'floor', icon: Icons.table_restaurant_outlined, label: 'Sơ đồ bàn / ghế / phòng', groupTitle: gSell,
      desc: 'Thêm bàn, chia khu vực, xếp mặt bằng', moduleCode: 'SettingsHub', packageModule: 'PosSell', requiresEdit: true,
      healthKey: 'floor',
      keywords: ['sơ đồ bàn', 'thêm bàn', 'phòng hát', 'karaoke', 'salon', 'spa', 'tầng'],
    ),
    SettingsHubItemDef(
      index: 32, code: 'qrOrder', icon: Icons.qr_code_2_rounded, label: 'QR order tại bàn', groupTitle: gSell,
      desc: 'Khách quét mã gọi món, đặt hàng online', moduleCode: 'PosQrOrder',
      keywords: ['qr', 'gọi món', 'menu online', 'order tại bàn', 'đặt online', 'menu qr', 'tem qr', 'dán bàn'],
    ),
    SettingsHubItemDef(
      index: 40, code: 'cashShift', icon: Icons.account_balance_wallet_outlined, label: 'Ca thu ngân & ngày bán', groupTitle: gSell,
      desc: 'Mở ca, đóng két, ngày bán qua đêm', moduleCode: 'SettingsHub', packageModule: 'PosSell',
      healthKey: 'cashierShift', splitFrom: 16,
      keywords: ['giao ca', 'bàn giao ca', 'chốt ca', 'ngày kinh doanh', 'cuối ngày', 'chốt ngày'],
    ),
    SettingsHubItemDef(
      index: 34, code: 'cancelControl', icon: Icons.rule_folder_outlined, label: 'Kiểm soát hủy / trả', groupTitle: gSell,
      desc: 'Bắt buộc lý do, quản lý duyệt hủy món', moduleCode: 'SettingsHub', packageModule: 'PosSell',
      keywords: ['hủy món', 'xóa món', 'hủy đơn', 'xóa đơn', 'hủy hóa đơn', 'trả hàng', 'đổi trả', 'hoàn tiền', 'lý do hủy', 'gian lận', 'chống gian lận', 'sau tạm tính'],
    ),
    SettingsHubItemDef(
      index: 41, code: 'staffSale', icon: Icons.badge_outlined, label: 'Hoa hồng & gói buổi', groupTitle: gSell,
      desc: 'Người làm dịch vụ, thẻ tập, liệu trình', moduleCode: 'SettingsHub', packageModule: 'PosSell', splitFrom: 16,
      keywords: ['hoa hồng nhân viên', 'thẻ trả trước', 'gói liệu trình', 'tour', 'kỹ thuật viên', 'chọn nhân viên'],
    ),
    SettingsHubItemDef(
      index: 35, code: 'bidaLight', icon: Icons.lightbulb_outline_rounded, label: 'Đèn bàn bi-a', groupTitle: gSell,
      desc: 'Mở bàn đèn sáng, thanh toán tắt đèn', moduleCode: 'SettingsHub', packageModule: 'PosSell', requiresEdit: true,
      keywords: ['bida', 'billiard', 'relay', 'esp32'],
    ),
    // ── Thanh toán & thuế
    SettingsHubItemDef(
      index: 28, code: 'payment', icon: Icons.account_balance_outlined, label: 'Tài khoản nhận tiền', groupTitle: gMoney,
      desc: 'Ngân hàng, VietQR, Tingee, loa MoMo', moduleCode: 'BankAccount', healthKey: 'payment',
      keywords: ['chuyển khoản', 'qr', 'cổng thanh toán', 'qr tĩnh', 'ảnh qr', 'số tài khoản', 'loa báo tiền', 'loa momo', 'báo có tiền'],
    ),
    SettingsHubItemDef(
      index: 43, code: 'taxFees', icon: Icons.percent_rounded, label: 'Thuế VAT & phụ thu', groupTitle: gMoney,
      desc: 'Thuế suất, giá gồm thuế, phí giao hàng', moduleCode: 'SettingsHub', packageModule: 'PosSell',
      keywords: ['vat', 'gtgt', 'thuế gtgt', 'thuế giá trị gia tăng', 'phí dịch vụ', 'giá chưa thuế', 'giá đã gồm thuế'],
    ),
    SettingsHubItemDef(
      index: 26, code: 'einvoice', icon: Icons.request_quote_outlined, label: 'Hóa đơn điện tử', groupTitle: gMoney,
      desc: 'Kết nối Viettel, MISA, Easy, VNPT', moduleCode: 'PosEInvoice', healthKey: 'einvoice',
      keywords: ['hđđt', 'easy', 'xuất hóa đơn', 'hóa đơn đỏ', 'máy tính tiền', 'cơ quan thuế', 'easyinvoice'],
    ),
    SettingsHubItemDef(
      index: 27, code: 'shipping', icon: Icons.local_shipping_outlined, label: 'Đơn vị giao hàng', groupTitle: gMoney,
      desc: 'GHN, GHTK, SPX, Viettel Post, AhaMove', moduleCode: 'PosShipping', healthKey: 'shipping',
      keywords: ['vận chuyển', 'ship', 'vận đơn', 'shopee'],
    ),
    // ── Máy in & thiết bị
    SettingsHubItemDef(
      index: 18, code: 'printers', icon: Icons.print_outlined, label: 'Máy in', groupTitle: gPrint,
      desc: 'Thêm máy in, số bản in, hàng đợi in', moduleCode: 'PosPrinters',
      altModuleCodes: ['PosStorePrinters'], healthKey: 'cloudPrinter',
      keywords: ['bluetooth', 'lan', 'usb', 'wifi', 'k80', 'k58', 'in bếp', 'tem', 'print agent', 'in từ xa', 'máy in cloud', 'thiết lập in', 'in khi thanh toán', 'số liên', 'thêm máy in', 'cài máy in', 'kết nối máy in', 'máy in không in', 'không in được'],
    ),
    SettingsHubItemDef(
      index: 15, code: 'printTemplates', icon: Icons.design_services_outlined, label: 'Mẫu in', groupTitle: gPrint,
      desc: 'Sửa mẫu hóa đơn, tem, phiếu bếp', moduleCode: 'PosPrintTemplates',
      keywords: ['mẫu hóa đơn', 'mẫu tem', 'k80', 'k58', 'phiếu', 'cỡ chữ', 'chữ to', 'chân hóa đơn', 'lời cảm ơn', 'wifi trên hóa đơn'],
    ),
    SettingsHubItemDef(
      index: 23, code: 'customerDisplay', icon: Icons.tv_outlined, label: 'Màn hình phụ', groupTitle: gPrint,
      desc: 'Hóa đơn, mã QR, ảnh quảng cáo cho khách', moduleCode: 'PosCustomerDisplay',
      keywords: ['customer display', 'màn hình khách', 'video quảng cáo', 'tivi', 'màn hình cho khách xem'],
    ),
    // ── Khách hàng & khuyến mãi
    SettingsHubItemDef(
      index: 42, code: 'customerDebt', icon: Icons.account_balance_wallet_rounded, label: 'Công nợ khách hàng', groupTitle: gCustomer,
      desc: 'Hạn mức nợ, hạn thanh toán, chặn bán nợ', moduleCode: 'SettingsHub', packageModule: 'PosSell', splitFrom: 16,
      keywords: ['bán nợ', 'ghi nợ', 'nợ quá hạn'],
    ),
    SettingsHubItemDef(
      index: 33, code: 'loyalty', icon: Icons.stars_outlined, label: 'Tích điểm & đổi điểm', groupTitle: gCustomer,
      desc: 'Tỷ lệ tích, giá trị điểm, hạng khách', moduleCode: 'SettingsHub', packageModule: 'PosSell',
      keywords: ['khách thân thiết', 'loyalty', 'thẻ thành viên', 'hạng khách', 'hạng thành viên', 'tỷ lệ tích điểm'],
    ),
    // ── Hàng hóa & kho
    SettingsHubItemDef(
      index: 44, code: 'stockScale', icon: Icons.scale_outlined, label: 'Tồn kho & cân điện tử', groupTitle: gGoods,
      desc: 'Bán khi hết hàng, đọc mã vạch cân', moduleCode: 'SettingsHub', packageModule: 'PosSell', splitFrom: 16,
      keywords: ['tồn âm', 'bán âm', 'hết hàng', 'mã cân', 'cân trọng lượng'],
    ),
    // ── Nhân viên & phân quyền
    SettingsHubItemDef(
      index: 7, code: 'accounts', icon: Icons.manage_accounts_outlined, label: 'Tài khoản nhân viên', groupTitle: gAccount,
      desc: 'Tạo tài khoản, mật khẩu, khu vực bàn',
      moduleCode: 'UserManagement', healthKey: 'accounts',
      keywords: ['người dùng', 'đăng nhập', 'user', 'khóa tài khoản', 'vai trò', 'phân khu', 'order', 'thu ngân', 'đặt lại mật khẩu', 'nhân viên', 'thêm nhân viên', 'tạo nhân viên', 'nhân viên mới'],
    ),
    SettingsHubItemDef(
      index: 8, code: 'roles', icon: Icons.security_outlined, label: 'Phân quyền', groupTitle: gAccount,
      desc: 'Ai được xem, sửa, xóa chức năng nào', moduleCode: 'Role',
      keywords: ['quyền', 'role', 'ma trận quyền', 'vai trò'],
    ),
    SettingsHubItemDef(
      index: 30, code: 'accessDevices', icon: Icons.devices_other_outlined, label: 'Thiết bị truy cập', groupTitle: gAccount,
      desc: 'Máy đang đăng nhập, gỡ máy cũ', moduleCode: 'UserManagement',
      keywords: ['slot', 'đăng xuất thiết bị', 'gói dịch vụ', 'số máy', 'thêm máy mới'],
    ),
    // ── Nhân sự & chấm công
    SettingsHubItemDef(
      index: 0, code: 'shift', icon: Icons.schedule_rounded, label: 'Ca làm việc', groupTitle: gHr,
      desc: 'Giờ vào ra, đi trễ, về sớm, tăng ca', moduleCode: 'ShiftSetup', healthKey: 'shift',
      keywords: ['ca mẫu', 'nghỉ trưa', 'ca đêm', 'ca gãy', 'lương ca'],
    ),
    SettingsHubItemDef(
      index: 9, code: 'system', icon: Icons.calculate_outlined, label: 'Quy tắc tính công', groupTitle: gHr,
      desc: 'Giờ đủ 1 công, chấm bù, số cấp duyệt', moduleCode: 'SystemSettings', packageModule: 'Attendance',
      keywords: ['tham số hệ thống', 'giờ chốt ngày', 'ngày làm việc', 'nửa công', 'duyệt phép', 'sửa công', 'chấm công bù'],
    ),
    SettingsHubItemDef(
      index: 14, code: 'staffing', icon: Icons.groups_outlined, label: 'Định mức nhân sự', groupTitle: gHr,
      desc: 'Số người tối thiểu / tối đa mỗi ca', moduleCode: 'WorkSchedule', requiresEdit: true,
      keywords: ['min max', 'xếp ca', 'thiếu người', 'bộ phận'],
    ),
    SettingsHubItemDef(
      index: 2, code: 'holiday', icon: Icons.celebration_outlined, label: 'Ngày lễ', groupTitle: gHr,
      desc: 'Ngày nghỉ lễ, hệ số lương ngày lễ', moduleCode: 'Holiday', healthKey: 'holiday',
      keywords: ['tết', 'nghỉ lễ', 'lịch nghỉ'],
    ),
    SettingsHubItemDef(
      index: 1, code: 'mobileAttendance', icon: Icons.phone_android_outlined, label: 'Chấm công Mobile', groupTitle: gHr,
      desc: 'Vị trí, GPS, khuôn mặt, Wi-Fi, tự duyệt', moduleCode: 'MobileAttendance', requiresEdit: true, healthKey: 'mobile',
      keywords: ['face id', 'điện thoại', 'ảnh hiện trường', 'chống chấm hộ', 'điểm danh'],
    ),
    SettingsHubItemDef(
      index: 12, code: 'device', icon: Icons.fingerprint_rounded, label: 'Máy chấm công', groupTitle: gHr,
      desc: 'Kết nối máy vân tay, khuôn mặt', moduleCode: 'Device', healthKey: 'device',
      keywords: ['zkteco', 'adms', 'máy cc', 'đồng bộ máy', 'điểm danh'],
    ),
    SettingsHubItemDef(
      index: 25, code: 'gateway', icon: Icons.wifi_tethering_rounded, label: 'Gateway WiFi', groupTitle: gHr,
      desc: 'Nối máy chấm công đời cũ lên máy chủ', moduleCode: 'Device',
      keywords: ['esp32', 'máy cũ'],
    ),
    // ── Lương & chính sách
    SettingsHubItemDef(
      index: 31, code: 'annualLeave', icon: Icons.beach_access_outlined, label: 'Phép năm', groupTitle: gPay,
      desc: 'Số ngày phép, thâm niên, chuyển phép', moduleCode: 'Leave', requiresEdit: true,
      keywords: ['nghỉ phép', 'phép tồn', 'trả tiền phép'],
    ),
    SettingsHubItemDef(
      index: 3, code: 'allowance', icon: Icons.card_giftcard_outlined, label: 'Phụ cấp', groupTitle: gPay,
      desc: 'Cố định, theo ngày công, theo ca', moduleCode: 'Allowance', healthKey: 'allowance',
      keywords: ['ăn trưa', 'xăng xe', 'điện thoại', 'chuyên cần'],
    ),
    SettingsHubItemDef(
      index: 4, code: 'penalty', icon: Icons.gavel_outlined, label: 'Mức phạt', groupTitle: gPay,
      desc: 'Đi trễ, về sớm, quên chấm, tái phạm', moduleCode: 'PenaltySetup', healthKey: 'penalty',
      keywords: ['phạt', 'đi muộn', 'kỷ luật', 'quên chấm công'],
    ),
    SettingsHubItemDef(
      index: 5, code: 'insurance', icon: Icons.health_and_safety_outlined, label: 'Bảo hiểm', groupTitle: gPay,
      desc: 'BHXH, BHYT, BHTN, lương cơ sở, vùng', moduleCode: 'Insurance', healthKey: 'insurance',
      keywords: ['lương tối thiểu vùng', 'tỷ lệ đóng'],
    ),
    SettingsHubItemDef(
      index: 6, code: 'tax', icon: Icons.receipt_long_outlined, label: 'Thuế TNCN', groupTitle: gPay,
      desc: 'Biểu thuế lũy tiến, giảm trừ gia cảnh', moduleCode: 'Tax', healthKey: 'tax',
      keywords: ['thuế thu nhập', 'người phụ thuộc'],
    ),
    SettingsHubItemDef(
      index: 10, code: 'productSalary', icon: Icons.precision_manufacturing_outlined, label: 'Lương sản phẩm', groupTitle: gPay,
      desc: 'Nhóm sản phẩm, đơn giá theo bậc', moduleCode: 'ProductSalary',
      keywords: ['khoán', 'sản lượng'],
    ),
    // ── Thông báo & kết nối
    SettingsHubItemDef(
      index: 21, code: 'notifications', icon: Icons.notifications_active_outlined, label: 'Thông báo', groupTitle: gIntegr,
      desc: 'Nhận loại nào, giờ yên lặng, ai nhận gì', moduleCode: 'NotificationSettings',
      keywords: ['push', 'nhắc nhở', 'fcm', 'tắt thông báo', 'chuông', 'đơn mới', 'báo có đơn', 'cảnh báo hết hàng', 'sắp hết hàng'],
    ),
    SettingsHubItemDef(
      index: 36, code: 'zaloBot', icon: Icons.forum_outlined, label: 'Zalo bot', groupTitle: gIntegr,
      desc: 'Gửi thông báo cho nhân viên qua Zalo', moduleCode: 'SystemSettings',
      keywords: ['zalo', 'bot', 'tin nhắn', 'nhắn zalo'],
    ),
    SettingsHubItemDef(
      index: 11, code: 'ai', icon: Icons.auto_awesome_outlined, label: 'Trợ lý AI', groupTitle: gIntegr,
      desc: 'Khóa AI của cửa hàng, hồ sơ cho trợ lý', moduleCode: 'AIGemini',
      keywords: ['gemini', 'claude', 'trí tuệ nhân tạo', 'chatbot', 'trợ lý ảo', 'chat gpt'],
    ),
  ];

  /// Màn vận hành khách hay vào Thiết lập để tìm (xem [SettingsHubLinkDef]).
  static const List<SettingsHubLinkDef> links = [
    SettingsHubLinkDef(
      code: 'qrMenu', icon: Icons.restaurant_menu_outlined, label: 'Menu QR / Online', groupTitle: gSell, moduleCode: 'PosQrOrder', fnbOnly: true,
      desc: 'Chọn món khách thấy khi quét mã',
      keywords: ['menu online', 'thực đơn qr', 'ẩn món trên qr', 'ảnh món'],
    ),
    SettingsHubLinkDef(
      code: 'kds', icon: Icons.soup_kitchen_outlined, label: 'Màn hình bếp (KDS)', groupTitle: gPrint, moduleCode: 'PosKds', fnbOnly: true,
      desc: 'Món đang làm, âm báo, đọc món, tự in',
      keywords: ['bếp', 'bar', 'đọc món', 'âm thanh bếp'],
    ),
    SettingsHubLinkDef(
      code: 'promotions', icon: Icons.local_offer_outlined, label: 'Khuyến mãi', groupTitle: gCustomer, moduleCode: 'PosPromotions',
      desc: 'Giờ vàng, mua X tặng Y, đồng giá',
      keywords: ['giảm giá', 'chiết khấu', 'combo', 'chương trình', 'giảm theo hóa đơn'],
    ),
    SettingsHubLinkDef(
      code: 'vouchers', icon: Icons.confirmation_number_outlined, label: 'Voucher', groupTitle: gCustomer, moduleCode: 'PosProducts',
      desc: 'Mã giảm giá, phiếu quà tặng',
      keywords: ['mã giảm giá', 'coupon'],
    ),
    SettingsHubLinkDef(
      code: 'priceLists', icon: Icons.price_change_outlined, label: 'Bảng giá', groupTitle: gGoods, moduleCode: 'PosProducts',
      desc: 'Giá sỉ, giá chi nhánh, giá theo giờ',
      keywords: ['giá bán', 'price list', 'giá riêng', 'nhóm khách', 'khách sỉ'],
    ),
    SettingsHubLinkDef(
      code: 'toppings', icon: Icons.local_cafe_outlined, label: 'Nhóm topping', groupTitle: gGoods, moduleCode: 'PosProducts', fnbOnly: true,
      desc: 'Món thêm, đường / đá, bắt buộc chọn',
      keywords: ['topping', 'món thêm', 'size'],
    ),
    SettingsHubLinkDef(
      code: 'labels', icon: Icons.qr_code_scanner_rounded, label: 'In tem nhãn', groupTitle: gGoods, moduleCode: 'PosProducts',
      desc: 'Tem mã vạch, tem cân, tem thông số',
      keywords: ['mã vạch', 'barcode', 'tem giá'],
    ),
    SettingsHubLinkDef(
      code: 'salary', icon: Icons.payments_outlined, label: 'Thiết lập lương', groupTitle: gPay, moduleCode: 'SalarySettings',
      navModule: 'SalarySettings',
      desc: 'Mức lương, loại lương của từng người',
      keywords: ['bảng lương', 'lương tháng', 'lương giờ', 'hồ sơ lương', 'tăng ca'],
    ),
  ];

  static List<int> get defaultOrder => itemsForCurrentApp.map((item) => item.index).toList();

  static Set<String> get _hrmGroups => groups.where((g) => g.hrm).map((g) => g.title).toSet();

  /// Mục có màn trong SBOX POS Android 6. Còn lại (chi nhánh, công nợ khách, thông báo, trợ lý AI…) làm trên web —
  /// xem [webOnlyItems].
  static const posAppIndexes = {37, 17, 16, 38, 39, 19, 32, 40, 34, 41, 28, 43, 26, 27, 18, 15, 23, 33, 44, 7, 8, 30};

  static bool _onDevice(SettingsHubItemDef i) => posAppIndexes.contains(i.index) && PosLiteMode.showSetting(i.index);

  static List<SettingsHubItemDef> get itemsForCurrentApp => posOnlyItems.where(_onDevice).toList();

  /// Thiết lập của cửa hàng không có màn trên máy này: ô tìm vẫn ra và chỉ sang web, để khách không tưởng là không có.
  static List<SettingsHubItemDef> get webOnlyItems => posOnlyItems.where((i) => !_onDevice(i)).toList();

  /// Mục của app SBOX Bán Hàng: không có mục nào của nhóm nhân sự / lương.
  static List<SettingsHubItemDef> get posOnlyItems {
    final hrm = _hrmGroups;
    return allItems.where((i) => !hrm.contains(i.groupTitle)).toList();
  }

  /// App này không có màn «In tem nhãn» (in tem từng món ở Hàng hóa).
  static List<SettingsHubLinkDef> get linksForCurrentApp {
    final hrm = _hrmGroups;
    return links.where((l) => !hrm.contains(l.groupTitle) && l.code != 'labels').toList();
  }

  /// Mã số cũ đã gộp vào mục khác (lối tắt / «mở gần đây» cũ vẫn mở đúng chỗ).
  static const legacyIndex = {29: 18};

  static int canonicalIndex(int index) => legacyIndex[index] ?? index;

  static SettingsHubItemDef? byIndex(int index) {
    final i = canonicalIndex(index);
    for (final item in allItems) {
      if (item.index == i) return item;
    }
    return null;
  }

  static SettingsHubItemDef? byCode(String code) {
    for (final item in allItems) {
      if (item.code == code) return item;
    }
    return null;
  }

  /// Mục có hợp với ngành đang chọn không. Không hợp thì gom vào dòng «Chưa dùng với ngành…» chứ không ẩn:
  /// khách vẫn thấy là có. [timed] = cửa hàng còn hàng tính giờ / theo ngày (cafe có bàn bi-a, đổi ngành…).
  static bool fitsIndustry(String code, PosSellProfile profile, {bool timed = false}) => switch (code) {
        'floor' => profile.usesFloorPlan,
        'tableRules' => profile.usesFloorPlan || timed,
        'bidaLight' => profile == PosSellProfile.roomHourly || timed,
        _ => true,
      };

  /// Tìm theo tên, mô tả, nhóm, từ khóa (không phân biệt hoa thường, bỏ dấu); khớp tên đứng trước.
  static List<SettingsHubItemDef> search(List<SettingsHubItemDef> items, String query) => rank(
        items,
        query,
        label: (i) => i.label,
        // Cả bản dịch: app đang tiếng Anh / Hàn… gõ «printer» cũng ra (catalog là hằng tiếng Việt).
        text: (i) => '${i.searchText} ${tr(i.label)} ${tr(i.desc)} ${tr(i.groupTitle)}',
      );

  static List<SettingsHubLinkDef> searchLinks(List<SettingsHubLinkDef> items, String query) => rank(
        items,
        query,
        label: (i) => i.label,
        text: (i) => '${i.searchText} ${tr(i.label)} ${tr(i.desc)} ${tr(i.groupTitle)}',
      );

  /// Từ khóa ghép cho ô tìm, giữ ranh giới từng từ để [rank] biết cụm gõ đúng bằng một từ khóa.
  static String keywordText(List<String> keywords) => keywords.isEmpty ? '' : '|${keywords.join('|')}|';

  /// «hoá» và «hóa», «thuỷ» và «thủy» là hai cách đặt dấu của cùng một chữ.
  static String _tones(String s) {
    const pairs = [('o', 'áàảãạ', 'óòỏõọ', 'a'), ('o', 'éèẻẽẹ', 'óòỏõọ', 'e'), ('u', 'ýỳỷỹỵ', 'úùủũụ', 'y')];
    for (final (head, marked, markedHead, tail) in pairs) {
      for (var i = 0; i < marked.length; i++) {
        s = s.replaceAll('$head${marked[i]}', '${markedHead[i]}$tail');
      }
    }
    return s;
  }

  static final _flat = <String, String>{};
  static final _toned = <String, String>{};

  /// Bỏ dấu, chữ thường, dấu câu thành khoảng trắng («(mở ca / đóng két)» → « mo ca dong ket »). Gõ một chữ là so lại
  /// vài trăm dòng nên nhớ kết quả từng dòng.
  static String _flatten(String s) => _flat[s] ??= _words(SboxCommandPalette.fold(s));

  /// Chữ và số giữ lại (cả chữ Hàn, Nhật, Trung), `|` là vách ngăn từ khóa; còn lại thành một khoảng trắng.
  static String _words(String s) {
    final b = StringBuffer();
    var gap = false;
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      final keep = c < 0x80
          ? c >= 0x61 && c <= 0x7A || c >= 0x30 && c <= 0x39 || c == 0x7C
          : c >= 0xC0 && c != 0xD7 && c != 0xF7 && !(c >= 0x2000 && c <= 0x2BFF) && !(c >= 0x3000 && c <= 0x3004) &&
              !(c >= 0x3008 && c <= 0x3020) && c != 0x30FB && !(c >= 0xFF01 && c <= 0xFF0F) && !(c >= 0xFF1A && c <= 0xFF20) &&
              !(c >= 0xFF3B && c <= 0xFF40) && !(c >= 0xFF5B && c <= 0xFF65);
      if (!keep) {
        gap = true;
        continue;
      }
      if (gap && b.isNotEmpty) b.writeCharCode(0x20);
      gap = false;
      b.writeCharCode(c);
    }
    return b.toString();
  }

  /// Lọc + xếp hạng: mọi từ phải có trong [text]; tên bắt đầu bằng / chứa cụm gõ đứng trước, còn lại giữ thứ tự cũ.
  static List<T> rank<T>(
    List<T> items,
    String query, {
    required String Function(T) label,
    required String Function(T) text,
  }) {
    // Bỏ dấu cả hai phía: gõ «may in», «phan quyen», «cua hang» (không dấu) vẫn ra.
    final q = _flatten(query);
    if (q.isEmpty) return items;
    final words = q.split(' ');
    // Gõ có dấu: khớp đúng dấu đứng trước; sai dấu thì phải trùng cả cụm («mẩu in» → «Mẫu in»), không lấy chữ rời:
    // «đi trễ» từng ra «Bắt buộc chọn NV trên dịch vụ» đầu tiên.
    final typed = _tones(query.trim().toLowerCase());
    final marked = SboxCommandPalette.fold(typed) == typed ? const <String>[] : typed.split(RegExp(r'\s+'));
    final hits = <(int, int, T)>[];
    for (var n = 0; n < items.length; n++) {
      final raw = text(items[n]).toLowerCase();
      final hay = _flatten(raw);
      if (!words.every(hay.contains)) continue;
      // «Thiết lập lương» là câu trả lời cho «lương»: bỏ chữ «Thiết lập» đứng đầu tên khi so.
      var own = _flatten(label(items[n]));
      if (own.startsWith('thiet lap ')) own = own.substring(10);
      final local = _flatten(tr(label(items[n])));
      final name = ' $own $local ';
      final all = ' ${hay.replaceAll('|', ' ')} ';
      final inName = words.every(name.contains);
      final phrase = all.contains(' $q');
      // Đúng cả chữ trước, mới gõ một phần chữ sau: «loa» ra «loa MoMo» trước «Loại màn hình phụ». Cả cụm gõ đúng bằng
      // một từ khóa («trả hàng», «thêm bàn») thì ngang với có trong tên.
      final key = hay.contains('|$q|');
      final score = switch (true) {
        _ when own == q || local == q => -1,
        _ when name.startsWith(' $q ') => 0,
        _ when key && inName => 1,
        _ when key || name.contains(' $q ') => 2,
        _ when name.startsWith(' $q') => 3,
        _ when name.contains(' $q') => 4,
        _ when name.contains(q) || phrase && inName => 5,
        _ when phrase => 6,
        _ when inName => 7,
        _ when words.every((w) => all.contains(' $w')) => 8,
        _ => 9,
      };
      if (marked.isEmpty || marked.every((_toned[raw] ??= _tones(raw)).contains)) {
        hits.add((score, n, items[n]));
      } else if (score <= (words.length > 1 ? 6 : 2)) {
        hits.add((score + 10, n, items[n]));
      }
    }
    hits.sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2));
    return [for (final h in hits) h.$3];
  }

  /// Thứ tự đã lưu + mục mới có sau lần lưu đó: mỗi mục mới đứng ngay sau mục liền trước nó trong danh mục
  /// (cùng nhóm), không dồn hết xuống cuối.
  static List<int> mergedOrder(List<int> saved, List<SettingsHubItemDef> items) {
    final out = <int>[];
    for (final id in saved) {
      if (!out.contains(id)) out.add(id);
    }
    for (var n = 0; n < items.length; n++) {
      final id = items[n].index;
      if (out.contains(id)) continue;
      final prev = items.take(n).toList().reversed.where((x) => x.groupTitle == items[n].groupTitle).firstOrNull;
      if (prev != null) {
        out.insert(out.indexOf(prev.index) + 1, id);
        continue;
      }
      final next = items.skip(n + 1).where((x) => x.groupTitle == items[n].groupTitle && out.contains(x.index)).firstOrNull;
      out.insert(next == null ? out.length : out.indexOf(next.index), id);
    }
    return out;
  }

  /// Mục đang ẩn, gồm cả mục mới tách ra từ mục cửa hàng đã ẩn (chủ ẩn «Ngành hàng & cách bán» thì các trang
  /// tách từ đó cũng ẩn cho tới khi tự bật lại).
  static Set<int> hiddenFor(SettingsHubSidebarConfig config) => {
        ...config.hidden,
        for (final i in allItems)
          if (i.splitFrom != null && config.hidden.contains(i.splitFrom) && !config.order.contains(i.index)) i.index,
      };

  /// Áp dụng cấu hình tùy chỉnh lên danh sách đã lọc quyền.
  static List<SettingsHubItemDef> applyConfig(
    List<SettingsHubItemDef> permitted,
    SettingsHubSidebarConfig? config,
  ) {
    if (permitted.isEmpty) return const [];
    if (config == null || config.order.isEmpty) return permitted;
    final byId = {for (final item in permitted) item.index: item};
    final hidden = hiddenFor(config);
    return [
      for (final id in mergedOrder(config.order, permitted))
        if (byId[id] case final item? when !hidden.contains(id)) item,
    ];
  }

  /// Gom theo nhóm (thứ tự nhóm cố định, thứ tự mục trong nhóm theo cấu hình).
  static List<({String title, List<SettingsHubItemDef> items})> groupOrderedItems(
    List<SettingsHubItemDef> ordered,
  ) {
    final result = <({String title, List<SettingsHubItemDef> items})>[];
    for (final g in groups) {
      final items = ordered.where((i) => i.groupTitle == g.title).toList();
      if (items.isNotEmpty) result.add((title: g.title, items: items));
    }
    return result;
  }
}
