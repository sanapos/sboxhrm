import '../models/cash_transaction.dart';
import '../models/pos_sale_order.dart';
import '../services/api_service.dart';
import 'pos_einvoice_qr.dart';
import 'pos_sell_print_settings.dart';
import 'pos_sell_store_settings.dart';

/// Tiện ích tạo VietQR cho màn bán hàng POS.
class PosVietQrHelper {
  /// Số đang lưu ở cổng Tingee là VA (không phải STK thật của cửa hàng): dạng «TGE…», hoặc trùng một bản ghi
  /// tài khoản ghi chú «Tingee VA». Không đoán theo chữ cái — STK thật có thể có chữ («MS00P…»), VA có thể toàn số.
  static bool isVirtualAccount(String? number, [List<BankAccount> accounts = const []]) {
    final n = (number ?? '').trim();
    if (n.isEmpty) return false;
    if (n.toUpperCase().startsWith('TGE')) return true;
    final lower = n.toLowerCase();
    return accounts.any((a) => a.accountNumber.trim().toLowerCase() == lower && isTingeeVaRecord(a));
  }

  /// Bản ghi tài khoản là VA Tingee (do máy chủ tạo khi gắn Tingee), không phải tài khoản cửa hàng tự khai.
  /// Tài khoản cửa hàng có chữ (định danh / gắn loa, vd. «MS00P…») KHÔNG phải VA — trước đây mọi số có chữ
  /// đều bị coi là VA nên không chọn được làm tài khoản nhận tiền.
  /// (Không so với số VA đang lưu ở cổng: cổng chép cả STK mặc định của cửa hàng vào ô đó.)
  static bool isTingeeVaRecord(BankAccount a) {
    final n = a.accountNumber.trim();
    if (n.isEmpty) return false;
    if ((a.note ?? '').trim().toLowerCase() == 'tingee va') return true;
    return n.toUpperCase().startsWith('TGE');
  }

  /// QR Tingee: ưu tiên số VA (TGE…) — đúng tài khoản Tingee nhận webhook.
  static BankAccount? resolveTingeeQrAccount(
    List<BankAccount> accounts, {
    required String vaAccountNumber,
    String? preferredId,
  }) {
    if (accounts.isEmpty) return null;
    final va = vaAccountNumber.trim();
    if (va.isNotEmpty) {
      for (final a in accounts) {
        if (a.accountNumber.trim().toLowerCase() == va.toLowerCase()) {
          return a;
        }
      }
      final template = resolveAccount(accounts, preferredId: preferredId);
      if (template != null) {
        return BankAccount(
          id: 'tingee-va:$va',
          accountName: template.accountName,
          accountNumber: va,
          bankCode: template.bankCode,
          bankName: template.bankName,
          bankShortName: template.bankShortName,
          branchName: template.branchName,
          bankLogoUrl: template.bankLogoUrl,
          isDefault: false,
          note: 'Tingee VA',
          vietQRTemplate: template.vietQRTemplate,
        );
      }
    }
    return resolveAccount(accounts, preferredId: preferredId);
  }

  /// Đưa VA vào list để panel VietQR resolve đúng (không rơi về STK mặc định).
  static List<BankAccount> withTingeeVaAccount(
    List<BankAccount> accounts, {
    required String vaAccountNumber,
    String? preferredId,
  }) {
    final acc = resolveTingeeQrAccount(
      accounts,
      vaAccountNumber: vaAccountNumber,
      preferredId: preferredId,
    );
    if (acc == null) return accounts;
    if (accounts.any((a) =>
        a.accountNumber.trim().toLowerCase() ==
        acc.accountNumber.trim().toLowerCase())) {
      return accounts;
    }
    return [acc, ...accounts];
  }

  static BankAccount? resolveAccount(
    List<BankAccount> accounts, {
    String? preferredId,
  }) {
    if (accounts.isEmpty) return null;
    if (preferredId != null && preferredId.isNotEmpty) {
      for (final a in accounts) {
        if (a.id == preferredId) return a;
      }
    }
    for (final a in accounts) {
      if (a.isDefault) return a;
    }
    return accounts.first;
  }

  static String transferNote({String? orderNo, String? prefix}) {
    final parts = <String>[];
    if (prefix != null && prefix.trim().isNotEmpty) parts.add(prefix.trim());
    if (orderNo != null && orderNo.trim().isNotEmpty) parts.add(orderNo.trim());
    return parts.isEmpty ? 'Thanh toan POS' : parts.join(' ');
  }

  /// Mã đối soát in trong nội dung chuyển khoản: mỗi ĐƠN một mã riêng = số đơn + 4 ký tự đầu của mã định danh
  /// đơn (vd. «TMP05A3F9»). Số đơn nháp «TMP{ô}» dùng lại cho mọi đơn cùng ô hóa đơn, nên chỉ in số đơn thì tiền
  /// về trễ của đơn trước khớp nhầm sang đơn sau. Phải giống quy tắc máy chủ (PosTransferCode.For).
  static String transferCode(String orderNo, String? orderId) {
    final no = orderNo.trim();
    final hex = (orderId ?? '').replaceAll('-', '').trim();
    if (no.isEmpty || hex.length < 4) return no;
    return no + hex.substring(0, 4).toUpperCase();
  }

  static String? qrImageUrl({
    required BankAccount account,
    required double amount,
    String? description,
  }) {
    if (amount <= 0) return null;
    final code = account.bankCode.trim();
    final number = account.accountNumber.trim();
    if (code.isEmpty || number.isEmpty) return null;
    return account.generateVietQRUrl(
      amount: amount,
      description: description,
    );
  }

  /// Chuỗi VietQR chuẩn NAPAS (EMVCo) sinh tại máy — in bill không cần tải ảnh
  /// img.vietqr.io (mất mạng / mạng chậm là mất mã). [bankBin] nhận BIN 6 số hoặc mã ngân hàng của VietQR
  /// («VCB», «MB», «ICB»… — xem [bankBinOf]); mã lạ → null (người gọi dùng ảnh img.vietqr.io).
  static String? emvPayload({
    required String bankBin,
    required String accountNumber,
    double? amount,
    String? description,
  }) {
    final bin = bankBinOf(bankBin) ?? '';
    final acc = accountNumber.trim();
    if (!RegExp(r'^\d{6}$').hasMatch(bin) ||
        !RegExp(r'^[A-Za-z0-9]{1,19}$').hasMatch(acc)) {
      return null;
    }
    String f(String id, String v) =>
        '$id${v.length.toString().padLeft(2, '0')}$v';
    final amt = (amount ?? 0).round();
    var note = _asciiNote(description ?? '');
    if (note.length > 50) note = note.substring(0, 50).trim();
    final buf = StringBuffer()
      ..write(f('00', '01'))
      ..write(f('01', amt > 0 ? '12' : '11'))
      ..write(f(
          '38',
          f('00', 'A000000727') +
              f('01', f('00', bin) + f('01', acc)) +
              f('02', 'QRIBFTTA')))
      ..write(f('53', '704'));
    if (amt > 0) buf.write(f('54', '$amt'));
    buf.write(f('58', 'VN'));
    if (note.isNotEmpty) buf.write(f('62', f('08', note)));
    buf.write('6304');
    final body = buf.toString();
    return body + crc16(body).toRadixString(16).toUpperCase().padLeft(4, '0');
  }

  /// BIN 6 số của ngân hàng (NAPAS) từ BIN hoặc mã ngắn VietQR / tên thường gặp («VCB», «Vietcombank», «MBBank»…).
  /// Tài khoản lưu mã chữ vẫn sinh được QR tại máy — không phải tải ảnh img.vietqr.io.
  static String? bankBinOf(String? code) {
    final raw = (code ?? '').trim();
    if (RegExp(r'^\d{6}$').hasMatch(raw)) return raw;
    final k = raw.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    if (k.isEmpty) return null;
    return _binByCode[k];
  }

  static const _binByCode = <String, String>{
    'vcb': '970436', 'vietcombank': '970436',
    'icb': '970415', 'ctg': '970415', 'vietinbank': '970415',
    'bidv': '970418',
    'vba': '970405', 'agribank': '970405',
    'mb': '970422', 'mbb': '970422', 'mbbank': '970422',
    'tcb': '970407', 'techcombank': '970407',
    'acb': '970416',
    'vpb': '970432', 'vpbank': '970432',
    'tpb': '970423', 'tpbank': '970423',
    'stb': '970403', 'sacombank': '970403',
    'hdb': '970437', 'hdbank': '970437',
    'vib': '970441',
    'shb': '970443',
    'eib': '970431', 'eximbank': '970431',
    'msb': '970426', 'maritimebank': '970426',
    'ocb': '970448',
    'scb': '970429',
    'seab': '970440', 'seabank': '970440',
    'lpb': '970449', 'lpbank': '970449', 'lienvietpostbank': '970449',
    'nab': '970428', 'namabank': '970428',
    'abb': '970425', 'abbank': '970425',
    'bab': '970409', 'bacabank': '970409',
    'vab': '970427', 'vietabank': '970427',
    'vccb': '970454', 'bvbank': '970454', 'banviet': '970454',
    'pgb': '970430', 'pgbank': '970430',
    'pvcb': '970412', 'pvcombank': '970412',
    'ncb': '970419',
    'kienlongbank': '970452', 'klb': '970452',
    'vietbank': '970433',
    'bvb': '970438', 'baovietbank': '970438',
    'sgicb': '970400', 'saigonbank': '970400',
    'gpb': '970408', 'gpbank': '970408',
    'oceanbank': '970414',
    'dob': '970406', 'dongabank': '970406',
    'cbb': '970444', 'cbbank': '970444',
    'coopbank': '970446',
    'shbvn': '970424', 'shinhanbank': '970424',
    'wvn': '970457', 'woori': '970457',
    'uob': '970458',
    'scvn': '970410', 'standardchartered': '970410',
    'pbvn': '970439', 'publicbank': '970439',
    'ivb': '970434', 'indovinabank': '970434',
    'vrb': '970421',
    'hlbvn': '970442', 'hongleong': '970442',
    'hsbc': '458761',
    'cimb': '422589',
    'kbank': '668888', 'kasikornbank': '668888',
    'cake': '546034',
    'ubank': '546035',
    'timo': '963388',
  };

  /// URL ảnh img.vietqr.io (do [BankAccount.generateVietQRUrl] tạo) → chuỗi VietQR tại máy.
  static String? emvPayloadFromImageUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host != 'img.vietqr.io' || uri.pathSegments.isEmpty) {
      return null;
    }
    var seg = uri.pathSegments.last;
    if (seg.toLowerCase().endsWith('.png')) seg = seg.substring(0, seg.length - 4);
    final parts = seg.split('-');
    if (parts.length < 3) return null;
    return emvPayload(
      bankBin: parts.first,
      accountNumber: parts.sublist(1, parts.length - 1).join('-'),
      amount: double.tryParse(uri.queryParameters['amount'] ?? ''),
      description: uri.queryParameters['addInfo'],
    );
  }

  /// CRC-16/CCITT-FALSE (đa thức 0x1021, khởi tạo 0xFFFF) — trường 63 của VietQR.
  static int crc16(String data) {
    var crc = 0xFFFF;
    for (final b in data.codeUnits) {
      crc ^= (b & 0xFF) << 8;
      for (var i = 0; i < 8; i++) {
        crc = (crc & 0x8000) != 0 ? ((crc << 1) ^ 0x1021) : (crc << 1);
        crc &= 0xFFFF;
      }
    }
    return crc;
  }

  static const _vnFrom =
      'àáạảãâầấậẩẫăằắặẳẵèéẹẻẽêềếệểễìíịỉĩòóọỏõôồốộổỗơờớợởỡùúụủũưừứựửữỳýỵỷỹđ';
  static const _vnTo =
      'aaaaaaaaaaaaaaaaaeeeeeeeeeeeiiiiiooooooooooooooooouuuuuuuuuuuyyyyyd';

  /// Nội dung CK chỉ nhận chữ không dấu / số / khoảng trắng (app ngân hàng từ chối ký tự lạ).
  static String _asciiNote(String raw) {
    final out = StringBuffer();
    for (final ch in raw.split('')) {
      final lower = ch.toLowerCase();
      final i = _vnFrom.indexOf(lower);
      final c = i >= 0 ? _vnTo[i] : lower;
      final keep = RegExp(r'[a-z0-9 ]').hasMatch(c) ? c : ' ';
      out.write(ch == lower ? keep : keep.toUpperCase());
    }
    return out.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// Đơn đã hoàn tất và thu đủ (kể cả trả hàng làm giảm phải trả) — hóa đơn không in mã VietQR nữa.
  /// Trước đây đơn trả đủ vẫn in mã đòi lại toàn bộ tổng tiền → khách quét là chuyển khoản lần hai.
  static bool isFullyPaid(PosSaleOrder order) {
    if (order.status != 'Completed') return false;
    final payable = order.total + order.vatAmount + order.surchargeAmount + order.deliveryFee;
    return order.balanceDue <= 0.5 && order.paidAmount + 0.5 >= payable;
  }

  /// Mã QR của lần thu chuyển khoản vừa chốt mà tiền chưa được báo về ([PosSaleOrder.transferQrUrl]).
  /// Từ 15/12/2026 đơn trả đủ không in mã → quán bấm «Hoàn tất» rồi mới đưa hóa đơn cho khách quét bị mất mã
  /// (tạm tính vẫn có). Trả tiền mặt / tiền đã về / in lại sau đó: không có mã.
  static String? _pendingTransferQr(PosSaleOrder order) {
    final url = (order.transferQrUrl ?? '').trim();
    return url.isEmpty ? null : url;
  }

  /// Số tiền QR hóa đơn đòi — dùng chung cho mã QR và dòng chữ in cạnh mã.
  static double qrAmountForOrder(PosSaleOrder order) {
    if (order.transferQrAmount > 0 && isFullyPaid(order) && _pendingTransferQr(order) != null) {
      return order.transferQrAmount;
    }
    // Tổng phải trả gồm VAT + phụ thu + phí giao (order.total chỉ là tiền hàng);
    // đơn còn nợ → QR đòi đúng phần còn lại.
    final payable = order.total + order.vatAmount + order.surchargeAmount + order.deliveryFee;
    return order.balanceDue > 0.5
        ? order.balanceDue
        : (payable > 0 ? payable : order.paidAmount);
  }

  /// URL VietQR theo tổng đơn — dùng khi in hóa đơn (cờ «In mã VietQR»).
  /// Không tạo được QR động (chưa khai tài khoản, ngân hàng thiếu mã) → mã QR tĩnh của cửa hàng
  /// ([staticQrPayload], «qrdata:…»); có cả hai thì QR động thắng.
  static String? qrImageUrlForOrder(
    PosSaleOrder order, {
    required List<BankAccount> accounts,
    String? preferredAccountId,
    String? staticQrPayload,
  }) {
    if (isFullyPaid(order)) return _pendingTransferQr(order);
    final amount = qrAmountForOrder(order);
    final note = transferNote(orderNo: order.orderNo, prefix: 'POS');
    final account = accounts.isEmpty
        ? null
        : resolveAccount(
            accounts,
            preferredId: preferredAccountId,
          );
    final dynamicUrl = account == null
        ? null
        : qrImageUrl(
            account: account,
            amount: amount,
            description: note,
          );
    if (dynamicUrl != null) return dynamicUrl;
    return staticQrPrintUrl(staticQrPayload, amount: amount, description: note);
  }

  /// Mã QR tĩnh → «qrdata:…» cho bộ in. Mã là VietQR chuyển khoản tới TÀI KHOẢN (NAPAS, dịch vụ QRIBFTTA)
  /// thì dựng lại kèm số tiền + nội dung (khách quét khỏi gõ tiền); mã khác (ví, thẻ, QR thanh toán của
  /// ngân hàng) in nguyên nội dung. Rỗng → null.
  static String? staticQrPrintUrl(String? payload, {double? amount, String? description}) {
    final raw = (payload ?? '').trim();
    if (raw.isEmpty) return null;
    final t = parseVietQrTransfer(raw);
    if (t != null && t.service == 'QRIBFTTA' && (amount ?? 0) > 0) {
      final emv = emvPayload(
        bankBin: t.bin,
        accountNumber: t.account,
        amount: amount,
        description: description,
      );
      if (emv != null) return posInlineQrUrl(emv);
    }
    return posInlineQrUrl(raw);
  }

  /// Đọc VietQR (EMVCo, NAPAS — GUID A000000727 ở trường 38): BIN, số tài khoản / thẻ, mã dịch vụ.
  /// Không phải VietQR → null.
  static ({String bin, String account, String service})? parseVietQrTransfer(String payload) {
    final top = _tlv(payload.trim());
    final t38 = top?['38'];
    if (t38 == null) return null;
    final m38 = _tlv(t38);
    if (m38 == null || (m38['00'] ?? '').toUpperCase() != 'A000000727') return null;
    final ben = _tlv(m38['01'] ?? '');
    final bin = (ben?['00'] ?? '').trim();
    final acc = (ben?['01'] ?? '').trim();
    if (!RegExp(r'^\d{6}$').hasMatch(bin) || acc.isEmpty) return null;
    return (bin: bin, account: acc, service: (m38['02'] ?? '').trim().toUpperCase());
  }

  /// Tách chuỗi TLV EMVCo (mã 2 số + độ dài 2 số + giá trị). Sai cấu trúc → null.
  static Map<String, String>? _tlv(String s) {
    final out = <String, String>{};
    var i = 0;
    while (i < s.length) {
      if (i + 4 > s.length) return null;
      final id = s.substring(i, i + 2);
      final len = int.tryParse(s.substring(i + 2, i + 4));
      if (len == null || i + 4 + len > s.length) return null;
      out[id] = s.substring(i + 4, i + 4 + len);
      i += 4 + len;
    }
    return out;
  }

  /// Tải TKNH + prefs in → URL VietQR (null nếu tắt / thiếu TK).
  static Future<String?> resolvePrintImageUrlForOrder(
    PosSaleOrder order, {
    bool? printEnabled,
    String? preferredAccountId,
  }) async {
    final enabled =
        printEnabled ?? (await PosSellPrintSettings.load()).printVietQrOnReceipt;
    if (!enabled) return null;
    if (isFullyPaid(order)) return _pendingTransferQr(order);

    final store = await PosSellStoreSettings.load();
    final preferred = preferredAccountId ?? store.vietQrBankAccountId;

    final api = ApiService();
    var res = await api.getPosBankAccounts();
    if (res['isSuccess'] != true || res['data'] is! List) {
      res = await api.getBankAccounts();
    }

    final accounts = <BankAccount>[];
    if (res['isSuccess'] == true && res['data'] is List) {
      for (final raw in res['data'] as List) {
        if (raw is! Map) continue;
        try {
          final a = BankAccount.fromJson(Map<String, dynamic>.from(raw));
          if (a.isActive) accounts.add(a);
        } catch (_) {}
      }
    }
    // Không tải được tài khoản / chưa khai tài khoản → vẫn in mã QR tĩnh của cửa hàng (nếu có).
    return qrImageUrlForOrder(
      order,
      accounts: accounts,
      preferredAccountId: preferred,
      staticQrPayload: store.staticQrPayload,
    );
  }
}
