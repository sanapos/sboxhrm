import '../models/cash_transaction.dart';
import 'pos_vietqr_helper.dart';

/// Thứ tự ưu tiên tài khoản nhận chuyển khoản trên màn bán (máy chủ lưu, dùng chung mọi máy của cửa hàng).
/// Khóa: «tingee», «momo_loa» hoặc id tài khoản ngân hàng. Đứng đầu = mặc định khi bấm «Chuyển khoản».
/// Cửa hàng chưa sắp xếp → danh sách lưu rỗng → màn bán giữ cách chọn cũ.
class PosTransferPriority {
  PosTransferPriority._();

  static const tingeeKey = 'tingee';
  static const momoKey = 'momo_loa';

  static List<String> saved(Map<String, dynamic>? gatewaySettings) {
    final raw = gatewaySettings?['transferOrder'];
    if (raw is! List) return const [];
    return raw.map((e) => e.toString().trim().toLowerCase()).where((e) => e.isNotEmpty).toList();
  }

  /// Nguồn mặc định khi cửa hàng chưa sắp xếp (đúng quy tắc cũ của màn bán).
  static String? defaultKey({
    required List<BankAccount> accounts,
    required bool tingeeAvailable,
    required bool preferTingee,
    required bool momoAvailable,
    required bool momoAutoConfirm,
    String? preferredBankId,
  }) {
    if (preferTingee && tingeeAvailable) return tingeeKey;
    if (!preferTingee && momoAvailable && momoAutoConfirm) return momoKey;
    final bank = PosVietQrHelper.resolveAccount(accounts, preferredId: preferredBankId);
    if (bank != null && !PosVietQrHelper.isTingeeVaRecord(bank)) return bank.id.toLowerCase();
    if (tingeeAvailable) return tingeeKey;
    return momoAvailable ? momoKey : null;
  }

  /// Xếp [available] theo [saved]. Nguồn chưa có trong thứ tự đã lưu (vừa thêm) nằm cuối — trừ khi nó đang là
  /// mặc định theo thiết lập ([defaultKey], vd. vừa bật tự xác nhận) thì lên đầu.
  static List<String> resolve({
    required List<String> saved,
    required List<String> available,
    String? defaultKey,
  }) {
    final left = <String>[];
    for (final k in available) {
      final key = k.toLowerCase();
      if (!left.contains(key)) left.add(key);
    }
    final out = <String>[];
    for (final k in saved) {
      if (left.remove(k.toLowerCase())) out.add(k.toLowerCase());
    }
    final d = defaultKey?.toLowerCase();
    if (d != null && left.remove(d)) out.insert(0, d);
    return [...out, ...left];
  }

  /// Đổi «STK nhận tiền» trong thiết lập → tài khoản đó đứng trước các STK ngân hàng khác (Tingee / loa giữ chỗ).
  static List<String> withBankFirst(List<String> saved, String bankId) {
    if (saved.isEmpty) return saved;
    final id = bankId.toLowerCase();
    final out = saved.where((k) => k != id).toList();
    final at = out.indexWhere((k) => k != tingeeKey && k != momoKey);
    out.insert(at < 0 ? out.length : at, id);
    return out;
  }
}
