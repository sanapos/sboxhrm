import 'package:flutter/material.dart';

import '../config/sbox_app_variant.dart';
import '../models/pos_sell_industry.dart';
import 'pos_sell_settings_helper.dart';
import 'settings_hub_catalog.dart';

/// Một thiết lập cụ thể (một công tắc, một ô nhập, một khối) và trang chứa nó.
class SettingsFeatureDef {
  const SettingsFeatureDef(this.label, this.itemCode, {this.anchor, this.keywords = const []});

  /// Trang không có dòng để tô nổi (trang danh sách, hộp thoại): chỉ mở trang.
  static const pageOnly = '';

  /// Tên hiện trong kết quả tìm — đúng chữ khách thấy trên trang.
  final String label;

  /// Mã mục chứa thiết lập này ([SettingsHubItemDef.code]).
  final String itemCode;

  /// Dòng sẽ cuộn tới và tô nổi (`SettingsAnchor`). Bỏ trống = [label]; dòng chỉ hiện khi bật dòng khác thì đặt
  /// theo dòng luôn hiện đó.
  final String? anchor;

  /// Từ khách hay gõ mà tên không có (viết thường, có dấu).
  final List<String> keywords;

  String? get target => anchor == pageOnly ? null : anchor ?? label;

  String get searchText => '$label ${SettingsHubCatalog.keywordText(keywords)}'.toLowerCase();
}

/// Từng thiết lập nằm trong các trang của Thiết lập SBOX — để ô tìm kiếm trả lời «có chỗ chỉnh cái này không,
/// ở đâu» và mở tới đúng dòng. Trước đây ô tìm chỉ biết tên trang: gõ «loa momo», «số liên», «ca đêm» không ra.
///
/// Thêm / đổi tên một dòng thiết lập thì sửa ở đây; `test/settings_features_test.dart` bắt neo và nhãn lạc.
abstract final class SettingsHubFeatures {
  static const _sell = <SettingsFeatureDef>[
    // ── Thông tin cửa hàng
    SettingsFeatureDef('In trên hóa đơn bán hàng', 'store',
        anchor: 'storeInfo', keywords: ['tên cửa hàng', 'tên quán', 'địa chỉ', 'số điện thoại', 'hotline của quán', 'đầu hóa đơn']),
    SettingsFeatureDef('Logo & con dấu', 'store', anchor: 'storeLogo', keywords: ['logo hóa đơn', 'ảnh logo', 'mộc', 'chữ ký']),
    SettingsFeatureDef('Thông tin công ty', 'store', anchor: 'company', keywords: ['mã số thuế', 'mst', 'tên công ty', 'người đại diện']),
    SettingsFeatureDef('Đánh số báo giá & hợp đồng', 'store', anchor: 'docNumbering', keywords: ['số báo giá', 'số hợp đồng']),
    SettingsFeatureDef('Điều khoản mặc định', 'store', anchor: 'defaultTerms', keywords: ['điều khoản báo giá', 'bảo hành']),
    // ── Màn hình bán hàng
    SettingsFeatureDef('Chế độ bán mặc định', 'sellScreen', anchor: 'defaultSellMode', keywords: ['bán nhanh', 'bán thường', 'bán giao hàng']),
    SettingsFeatureDef('Vị trí nhóm sản phẩm', 'sellScreen',
        anchor: 'categoryLayout', keywords: ['nhóm hàng bên trái', 'cột dọc', 'nhóm nằm ngang', 'danh mục món']),
    SettingsFeatureDef('Nút dưới hóa đơn', 'sellScreen', anchor: 'invoiceAction', keywords: ['nút báo chế biến', 'nút báo bếp', 'nút báo kho']),
    SettingsFeatureDef('Báo hết món, sắp xếp thực đơn, phím tắt', 'sellScreen',
        anchor: 'sellMenuNote', keywords: ['khóa món', 'hết hàng tạm', 'thứ tự món', 'ẩn món']),
    SettingsFeatureDef('Cho phép tạm tính', 'sellScreen', anchor: 'provisionalBill', keywords: ['in tạm tính', 'bill tạm', 'phiếu tạm tính']),
    SettingsFeatureDef('Cho phép sửa thời gian bán hàng', 'sellScreen', anchor: 'editSaleTime', keywords: ['sửa giờ hóa đơn', 'lùi ngày bán']),
    SettingsFeatureDef('Khóa đơn tạm đa máy', 'sellScreen', anchor: 'draftLock', keywords: ['nhiều máy cùng sửa', 'khóa bàn']),
    SettingsFeatureDef('Cho bán offline khi mất mạng', 'sellScreen', anchor: 'offlineSale', keywords: ['mất internet', 'mất wifi', 'rớt mạng', 'không có mạng', 'bán không cần mạng', 'ngoại tuyến']),
    // ── Bàn, phòng & tính giờ
    SettingsFeatureDef('Bật bàn / ghế / phòng phục vụ', 'tableRules', anchor: 'enableResources', keywords: ['bán theo bàn', 'không dùng bàn']),
    SettingsFeatureDef('Hiện sơ đồ bàn trên màn bán', 'tableRules', anchor: 'showFloorPlan', keywords: ['ẩn sơ đồ']),
    SettingsFeatureDef('Bắt buộc chọn bàn khi bán', 'tableRules', anchor: 'requireResource'),
    SettingsFeatureDef('Hỏi số khách khi mở bàn', 'tableRules', anchor: 'guestCount', keywords: ['số người', 'lượng khách']),
    SettingsFeatureDef('Dịch vụ tính giờ / block / ngày', 'tableRules', anchor: 'hourlyBilling', keywords: ['tiền giờ', 'giá giờ', 'karaoke', 'bi-a']),
    SettingsFeatureDef('Tự bắt đầu tính giờ khi chọn món', 'tableRules', anchor: 'autoStartTimed', keywords: ['bấm giờ']),
    SettingsFeatureDef('Món tính giờ tự thêm khi mở bàn', 'tableRules', anchor: 'hourlyBilling', keywords: ['tiền giờ mặc định']),
    SettingsFeatureDef('Nhận phòng / trả phòng', 'tableRules', anchor: 'hotelStay', keywords: ['giờ nhận phòng', 'giờ trả phòng', 'check in', 'check out', 'ân hạn']),
    // ── QR order
    SettingsFeatureDef('Tự in phiếu bếp', 'qrOrder', anchor: 'qrAutoPrint', keywords: ['đơn qr tự in']),
    SettingsFeatureDef('Bật xác nhận order (QR)', 'qrOrder', anchor: 'qrConfirm', keywords: ['thu ngân xác nhận món']),
    SettingsFeatureDef('Chỉ gọi món khi đã mở bàn', 'qrOrder', anchor: 'qrRequireOpen', keywords: ['khách ngoài quán quét qr']),
    SettingsFeatureDef('Chỉ gọi món trong phạm vi quán (GPS)', 'qrOrder', anchor: 'qrGeofence', keywords: ['định vị khách']),
    SettingsFeatureDef('Đặt hàng online ngoài cửa hàng', 'qrOrder',
        anchor: 'qrOnline', keywords: ['đơn online', 'giờ nhận đơn', 'giờ mở cửa', 'ngưng nhận đơn', 'đơn tối thiểu', 'phí giao hàng online', 'bán online']),
    SettingsFeatureDef('Thương hiệu trang đặt hàng', 'qrOrder', anchor: 'qrBrand', keywords: ['ảnh quảng cáo', 'banner', 'zalo liên hệ', 'logo menu']),
    SettingsFeatureDef('In mã QR dán bàn', 'qrOrder', anchor: 'qrTables', keywords: ['tem qr', 'qr bàn']),
    // ── Ca thu ngân & ngày bán
    SettingsFeatureDef('Ca thu ngân (mở ca / đóng két)', 'cashShift', anchor: 'cashierShift', keywords: ['giao ca', 'bàn giao ca', 'chốt ca', 'đếm két', 'tiền đầu ca']),
    SettingsFeatureDef('Bán qua nửa đêm', 'cashShift', anchor: 'overnightDay', keywords: ['ngày bán qua đêm', 'giờ chốt ngày', 'quán mở khuya']),
    // ── Kiểm soát hủy / trả
    SettingsFeatureDef('Bắt buộc chọn lý do', 'cancelControl', anchor: 'cancelReason', keywords: ['lý do hủy', 'lý do trả hàng']),
    SettingsFeatureDef('Sau tạm tính cần quản lý duyệt', 'cancelControl', anchor: 'afterBillApproval', keywords: ['mật khẩu quản lý', 'duyệt hủy món']),
    // ── Hoa hồng & gói buổi
    SettingsFeatureDef('Chọn nhân viên làm dịch vụ khi bán', 'staffSale', anchor: 'staffCommission', keywords: ['hoa hồng', 'thợ làm', 'kỹ thuật viên']),
    SettingsFeatureDef('Bắt buộc chọn NV trên dịch vụ', 'staffSale', anchor: 'staffCommission', keywords: ['bắt buộc chọn nhân viên']),
    SettingsFeatureDef('Bán gói nhiều buổi', 'staffSale', anchor: 'sessionPacks', keywords: ['liệu trình', 'thẻ tập', 'gói buổi', 'thẻ trả trước']),
    // ── Đèn bàn bi-a
    SettingsFeatureDef('Bật điều khiển đèn', 'bidaLight', keywords: ['tự tắt đèn', 'rơ-le']),
    SettingsFeatureDef('Tạm dừng giờ vẫn sáng đèn', 'bidaLight'),
    // ── Tài khoản nhận tiền
    SettingsFeatureDef('Tài khoản ngân hàng cửa hàng', 'payment', keywords: ['số tài khoản', 'stk', 'thêm ngân hàng', 'vietqr']),
    SettingsFeatureDef('Ưu tiên nhận chuyển khoản trên màn bán', 'payment',
        anchor: 'Tài khoản ngân hàng cửa hàng', keywords: ['tài khoản mặc định', 'nhiều tài khoản']),
    SettingsFeatureDef('QR tĩnh in trên hóa đơn', 'payment', keywords: ['ảnh qr', 'tấm qr in sẵn']),
    SettingsFeatureDef('Mã QR khi thanh toán', 'payment', keywords: ['hiện mã qr nổi', 'qr trên màn bán']),
    SettingsFeatureDef('Tự báo có tiền (Tingee)', 'payment', keywords: ['tingee', 'tự xác nhận chuyển khoản', 'báo có', 'biến động số dư', 'tự động gạch nợ']),
    SettingsFeatureDef('Tự xác nhận qua loa MoMo', 'payment', keywords: ['loa momo', 'loa báo tiền', 'loa đọc tiền', 'loa thần tài', 'momo']),
    SettingsFeatureDef('Mã MoMo theo chi nhánh', 'payment',
        anchor: 'Tự xác nhận qua loa MoMo', keywords: ['mã cửa hàng momo', 'store_id', 'mã loa']),
    // ── Thuế VAT & phụ thu
    SettingsFeatureDef('Thuế VAT khi bán', 'taxFees', anchor: 'vat', keywords: ['giá đã gồm thuế', 'giá chưa gồm thuế', 'thuế suất', 'gtgt']),
    SettingsFeatureDef('Phụ thu & phí giao hàng', 'taxFees', anchor: 'fees', keywords: ['phí dịch vụ', 'phí phục vụ', 'service charge', 'phí ship']),
    // ── Hóa đơn điện tử
    SettingsFeatureDef('Xuất hóa đơn điện tử', 'einvoice', anchor: 'einvoiceIssue', keywords: ['tự xuất hóa đơn', 'hỏi thu ngân khi thanh toán', 'mã tra cứu']),
    SettingsFeatureDef('Tài khoản Viettel, Easy, MISA, VNPT', 'einvoice', anchor: 'einvoiceAccount', keywords: ['nhà cung cấp hóa đơn', 'mẫu số', 'ký hiệu']),
    SettingsFeatureDef('Thuế khi xuất hóa đơn', 'einvoice', anchor: 'einvoiceTax'),
    // ── Đơn vị giao hàng
    SettingsFeatureDef('Tự in tem vận đơn', 'shipping', anchor: 'shipLabel', keywords: ['khổ tem 100x150', 'nhãn ghtk', 'nhãn ghn']),
    // ── Máy in
    SettingsFeatureDef('Thêm máy in LAN, Bluetooth, USB', 'printers',
        anchor: 'localPrinters', keywords: ['cài máy in', 'máy in nội bộ', 'xprinter', 'máy in sunmi', 'máy in bếp', 'máy in tem', 'địa chỉ ip máy in']),
    SettingsFeatureDef('Gán sản phẩm vào từng máy in', 'printers',
        anchor: 'localPrinters', keywords: ['gán món', 'món nào in máy nào', 'chia máy in', 'bếp và bar']),
    SettingsFeatureDef('Mở két tiền khi in hóa đơn', 'printers', anchor: 'localPrinters', keywords: ['mở két', 'két tiền', 'ngăn kéo', 'két không bật']),
    SettingsFeatureDef('Khổ giấy, độ đậm, cắt giấy', 'printers',
        anchor: 'localPrinters', keywords: ['khổ giấy', 'giấy k58', 'giấy k80', 'in mờ', 'chữ nhạt', 'cắt giấy']),
    SettingsFeatureDef('Máy in cloud', 'printers', anchor: 'cloudPrinters', keywords: ['print agent', 'in từ web', 'in từ máy khác', 'máy in dùng chung', 'trình máy in', 'máy in cửa hàng', 'tải trình in']),
    SettingsFeatureDef('In hóa đơn khi thanh toán', 'printers', anchor: 'printOnPay', keywords: ['tự in hóa đơn', 'in bill']),
    SettingsFeatureDef('Số bản in (liên)', 'printers', anchor: 'printCopies', keywords: ['số liên', 'in 2 liên', 'in hai bản']),
    SettingsFeatureDef('Gộp hàng cùng loại khi in', 'printers', anchor: 'printMerge'),
    SettingsFeatureDef('In mã VietQR trên hóa đơn', 'printers', anchor: 'printVietQr', keywords: ['qr trên bill']),
    SettingsFeatureDef('Mẫu in hóa đơn', 'printers', anchor: 'printInvoiceTemplate', keywords: ['chọn mẫu bill', 'khổ giấy']),
    SettingsFeatureDef('Tem dán ly (trà sữa)', 'printers', anchor: 'cupLabel', keywords: ['tem ly', 'in tem trà sữa']),
    SettingsFeatureDef('Phiếu báo bếp', 'printers', anchor: 'kitchenSlip', keywords: ['in bếp', 'phiếu chế biến', 'báo chế biến']),
    SettingsFeatureDef('Phiếu báo xuất kho', 'printers', anchor: 'stockSlip', keywords: ['in xuất kho', 'báo kho']),
    SettingsFeatureDef('Hàng đợi in', 'printers', anchor: 'printQueue', keywords: ['lệnh in lỗi', 'in lại', 'kẹt lệnh in']),
    // ── Màn hình phụ
    SettingsFeatureDef('Loại màn hình phụ', 'customerDisplay', keywords: ['màn hình khách', 'màn 2 máy pos']),
    SettingsFeatureDef('Tự mở khi vào bán hàng', 'customerDisplay'),
    SettingsFeatureDef('Mở trên máy / TV khác', 'customerDisplay', keywords: ['tivi', 'link màn hình phụ', 'máy tính bảng']),
    SettingsFeatureDef('Ảnh trình chiếu', 'customerDisplay', keywords: ['ảnh quảng cáo', 'banner', 'slide']),
    SettingsFeatureDef('Video trình chiếu', 'customerDisplay', keywords: ['video quảng cáo']),
    SettingsFeatureDef('Thời gian đổi ảnh / video', 'customerDisplay', keywords: ['số giây']),
    SettingsFeatureDef('Bật tiếng video', 'customerDisplay'),
    SettingsFeatureDef('Giữ màn «Thanh toán thành công»', 'customerDisplay'),
    // ── Công nợ khách hàng
    SettingsFeatureDef('Hạn mức nợ mặc định', 'customerDebt', anchor: 'debtLimit', keywords: ['nợ tối đa']),
    SettingsFeatureDef('Chặn bán nợ khi vượt hạn mức', 'customerDebt', anchor: 'debtOverLimit'),
    SettingsFeatureDef('Hạn thanh toán', 'customerDebt', anchor: 'debtTerm', keywords: ['số ngày nợ', 'bao lâu phải trả']),
    SettingsFeatureDef('Chặn bán nợ thêm khi có đơn quá hạn', 'customerDebt', anchor: 'debtOverdue', keywords: ['nợ quá hạn']),
    // ── Tích điểm
    SettingsFeatureDef('Bật tích điểm / đổi điểm', 'loyalty'),
    SettingsFeatureDef('Tích 1 điểm cho mỗi', 'loyalty', keywords: ['tỷ lệ tích điểm', 'bao nhiêu tiền một điểm']),
    SettingsFeatureDef('1 điểm đổi được', 'loyalty', keywords: ['giá trị điểm']),
    SettingsFeatureDef('Đổi điểm tối đa theo giá trị đơn', 'loyalty', anchor: 'loyaltyMaxPct', keywords: ['phần trăm đổi điểm']),
    SettingsFeatureDef('Hoàn điểm đã đổi khi khách trả hàng', 'loyalty'),
    SettingsFeatureDef('Hạng thành viên', 'loyalty', keywords: ['vip', 'hạng vàng', 'giảm theo hạng']),
    // ── Tồn kho & cân
    SettingsFeatureDef('Cho phép bán khi hết hàng / tồn âm', 'stockScale', anchor: 'negativeStock', keywords: ['bán âm kho', 'chặn bán khi hết']),
    SettingsFeatureDef('Đọc mã vạch cân điện tử', 'stockScale', anchor: 'scaleBarcode', keywords: ['mã cân', 'plu', 'tem cân', 'bán theo ký']),
    SettingsFeatureDef('Cân điện tử nối máy này', 'stockScale', anchor: 'scaleDevice', keywords: ['cân cổng com', 'cân usb', 'cân bluetooth']),
    // ── Phân quyền: quyền con lúc bán, chọn theo từng vai trò
    SettingsFeatureDef('Ai được in tạm tính', 'roles',
        anchor: SettingsFeatureDef.pageOnly, keywords: ['cho nhân viên in tạm tính', 'quyền in tạm tính', 'không in được tạm tính']),
    SettingsFeatureDef('Ai được giảm giá khi bán', 'roles',
        anchor: SettingsFeatureDef.pageOnly, keywords: ['quyền giảm giá', 'nhân viên giảm giá', 'chặn giảm giá']),
    SettingsFeatureDef('Ai được sửa giá khi bán', 'roles',
        anchor: SettingsFeatureDef.pageOnly, keywords: ['quyền sửa giá', 'đổi giá lúc bán', 'chặn sửa giá']),
    SettingsFeatureDef('Ai được hủy hóa đơn đã thu', 'roles', anchor: SettingsFeatureDef.pageOnly, keywords: ['quyền hủy hóa đơn', 'hủy bill']),
    SettingsFeatureDef('Ai được hủy món đã gửi bếp', 'roles', anchor: SettingsFeatureDef.pageOnly, keywords: ['quyền hủy món']),
    SettingsFeatureDef('Ai được xem giá vốn, lợi nhuận', 'roles',
        anchor: SettingsFeatureDef.pageOnly, keywords: ['ẩn giá vốn', 'giấu giá vốn', 'giá nhập', 'tiền lãi']),
    SettingsFeatureDef('Ai được điều chỉnh công nợ', 'roles',
        anchor: SettingsFeatureDef.pageOnly, keywords: ['quyền sửa công nợ', 'quyền sửa hạn mức nợ']),
    // ── Tài khoản nhân viên
    SettingsFeatureDef('Đặt lại mật khẩu nhân viên', 'accounts', anchor: SettingsFeatureDef.pageOnly, keywords: ['quên mật khẩu', 'đổi mật khẩu nhân viên']),
    SettingsFeatureDef('Khu vực bàn được phục vụ', 'accounts', anchor: SettingsFeatureDef.pageOnly, keywords: ['phân khu', 'nhân viên order']),
    // ── Thông báo
    SettingsFeatureDef('Đẩy lên điện thoại', 'notifications', keywords: ['tắt thông báo', 'chuông', 'rung']),
    SettingsFeatureDef('Giờ yên lặng', 'notifications', keywords: ['không làm phiền', 'tắt chuông ban đêm']),
    SettingsFeatureDef('Ai nhận thông báo gì', 'notifications', keywords: ['thông báo của nhân viên']),
    // ── Trợ lý AI
    SettingsFeatureDef('Khóa AI riêng của cửa hàng', 'ai', keywords: ['api key', 'gemini', 'claude']),
    SettingsFeatureDef('Hồ sơ cửa hàng cho trợ lý', 'ai', keywords: ['dạy trợ lý']),
    // ── Zalo bot
    SettingsFeatureDef('Token bot', 'zaloBot', keywords: ['tạo bot zalo']),
    SettingsFeatureDef('Danh sách nhân viên đã liên kết Zalo', 'zaloBot', anchor: 'Nhân viên đã liên kết', keywords: ['liên kết zalo']),
  ];

  /// Chỉ có ở SBOX HRM. Để riêng: app SBOX Bán Hàng không được nhắc chức năng nhân sự (App Store 2.3.1).
  static const _hr = <SettingsFeatureDef>[
    SettingsFeatureDef('Gửi thông báo qua Zalo', 'zaloBot', keywords: ['phiếu lương', 'quên chấm công', 'báo lương', 'báo phạt', 'duyệt đơn']),
    SettingsFeatureDef('Ẩn số tiền', 'zaloBot', keywords: ['giấu lương']),
    SettingsFeatureDef('Ngày làm việc kết thúc lúc', 'system', anchor: 'dayEnd', keywords: ['giờ chốt ngày', 'ca đêm tính ngày nào']),
    SettingsFeatureDef('Cách tính công trong ngày', 'system', anchor: 'workCredit', keywords: ['đủ 1 công', 'nửa công', 'số giờ một công']),
    SettingsFeatureDef('Cho phép xin sửa / bổ sung công', 'system', anchor: 'correction', keywords: ['chấm công bù', 'quên chấm công']),
    SettingsFeatureDef('Duyệt đơn nghỉ phép', 'system', anchor: 'leaveApproval', keywords: ['số cấp duyệt', 'ai duyệt phép']),
    SettingsFeatureDef('Phương thức xác thực', 'mobileAttendance', anchor: SettingsFeatureDef.pageOnly, keywords: ['khuôn mặt', 'gps', 'wi-fi công ty']),
    SettingsFeatureDef('Bán kính mặc định', 'mobileAttendance', anchor: SettingsFeatureDef.pageOnly, keywords: ['phạm vi chấm công', 'mét']),
    SettingsFeatureDef('Tự duyệt khi chấm tại công ty', 'mobileAttendance', anchor: SettingsFeatureDef.pageOnly),
    SettingsFeatureDef('Vị trí chấm công', 'mobileAttendance', anchor: 'attLocations', keywords: ['thêm vị trí', 'địa điểm chấm công']),
    SettingsFeatureDef('Máy được phép chấm công', 'mobileAttendance', anchor: 'attDevices', keywords: ['duyệt máy', 'đổi máy', 'thiết bị chấm công']),
    SettingsFeatureDef('Quên chấm công', 'penalty', keywords: ['phạt quên chấm']),
    SettingsFeatureDef('Nghỉ không phép', 'penalty', keywords: ['phạt nghỉ']),
    SettingsFeatureDef('Cách thu tiền phạt', 'penalty', keywords: ['trừ lương']),
    SettingsFeatureDef('Tự duyệt phạt sau kết ca', 'penalty'),
    SettingsFeatureDef('Tỷ lệ đóng', 'insurance', keywords: ['bhxh', 'bhyt', 'bhtn', 'phần trăm bảo hiểm']),
    SettingsFeatureDef('Lương cơ sở', 'insurance'),
    SettingsFeatureDef('Mức trần lương đóng bảo hiểm', 'insurance'),
    SettingsFeatureDef('Cửa hàng thuộc vùng', 'insurance', keywords: ['lương tối thiểu vùng']),
    SettingsFeatureDef('Giảm trừ gia cảnh (mỗi tháng)', 'tax', keywords: ['bản thân', 'người phụ thuộc']),
    SettingsFeatureDef('Biểu thuế lũy tiến', 'tax', keywords: ['bậc thuế']),
    SettingsFeatureDef('Người phụ thuộc của nhân viên', 'tax'),
    SettingsFeatureDef('Phép năm mặc định', 'annualLeave', keywords: ['12 ngày phép', 'số ngày phép']),
    SettingsFeatureDef('Phép thâm niên', 'annualLeave'),
    SettingsFeatureDef('Cho duyệt khi không đủ phép', 'annualLeave', keywords: ['nghỉ âm phép']),
    SettingsFeatureDef('Phép còn lại cuối năm', 'annualLeave', keywords: ['chuyển phép', 'phép tồn']),
    SettingsFeatureDef('Tiền phép', 'annualLeave', keywords: ['trả tiền phép chưa nghỉ']),
    SettingsFeatureDef('Múi giờ nơi đặt máy', 'device', anchor: SettingsFeatureDef.pageOnly, keywords: ['sai giờ', 'đặt lại giờ máy chấm công']),
  ];

  /// Phần có ở app SBOX Bán Hàng.
  static const pos = _sell;

  static List<SettingsFeatureDef> get all => SboxAppVariant.standalonePos ? _sell : const [..._sell, ..._hr];

  /// Thiết lập nằm trong các trang [items] người dùng mở được, bỏ dòng ngành đang chọn không có.
  static List<SettingsFeatureDef> of(Iterable<SettingsHubItemDef> items) {
    final codes = {for (final i in items) i.code};
    final profile = PosSellSettingsHelper.lastProfile;
    bool shown(SettingsFeatureDef f) => switch (f.anchor) {
          'hotelStay' => profile == null || profile == PosSellProfile.hotel || PosSellSettingsHelper.usageHas('dayProducts'),
          'cupLabel' || 'kitchenSlip' => profile == null || profile.usesKitchenNotify,
          // SBOX POS iOS không dùng vị trí.
          'qrGeofence' => !SboxAppVariant.iosPosApp,
          _ => true,
        };
    return [
      for (final f in all)
        if (codes.contains(f.itemCode) && shown(f)) f,
    ];
  }

  /// Cài đặt của riêng người dùng — nằm ở trang «Cài đặt», nhưng khách hay vào Thiết lập SBOX để tìm.
  static const personal = <SettingsPersonalDef>[
    SettingsPersonalDef('Thông tin tài khoản', Icons.person_outline_rounded, 'meProfile', keywords: ['đổi tên', 'họ tên', 'số điện thoại của tôi']),
    SettingsPersonalDef('Đổi mật khẩu', Icons.lock_outline_rounded, 'mePassword', keywords: ['mật khẩu đăng nhập', 'mật khẩu của tôi']),
    SettingsPersonalDef('Đăng nhập bằng vân tay / khuôn mặt', Icons.fingerprint_rounded, 'meQuickLogin',
        keywords: ['face id', 'touch id', 'khóa khi mở lại app', 'khóa ứng dụng']),
    SettingsPersonalDef('Ngôn ngữ', Icons.language_rounded, 'meLanguage',
        keywords: ['tiếng anh', 'english', 'language', 'tiếng hàn', 'tiếng nhật', 'tiếng trung']),
    SettingsPersonalDef('Thanh công cụ dưới', Icons.view_week_outlined, 'meBottomBar', keywords: ['thanh menu dưới', 'đổi nút dưới']),
    SettingsPersonalDef('Gói dịch vụ', Icons.verified_user_outlined, 'meLicense', keywords: ['gia hạn', 'hết hạn', 'nâng cấp', 'bản quyền']),
    SettingsPersonalDef('Phiên bản', Icons.app_shortcut, 'meVersion', keywords: ['cập nhật ứng dụng', 'cập nhật phần mềm', 'bản mới', 'version']),
    SettingsPersonalDef('Trợ giúp', Icons.help_outline_rounded, 'meHelp', keywords: ['hotline', 'tổng đài', 'liên hệ', 'hỗ trợ', 'hướng dẫn']),
    SettingsPersonalDef('Báo lỗi & Góp ý', Icons.bug_report_outlined, 'meFeedback', keywords: ['phản hồi', 'góp ý', 'báo lỗi']),
    SettingsPersonalDef('Đăng xuất', Icons.logout_rounded, 'meLogout', keywords: ['thoát', 'đổi tài khoản']),
    SettingsPersonalDef('Xóa tài khoản', Icons.person_remove_outlined, 'meDelete', keywords: ['hủy tài khoản']),
  ];
}

/// Một dòng của trang «Cài đặt» cá nhân; [anchor] = dòng sẽ cuộn tới và tô nổi khi mở từ ô tìm.
class SettingsPersonalDef {
  const SettingsPersonalDef(this.label, this.icon, this.anchor, {required this.keywords});

  final String label;
  final IconData icon;
  final String anchor;
  final List<String> keywords;

  String get searchText => '$label ${SettingsHubCatalog.keywordText(keywords)}'.toLowerCase();
}
