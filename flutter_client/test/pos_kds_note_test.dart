import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/pos_kds_note.dart';

/// Khách đổi ghi chú / topping sau khi đã báo bếp: máy chủ ghép phần đổi với cách làm đầy đủ bằng vạch «---»,
/// màn bếp không được để lộ vạch đó và loa không được đọc topping hai lần.
void main() {
  const doi = 'Bổ sung:\n+ Thạch\nít ngọt\n---\n+ Trân châu\n+ Thạch\nít ngọt';

  test('thẻ món: phần đổi một dòng, rồi cách làm đầy đủ, không còn vạch «---»', () {
    expect(kdsNoteText(doi), 'Bổ sung: + Thạch · ít ngọt\n+ Trân châu\n+ Thạch\nít ngọt');
    expect(kdsNoteText('Bổ sung:\n- Bỏ Thạch'), 'Bổ sung: - Bỏ Thạch');
    expect(kdsNoteText('+ Trân châu\nít đá'), '+ Trân châu\nít đá');
    expect(kdsNoteText(null), '');
    // Khách gõ «---» trong ghi chú thường thì để nguyên.
    expect(kdsNoteText('a\n---\nb'), 'a\n---\nb');
  });

  test('combo đã liệt kê món con: bỏ dòng món con trong cách làm, giữ «- Bỏ …» của phần đổi', () {
    expect(kdsNoteText('Bổ sung:\n- Bỏ Thạch\n---\n- 1 Trà sữa\n- 1 Bánh\nít đá', hideParts: true), 'Bổ sung: - Bỏ Thạch\nít đá');
    expect(kdsNoteText('- 1 Trà sữa\n- 1 Bánh', hideParts: true), '');
  });

  test('loa chỉ cần phần đổi', () {
    expect(kdsSplitNote(doi), (change: '+ Thạch\nít ngọt', full: '+ Trân châu\n+ Thạch\nít ngọt'));
    expect(kdsSplitNote('ít đá'), (change: '', full: 'ít đá'));
  });
}
