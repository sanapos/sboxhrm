import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/cash_transaction.dart';
import 'package:zkteco_flutter_client/utils/pos_transfer_priority.dart';

BankAccount _bank(String id, {bool isDefault = false}) => BankAccount(
      id: id,
      accountName: 'A',
      accountNumber: '123$id',
      bankCode: '970436',
      bankName: 'VCB',
      isDefault: isDefault,
    );

void main() {
  test('chưa sắp xếp → danh sách lưu rỗng', () {
    expect(PosTransferPriority.saved(null), isEmpty);
    expect(PosTransferPriority.saved({'transferOrder': null}), isEmpty);
    expect(PosTransferPriority.saved({'transferOrder': ['B1', ' momo_loa ']}), ['b1', 'momo_loa']);
  });

  test('xếp theo thứ tự đã lưu, bỏ tài khoản đã xóa, tài khoản mới nằm cuối', () {
    expect(
      PosTransferPriority.resolve(
        saved: ['b2', 'da_xoa', 'momo_loa'],
        available: ['tingee', 'B1', 'B1', 'B2', 'momo_loa'],
        defaultKey: 'momo_loa',
      ),
      ['b2', 'momo_loa', 'tingee', 'b1'],
    );
  });

  test('nguồn vừa bật làm mặc định mà chưa có trong thứ tự → lên đầu', () {
    expect(
      PosTransferPriority.resolve(saved: ['b2', 'b1'], available: ['tingee', 'b1', 'b2'], defaultKey: 'tingee'),
      ['tingee', 'b2', 'b1'],
    );
  });

  test('mặc định khi chưa sắp xếp giữ đúng quy tắc cũ', () {
    String? key({bool tingee = false, bool prefer = false, bool momo = false, bool auto = false, String? bank}) =>
        PosTransferPriority.defaultKey(
          accounts: [_bank('b1', isDefault: true), _bank('b2')],
          tingeeAvailable: tingee,
          preferTingee: prefer,
          momoAvailable: momo,
          momoAutoConfirm: auto,
          preferredBankId: bank,
        );
    expect(key(), 'b1');
    expect(key(bank: 'b2'), 'b2');
    expect(key(tingee: true), 'b1');
    expect(key(tingee: true, prefer: true, momo: true, auto: true), 'tingee');
    expect(key(momo: true, auto: true), 'momo_loa');
    expect(key(momo: true), 'b1');
  });

  test('đổi STK nhận tiền: đứng trước các STK khác, Tingee / loa giữ chỗ', () {
    expect(PosTransferPriority.withBankFirst(['momo_loa', 'b1', 'b2'], 'B2'), ['momo_loa', 'b2', 'b1']);
    expect(PosTransferPriority.withBankFirst(['tingee'], 'b9'), ['tingee', 'b9']);
    expect(PosTransferPriority.withBankFirst([], 'b9'), isEmpty);
  });
}
