import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/image_source_picker.dart';
import 'package:zkteco_flutter_client/utils/pos_thermal_printer_settings.dart';
import 'package:zkteco_flutter_client/utils/pos_usb_labels.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_form_keyboard.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_touch_ui.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_web_ime_stub.dart' as ime;

/// Máy tính Windows màn cảm ứng: bàn phím ảo, cỡ nút, tên gọi máy in.
void main() {
  const ch = MethodChannel('com.sboxhrm/desktop');
  final calls = <String>[];
  setUp(() {
    calls.clear();
    TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger.setMockMethodCallHandler(ch, (c) async {
      calls.add('${c.method} ${c.arguments}');
      return true;
    });
  });
  tearDown(() {
    ime.posWindowsTouchOverride = null;
    posWebKeyboardInset.value = 0;
  });

  Future<void> keyboardFromWindows(WidgetTester t, double inset) => t.binding.defaultBinaryMessenger
      .handlePlatformMessage(ch.name, const StandardMethodCodec().encodeMethodCall(MethodCall('keyboardInset', inset)), (_) {});

  Widget app(FocusNode a, FocusNode b) => MaterialApp(
        home: PosTouchImeHost(
          child: PosKeyboardLift(
            child: Scaffold(
              resizeToAvoidBottomInset: false,
              body: Column(children: [
                TextField(key: const Key('ten'), focusNode: a),
                const Spacer(),
                TextField(key: const Key('tien'), focusNode: b, keyboardType: TextInputType.number),
              ]),
            ),
          ),
        ),
      );

  testWidgets('Chạm ô chữ: gọi bàn phím Windows; chuột thì không', (t) async {
    final a = FocusNode(), b = FocusNode();
    await t.pumpWidget(app(a, b));
    await t.tap(find.byKey(const Key('ten')), kind: PointerDeviceKind.mouse);
    await t.pump(const Duration(milliseconds: 500));
    expect(calls.where((c) => c.startsWith('showKeyboard')), isEmpty);

    await t.tap(find.byKey(const Key('ten')));
    await t.pump(const Duration(milliseconds: 500));
    expect(calls, contains('showKeyboard false'));
    calls.clear();
    await t.tap(find.byKey(const Key('tien')));
    await t.pump(const Duration(milliseconds: 500));
    expect(calls.where((c) => c.startsWith('showKeyboard')).toSet(), {'showKeyboard true'}, reason: 'ô số → bàn phím số');
    await t.pump(const Duration(seconds: 1));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('Bàn phím che ô ở đáy: đẩy app lên; thu bàn phím thì trả về', (t) async {
    final a = FocusNode(), b = FocusNode();
    await t.pumpWidget(app(a, b));
    final before = t.getBottomLeft(find.byKey(const Key('tien'))).dy;
    await t.tap(find.byKey(const Key('tien')));
    await t.pump();
    await keyboardFromWindows(t, 260);
    await t.pumpAndSettle(const Duration(milliseconds: 200));
    expect(before, greaterThan(600 - 260));
    expect(t.getBottomLeft(find.byKey(const Key('tien'))).dy, lessThanOrEqualTo(600 - 260));

    calls.clear();
    b.unfocus();
    await t.pump(const Duration(milliseconds: 300));
    expect(calls, contains('hideKeyboard null'), reason: 'hết ô nhập thì thu bàn phím');
    await keyboardFromWindows(t, 0);
    await t.pumpAndSettle(const Duration(milliseconds: 200));
    expect(t.getBottomLeft(find.byKey(const Key('tien'))).dy, before);
    await t.pump(const Duration(seconds: 1));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  test('Máy tính có màn cảm ứng dùng cỡ nút cho ngón tay', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    ime.posWindowsTouchOverride = false;
    expect(posIsTouchUi(), isFalse);
    ime.posWindowsTouchOverride = true;
    expect(posIsTouchUi(), isTrue);
    expect(canTakePhotoInApp, isFalse, reason: 'Windows không chụp ảnh trong app → mở chọn tệp');
  });

  test('Máy in trên Windows gồm cả USB lẫn LAN', () {
    expect(PosThermalConnectionType.usb.label, 'Máy in trên Windows');
    expect(PosThermalConnectionType.ordered.first, PosThermalConnectionType.usb);
    expect(PosThermalConnectionType.ordered.toSet(), PosThermalConnectionType.values.toSet());
    expect(PosThermalConnectionType.defaultForDevice, PosThermalConnectionType.usb);
    expect(PosUsbLabels.windowsPort('USB001'), 'USB');
    expect(PosUsbLabels.windowsPort('192.168.1.89'), 'mạng LAN 192.168.1.89');
    expect(PosUsbLabels.windowsPort('IP_192.168.1.89_1'), 'mạng LAN 192.168.1.89');
    expect(PosUsbLabels.windowsPort('WSD-4f1a'), 'máy in mạng');
    expect(PosUsbLabels.windowsPort('COM3:'), 'cổng COM3:');
    expect(PosUsbLabels.connectionName('win:XP-80C'), 'Máy in trên Windows');
    expect(PosUsbLabels.connectionName('XP-80C'), 'Máy in trên Windows');
    expect(PosUsbLabels.connectionName('1155:22339:SN1|/dev/bus/usb/001/002'), 'USB', reason: 'máy in cắm máy POS Android');
  }, skip: defaultTargetPlatform != TargetPlatform.windows && !const bool.fromEnvironment('dart.library.io'));
}
