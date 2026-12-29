import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import 'package:zkteco_flutter_client/screens/pos/pos_kds_screen.dart';

import 'guide_shots/guide_shot_kit.dart';
import 'guide_shots/pos_guide_common.dart';

/// Nút lọc «Trễ» trên màn bếp là món làm chậm. Trước đây nó dùng chung bản dịch «đi trễ» của nhân sự (지각 / 遅刻 / 迟到).
void main() {
  setUpAll(() {
    for (final ch in ['flutter_tts', 'wakelock_plus', 'dev.fluttercommunity.plus/wakelock_plus']) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(ch), (_) async => null);
    }
  });
  tearDown(() => trUseLanguage('vi'));

  final sent = DateTime.now().toUtc().subtract(const Duration(minutes: 45)).toIso8601String();
  final api = posGuideApi((req) => !req.url.path.endsWith('/api/pos/kds/tickets')
      ? null
      : {
          'tickets': [
            {
              'orderId': 'o1', 'orderNo': 'HD000231', 'tableName': 'Bàn 3', 'areaName': 'Tầng 1', 'sentAt': sent, 'status': 'queued',
              'items': [
                {'id': 'i1', 'productId': 'p1', 'productName': 'Phở bò', 'qty': 1, 'sentQty': 1, 'status': 'queued', 'sentAt': sent},
              ],
            },
          ],
        });

  for (final (lang, late, staff) in const [('vi', 'Trễ', 'Đi trễ'), ('ko', '지연', '지각'), ('ja', '遅延', '遅刻'), ('zh', '超时', '迟到')]) {
    testWidgets('Màn bếp tiếng $lang: nút lọc món làm chậm ghi «$late»', (t) async {
      final code = ValueNotifier('vi');
      await guideShot(
        t,
        name: 'pos-kds-late-$lang',
        screen: ValueListenableBuilder(
          valueListenable: code,
          builder: (_, v, __) => withPosPackage(PosKdsScreen(key: ValueKey(v))),
        ),
        api: api,
        crumbs: const ['KDS'],
        size: desktopSize,
        marks: const [],
        act: (t) async {
          // Khung ảnh luôn mở bằng tiếng Việt: đổi ngôn ngữ rồi chờ màn bếp tải lại.
          await t.runAsync(() => trUseLanguage(lang));
          code.value = lang;
          for (var i = 0; i < 12; i++) {
            await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
            await t.pump(const Duration(milliseconds: 100));
          }
          expect(find.textContaining(late), findsWidgets);
          expect(find.textContaining(staff), findsNothing);
        },
      );
    });
  }
}
