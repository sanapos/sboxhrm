import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_settings_helper.dart';

/// Lưu thiết lập bán hàng: chỉ gửi phần màn này đổi, phần khác lấy bản mới nhất trên máy chủ — màn mở lâu không đè
/// thiết lập máy khác vừa lưu.
void main() {
  Map<String, dynamic> body({
    bool loyalty = false,
    bool resources = true,
    String? hourly,
    Map<String, dynamic>? extra,
  }) =>
      {
        'sellProfile': 'Restaurant',
        'loyaltyEnabled': loyalty,
        'enableResources': resources,
        'defaultHourlyProductId': hourly,
        'setDefaultHourlyProductId': true,
        'applyProfileDefaults': false,
        'extraJson': extra == null ? null : jsonEncode(extra),
      };

  test('trường không đổi lấy theo bản mới nhất, trường đổi theo màn này', () {
    final base = body();
    final edited = body(resources: false);
    final latest = body(loyalty: true); // máy khác vừa bật tích điểm
    final out = PosSellSettingsHelper.mergeSaveBody(base: base, edited: edited, latest: latest);
    expect(out['loyaltyEnabled'], true);
    expect(out['enableResources'], false);
  });

  test('SP tính giờ mặc định chỉ gửi khi màn này đổi', () {
    final same = PosSellSettingsHelper.mergeSaveBody(
        base: body(hourly: 'a'), edited: body(hourly: 'a'), latest: body(hourly: 'b'));
    expect(same.containsKey('defaultHourlyProductId'), false);
    expect(same.containsKey('setDefaultHourlyProductId'), false);

    final changed = PosSellSettingsHelper.mergeSaveBody(
        base: body(hourly: 'a'), edited: body(hourly: null), latest: body(hourly: 'b'));
    expect(changed['setDefaultHourlyProductId'], true);
    expect(changed['defaultHourlyProductId'], null);
  });

  test('ExtraJson gộp theo từng khóa gốc, kể cả xóa khóa', () {
    final merged = PosSellSettingsHelper.mergeExtraJson(
      base: jsonEncode({'sellTax': {'vatRate': 8}, 'fees': {'a': 1}}),
      edited: jsonEncode({'sellTax': {'vatRate': 10}}),
      latest: jsonEncode({'sellTax': {'vatRate': 8}, 'fees': {'a': 1}, 'customerDisplay': {'viewerCode': 'xyz1'}}),
    );
    final m = jsonDecode(merged!) as Map;
    expect(m['sellTax'], {'vatRate': 10});
    expect(m.containsKey('fees'), false);
    expect(m['customerDisplay'], {'viewerCode': 'xyz1'});
  });

  test('ExtraJson không đổi → giữ bản mới nhất; thứ tự khóa không tính là đổi', () {
    final latest = jsonEncode({'b': 2, 'a': 1, 'x': 3});
    expect(
      PosSellSettingsHelper.mergeExtraJson(
          base: jsonEncode({'a': 1, 'b': 2}), edited: jsonEncode({'b': 2, 'a': 1}), latest: latest),
      latest,
    );
  });

  test('không tải được bản mới nhất / JSON hỏng → gửi như cũ', () {
    final edited = body(resources: false, extra: {'a': 1});
    expect(PosSellSettingsHelper.mergeSaveBody(base: body(), edited: edited, latest: null)['enableResources'], false);
    expect(PosSellSettingsHelper.mergeExtraJson(base: 'x{', edited: '{"a":1}', latest: '{}'), '{"a":1}');
  });
}
