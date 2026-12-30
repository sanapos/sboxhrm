import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import 'package:zkteco_flutter_client/models/pos_store_printer.dart';
import 'package:zkteco_flutter_client/utils/pos_kitchen_fanout.dart';
import 'package:zkteco_flutter_client/utils/pos_print_alert.dart';
import 'package:zkteco_flutter_client/utils/pos_print_orchestrator.dart';
import 'package:zkteco_flutter_client/utils/pos_print_problem.dart';
import 'package:zkteco_flutter_client/utils/pos_printer_situation.dart';
import 'package:zkteco_flutter_client/utils/pos_thermal_printer_settings.dart';
import 'package:zkteco_flutter_client/widgets/notification_overlay.dart';

/// Khách báo 30/12: quán không có máy in nào mà bấm Báo bếp vẫn hiện cảnh báo tên máy in XP-80C, câu dài bị cắt.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime(2026, 12, 30, 19, 12);

  PosStorePrinter shared({DateTime? seen, String health = 'Offline', String type = 'Usb', String name = 'Máy in XP-80C'}) =>
      PosStorePrinter(
        id: 'P1',
        name: name,
        connectionType: type,
        requiresAgent: true,
        healthStatus: health,
        lastSeenAt: seen?.toUtc(),
        documentTypes: const ['KitchenSlip'],
      );

  PosPrintProblem kitchen(
    String? reason, {
    List<PosStorePrinter> printers = const [],
    String? id = 'P1',
    String? name = 'Máy in XP-80C',
    bool loaded = true,
    Set<String> here = const {},
    Set<PosSlipKind> ready = const {},
    Map<PosSlipKind, String> unshared = const {},
    PosSlipKind slip = PosSlipKind.kitchen,
  }) =>
      PosPrinterSituation(loaded: loaded, printers: printers, installedHere: here, ready: ready, unshared: unshared)
          .describe(slip: slip, reason: reason, printerId: id, printerName: name, now: now);

  test('tên quán đặt đã có chữ «Máy in» thì không ghép thành «Máy Máy in …»', () {
    expect(posPrinterShortName('Máy in XP-80C'), 'XP-80C');
    expect(posPrinterShortName('Máy bếp'), 'bếp');
    expect(posPrinterShortName('[Nội bộ] Bếp nóng'), 'Bếp nóng');
    expect(posPrinterShortName('MÁY IN Sunmi (máy khác)'), 'Sunmi (máy khác)');
    expect(posPrinterShortName('Bếp'), 'Bếp');
    expect(posPrinterShortName('Máyxay'), 'Máyxay');
    expect(posPrinterShortName('Máy in Bếp, Máy in Bar'), 'Bếp, Bar');
    expect(posPrinterShortName('  '), 'chưa đặt tên');
    expect(posPrinterShortName('Máy in'), 'chưa đặt tên');
  });

  test('máy in cắm ở thiết bị khác đang tắt: nói máy nào, ở đâu, kết nối lần cuối lúc nào', () {
    // Câu bản cũ đã lưu cùng phiếu cũng phải ra câu mới.
    for (final saved in [
      'Không thiết bị nào nhận máy Máy in XP-80C — bật «Chia sẻ máy in» ở thiết bị cắm máy, hoặc bấm «Máy khác»',
      posPrinterOffMessage('XP-80C'),
      'Vẫn chưa in sau khi in lại (Máy in XP-80C)',
      'Quá 5 phút chưa có máy nào nhận in phiếu này',
    ]) {
      final p = kitchen(saved, printers: [shared(seen: DateTime(2026, 12, 27, 14, 5))]);
      expect(p.kind, PosPrintProblemKind.otherDeviceOff, reason: saved);
      expect(p.title, 'Máy in XP-80C đang tắt hoặc mất mạng');
      expect(p.detail,
          'Máy in này cắm ở thiết bị khác của quán, kết nối lần cuối 27/12 lúc 14:05. Mở SBOX trên thiết bị đó rồi bấm In lại.');
      expect(p.brief, 'Máy in XP-80C cắm ở thiết bị khác của quán đang tắt hoặc mất mạng.');
      expect(p.printerId, 'P1');
    }
    expect(kitchen(null, printers: [shared(seen: DateTime(2026, 12, 30, 9, 4))]).detail, contains('kết nối lần cuối lúc 09:04 hôm nay.'));
    expect(kitchen(null, printers: [shared(seen: DateTime(2025, 11, 2, 8, 0))]).detail, contains('kết nối lần cuối 02/11/2025 lúc 08:00.'));
    // Máy in mạng không cắm vào thiết bị nào.
    final lan = kitchen(null, printers: [shared(seen: DateTime(2026, 12, 27, 14, 5), type: 'Lan')]);
    expect(lan.detail, startsWith('Máy in này in qua thiết bị khác của quán, '));
    expect(lan.brief, 'Máy in XP-80C in qua thiết bị khác của quán đang tắt hoặc mất mạng.');
    // Chưa thiết bị nào nhận in cho máy in này: không bịa giờ kết nối.
    final never = kitchen(null, printers: [shared()]);
    expect(never.detail, isNot(contains('lần cuối')));
    expect(never.detail, contains('«Chia sẻ máy in của thiết bị này»'));
  });

  test('thiết bị cắm máy in đã mở lại: không còn nói «đang tắt»', () {
    final alive = DateTime(2026, 12, 30, 19, 10);
    final back = kitchen(posPrinterOffMessage('XP-80C'), printers: [shared(seen: alive, health: 'Online')]);
    expect(back.kind, PosPrintProblemKind.backOnline);
    expect(back.title, 'Máy in XP-80C đã kết nối lại');
    final slow = kitchen('Máy in chưa in phiếu này (Máy in XP-80C) — chọn máy khác hoặc in lại',
        printers: [shared(seen: alive, health: 'Online')]);
    expect(slow.title, 'Máy in XP-80C chưa in phiếu');
    final fault = kitchen(null, printers: [shared(seen: alive)]);
    expect(fault.title, 'Máy in XP-80C đang báo lỗi');
    final said = kitchen('Máy in XP-80C hết giấy', printers: [shared(seen: alive, health: 'Error')]);
    expect(said.title, 'Máy in XP-80C chưa in được');
    expect(said.detail, 'Máy in XP-80C hết giấy.');
  });

  test('quán không có máy in nào: nói đúng vậy, kể cả phiếu cũ còn mang tên máy in đã xóa', () {
    for (final saved in [
      'Chưa có máy in nhận Phiếu chế biến — gán vai trò ở Thiết lập SBOX › Máy in',
      kitchenNoPrinterMessage,
      'Gửi lệnh in thất bại — kiểm tra máy in / giấy',
      null,
    ]) {
      final p = kitchen(saved, id: '', name: 'Máy bếp mặc định');
      expect(p.kind, PosPrintProblemKind.noPrinter, reason: '$saved');
      expect(p.title, 'Quán chưa có máy in bếp');
      expect(p.brief, 'Quán chưa có máy in bếp nên không in phiếu giấy.');
      expect(p.canRetry, isFalse);
    }
    final gone = kitchen('Không thiết bị nào nhận máy Máy in XP-80C — bật «Chia sẻ máy in» ở thiết bị cắm máy, hoặc bấm «Máy khác»');
    expect(gone.title, 'Máy in XP-80C không còn trong quán');
    expect(gone.canRetry, isFalse);
    // Máy in của phiếu bị xóa nhưng quán còn máy in bếp khác.
    final other = kitchen(null, ready: {PosSlipKind.kitchen});
    expect(other.kind, PosPrintProblemKind.printerRemoved);
    expect(other.canRetry, isTrue);
  });

  test('chưa tải được danh sách máy in thì không kết luận «quán chưa có máy in»', () {
    expect(kitchen(null, id: '', name: '', loaded: false).title, 'Phiếu chưa in được');
    expect(kitchen(null, loaded: false).title, 'Máy in XP-80C chưa in được');
    expect(kitchen(posPrinterOffMessage('XP-80C'), loaded: false).kind, PosPrintProblemKind.otherDeviceOff);
    expect(kitchen(printNoNetworkMessage).title, 'Phiếu chưa gửi được vì mất mạng');
  });

  test('quán vừa cài máy in bếp: phiếu cũ chuyển sang «đã có máy in»', () {
    final p = kitchen(kitchenNoPrinterMessage, id: '', name: '', ready: {PosSlipKind.kitchen});
    expect(p.kind, PosPrintProblemKind.printerReady);
    expect(p.canRetry, isTrue);
    expect(kitchen(kitchenDishUnassignedMessage, id: '', name: '').kind, PosPrintProblemKind.dishUnassigned);
    expect(kitchen(kitchenDishUnassignedMessage, id: '', name: '', ready: {PosSlipKind.kitchen}).kind, PosPrintProblemKind.printerReady);
  });

  test('máy in cắm ở thiết bị khác chưa chia sẻ: nói tên máy in và công tắc cần bật', () {
    const own = PosStorePrinter(id: 'P1', name: 'Máy in XP-80C', connectionType: 'Usb', isDeviceLocal: true, ownerDeviceId: 'KHAC');
    for (final p in [
      kitchen(kitchenUnreachablePrinterMessage('Máy in XP-80C'), printers: [own]),
      kitchen(kitchenNoSharedPrinterMessage, id: '', name: '', unshared: {PosSlipKind.kitchen: 'Máy in XP-80C'}),
    ]) {
      expect(p.kind, PosPrintProblemKind.notShared);
      expect(p.title, 'Máy in XP-80C chưa được chia sẻ');
      expect(p.detail, contains('«Dùng cho máy khác»'));
    }
    // Máy in đó đã bị xóa.
    expect(kitchen(kitchenNoSharedPrinterMessage, id: '', name: '').title, 'Quán chưa có máy in bếp');
  });

  test('máy in cài trên chính máy này: nói địa chỉ và cách kiểm tra, không bảo mở thiết bị khác', () {
    const bar = PosStorePrinter(
        id: 'P1', name: 'Bếp nóng', connectionType: 'Lan', lanHost: '192.168.1.89', isDeviceLocal: true, ownerDeviceId: 'TOI');
    final lan = kitchen(
      PosPrintOrchestrator.localPrinterUnreachableReason(
          printerName: 'Bếp nóng', connectionType: PosThermalConnectionType.lan, lanHost: '192.168.1.89'),
      printers: [bar],
      here: {'p1'},
    );
    expect(lan.title, 'Không kết nối được máy in Bếp nóng (192.168.1.89:9100)');
    expect(lan.detail, 'Kiểm tra máy in đã bật, cùng mạng với máy bán hàng rồi bấm In lại.');
    final usb = kitchen(
      PosPrintOrchestrator.localPrinterUnreachableReason(printerName: 'Bếp nóng', connectionType: PosThermalConnectionType.usb),
      printers: [bar],
      here: {'p1'},
    );
    expect(usb.detail, 'Kiểm tra máy in đã bật, dây cắm hoặc Bluetooth còn nối rồi bấm In lại.');
    final vague = kitchen('Gửi lệnh in thất bại — Bếp nóng', printers: [bar], here: {'p1'});
    expect(vague.kind, PosPrintProblemKind.notConnected);
    expect('${vague.title} ${vague.detail}', isNot(contains('thiết bị khác')));
  });

  test('phiếu có thể đã ra giấy: nhắc kiểm tra trước, đứng trên mọi lý do khác', () {
    final p = kitchen(PosPrintOrchestrator.maybePrintedMessage, printers: [shared(seen: DateTime(2026, 12, 27))]);
    expect(p.kind, PosPrintProblemKind.maybePrinted);
    expect(p.detail, contains('hỏi bếp trước khi bấm In lại'));
    expect(kitchen(PosPrintOrchestrator.maybePrintedMessage, slip: PosSlipKind.invoice).detail, isNot(contains('bếp')));
  });

  test('hóa đơn, tem không lưu máy in: lấy tên máy in từ câu lý do', () {
    final off = kitchen(posPrinterOffMessage('XP-80C'),
        id: '', name: '', slip: PosSlipKind.invoice, printers: [shared(seen: DateTime(2026, 12, 27, 14, 5))]);
    expect(off.title, 'Máy in XP-80C đang tắt hoặc mất mạng');
    expect(off.detail, contains('27/12 lúc 14:05'));
    expect(kitchen('Chưa có máy in tem', id: '', name: '', slip: PosSlipKind.cupLabel).title, 'Phiếu chưa in được');
    expect(kitchen(null, id: '', name: '', slip: PosSlipKind.cupLabel).title, 'Quán chưa có máy in tem');
    expect(kitchen(null, id: '', name: '', slip: PosSlipKind.invoice).title, 'Quán chưa có máy in hóa đơn');
  });

  test('phiếu cùng lý do chung một nhóm; câu thông báo gộp tên các máy in', () {
    final seen = DateTime(2026, 12, 27, 14, 5);
    final a = kitchen(posPrinterOffMessage('XP-80C'), printers: [shared(seen: seen)]);
    final b = kitchen('Quá 5 phút chưa có máy nào nhận in phiếu này', printers: [shared(seen: seen)], name: '');
    expect(a.groupKey, b.groupKey);
    final bar = kitchen(null, printers: [shared(seen: seen, name: 'Máy in Bar')]);
    expect(posPrintProblemsBrief([a, b]), a.brief);
    expect(posPrintProblemsBrief([a, bar]), 'Máy in XP-80C, Bar cắm ở thiết bị khác của quán đang tắt hoặc mất mạng.');
    expect(posPrintProblemsBrief(const []), '');
  });

  test('phiếu kho: phân biệt chưa có máy in với hàng chưa gán máy in, câu bản cũ cũng ra câu mới', () {
    PosPrintProblem stock(String reason, {Set<PosSlipKind> ready = const {}}) =>
        kitchen(reason, id: null, name: 'Xuất kho', slip: PosSlipKind.warehouse, ready: ready);
    for (final saved in [
      warehouseNoPrinterMessage,
      'Chưa có máy in vai trò «Báo xuất kho». Vào Thiết lập SBOX › Máy in, sửa máy nhiệt rồi bật Báo xuất kho.',
    ]) {
      final p = stock(saved);
      expect(p.title, 'Quán chưa có máy in phiếu kho', reason: saved);
      expect(p.canRetry, isFalse);
      expect(stock(saved, ready: {PosSlipKind.warehouse}).title, 'Quán đã có máy in phiếu kho');
    }
    for (final saved in [
      warehouseUnassignedMessage,
      'Chưa gán máy in cho sản phẩm',
      'Nhiều máy xuất kho — gán món cho đúng máy, không in hết lên máy đầu.',
    ]) {
      final p = stock(saved, ready: {PosSlipKind.warehouse});
      expect(p.title, 'Hàng chưa gán máy in kho', reason: saved);
      expect(p.canRetry, isTrue);
    }
    // Câu bản cũ có chữ «Print Agent»: bỏ câu đó, nói theo tình trạng máy in lúc này.
    final off = kitchen('Không in được trên Máy in XP-80C. Kiểm tra Print Agent hoặc kết nối máy in.',
        printers: [shared(seen: DateTime(2026, 12, 27, 14, 5))], slip: PosSlipKind.warehouse);
    expect(off.kind, PosPrintProblemKind.otherDeviceOff);
    expect(off.detail, isNot(contains('Agent')));
  });

  test('lý do do máy chủ, thiết bị in hộ gửi về: bỏ chữ kỹ thuật, nói việc cần làm', () {
    const cu = {
      'Máy in «[Nội bộ] XP-80C» không có máy bán hàng nào nhận lệnh in (Print Agent) — bỏ vai trò Hóa đơn của máy này hoặc bật Print Agent trên máy nối máy in.':
          'Chưa có thiết bị nào nhận in cho máy in XP-80C. Trên thiết bị nối với máy in, mở Thiết lập SBOX › Máy in và bật «Chia sẻ máy in của thiết bị này».',
      'Máy in «Bếp» chưa gắn SBOX Print Agent — mở Print Agent trên máy tính nối máy in và thêm máy này.':
          'Máy in Bếp chưa có trong SBOX Print Agent. Mở SBOX Print Agent trên máy tính nối máy in rồi thêm máy in này.',
      'Job SaleOrderJson cần máy Sunmi làm Agent': 'Phiếu này chỉ in được ở máy Sunmi có sẵn máy in. Chọn máy in khác rồi in lại.',
      'KitchenSlipJson lỗi: FormatException: Unexpected end of input':
          'Thiết bị cắm máy in không đọc được phiếu này. Cập nhật SBOX trên thiết bị đó rồi in lại.',
      'Máy tem TSPL nhận lệnh ESC/POS — cập nhật app gửi tem (TSPL)':
          'Thiết bị cắm máy in không đọc được phiếu này. Cập nhật SBOX trên thiết bị đó rồi in lại.',
      'Agent lỗi khi in — thử lại hoặc chọn máy khác (SocketException: errno 111)':
          'Thiết bị cắm máy in gặp lỗi khi in. Kiểm tra máy in rồi in lại.',
      'Đã claim 5+ lần — hủy để tránh in trùng': 'Đã thử nhiều lần mà phiếu chưa in. Kiểm tra máy in rồi in lại.',
    };
    cu.forEach((raw, plain) {
      expect(posPlainPrintReason(raw), plain);
      final said = kitchen(raw, id: null, name: 'Máy in XP-80C', loaded: false);
      for (final text in [said.title, said.detail, said.brief]) {
        expect(text, isNot(matches(RegExp(r'\bAgent lỗi|Json|TSPL|errno|claim|cloud'))), reason: raw);
      }
    });
    // Tên máy in, tên phần mềm có chữ Agent không phải câu kỹ thuật.
    for (final ok in [
      'Máy in Agent cắm ở thiết bị khác của quán đang tắt hoặc mất mạng.',
      'Máy in «Agent bếp» của lệnh này đã bị xóa khỏi quán.',
      'Tải SBOX Print Agent bản mới rồi in lại.',
    ]) {
      expect(posPlainPrintReason(ok), ok);
    }
    // Câu đã rõ thì giữ nguyên.
    expect(posPlainPrintReason('Máy in A5 chỉ in chứng từ khổ trang — phiếu nhiệt hãy gán cho máy in nhiệt'),
        'Máy in A5 chỉ in chứng từ khổ trang — phiếu nhiệt hãy gán cho máy in nhiệt');
    expect(posPlainPrintReason('  '), '');
  });

  test('mọi câu báo chưa in đều có bản dịch, câu ghép tên máy in và giờ kết nối cũng vậy', () async {
    addTearDown(() => trUseLanguage('vi'));
    final alive = DateTime(2026, 12, 30, 19, 10);
    const own = PosStorePrinter(id: 'P1', name: 'XP-80C', connectionType: 'Usb', isDeviceLocal: true, ownerDeviceId: 'KHAC');
    final cases = <PosPrintProblem>[
      for (final type in ['Usb', 'Lan'])
        for (final seen in [DateTime(2026, 12, 30, 9, 4), DateTime(2026, 12, 27, 14, 5), DateTime(2025, 11, 2, 8, 0), null])
          kitchen(null, printers: [shared(seen: seen, type: type)]),
      kitchen(null, printers: [shared(seen: alive)]),
      kitchen(posPrinterOffMessage('XP-80C'), printers: [shared(seen: alive, health: 'Online')]),
      kitchen(null, printers: [shared(seen: alive, health: 'Online')]),
      kitchen(null, printers: [own]),
      kitchen(null, printers: [own], here: {'p1'}),
      kitchen(printNoNetworkMessage),
      kitchen(kitchenDishUnassignedMessage, id: '', name: ''),
      kitchen(null, id: '', name: '', loaded: false),
      kitchen(null, loaded: false),
      kitchen(posPrinterOffMessage('XP-80C'), loaded: false),
      for (final slip in PosSlipKind.values) ...[
        kitchen(null, id: '', name: '', slip: slip),
        kitchen(kitchenNoPrinterMessage, id: '', name: '', slip: slip, ready: PosSlipKind.values.toSet()),
        kitchen(null, slip: slip),
        kitchen(null, slip: slip, ready: PosSlipKind.values.toSet()),
        kitchen(PosPrintOrchestrator.maybePrintedMessage, slip: slip),
      ],
      kitchen(warehouseUnassignedMessage, id: null, slip: PosSlipKind.warehouse),
      for (final type in [PosThermalConnectionType.lan, PosThermalConnectionType.usb])
        kitchen(PosPrintOrchestrator.localPrinterUnreachableReason(printerName: 'XP-80C', connectionType: type, lanHost: '192.168.1.89'),
            id: '', name: ''),
    ];
    final vietnamese = RegExp(r'[ăâêôơưáàảãạắằẳẵặấầẩẫậéèẻẽẹếềểễệíìỉĩịóòỏõọốồổỗộớờởỡợúùủũụứừửữựýỳỷỹỵđ]', caseSensitive: false);
    for (final lang in const ['en', 'ko', 'ja', 'zh']) {
      await trUseLanguage(lang);
      final left = <String>{
        for (final p in cases)
          for (final text in [p.title, p.detail, p.brief])
            if (tr(text).contains(vietnamese)) '$lang: $text → ${tr(text)}',
        for (final slip in PosSlipKind.values)
          for (final p in [cases.first, kitchen(PosPrintOrchestrator.maybePrintedMessage)])
            for (final partly in [false, true])
              for (final sent in ['', tr('Đã báo bếp 3 món')])
                for (final count in [1, 3])
                  if (posUnprintedTitle(sent, [PosUnprinted(slip: slip, problems: [p], count: count, total: 3, partly: partly)])
                      case final title when title.contains(vietnamese))
                    '$lang: $title',
      };
      expect(left, isEmpty);
      expect(tr(cases[1].detail), contains('14:05'), reason: lang);
      expect(tr(cases[1].title), contains('XP-80C'), reason: lang);
    }
  });

  group('một lần bấm, nhiều thứ chưa in: gộp vào một thẻ', () {
    PosUnprinted item(PosSlipKind slip, PosPrintProblem p, {int count = 3, int total = 3, bool partly = false}) =>
        PosUnprinted(slip: slip, problems: [p], count: count, total: total, partly: partly);
    final off = kitchen(null, printers: [shared(seen: DateTime(2026, 12, 27))]);
    final maybe = kitchen('Phiếu có thể đã ra giấy');
    final noTem = kitchen('Quán chưa có máy in tem', id: null, name: null, slip: PosSlipKind.cupLabel);

    test('tiêu đề nói việc đã xong trước, rồi mới tới giấy chưa ra', () {
      const sent = 'Đã báo bếp 3 món';
      expect(posUnprintedTitle(sent, [item(PosSlipKind.kitchen, off)]), '$sent, chưa in phiếu giấy');
      expect(posUnprintedTitle(sent, [item(PosSlipKind.kitchen, off, count: 1)]), '$sent, 1 món chưa in phiếu giấy');
      expect(posUnprintedTitle(sent, [item(PosSlipKind.kitchen, maybe)]), '$sent, phiếu giấy có thể đã in');
      expect(posUnprintedTitle(sent, [item(PosSlipKind.kitchen, off), item(PosSlipKind.cupLabel, noTem)]),
          '$sent, chưa in phiếu giấy, chưa in tem ly');
      expect(posUnprintedTitle('', [item(PosSlipKind.invoice, off)]), 'Hóa đơn chưa in');
      expect(posUnprintedTitle('', [item(PosSlipKind.invoice, off, partly: true)]), 'Hóa đơn chưa in đủ');
      expect(posUnprintedTitle('', [item(PosSlipKind.warehouse, off, partly: true)]), 'Phiếu kho chưa in đủ');
      expect([for (final slip in PosSlipKind.values) posUnprintedTitle('', [item(slip, maybe)])], [
        'Phiếu bếp có thể đã in',
        'Phiếu hủy bếp có thể đã in',
        'Tem ly có thể đã in',
        'Hóa đơn có thể đã in',
        'Phiếu kho có thể đã in',
      ]);
      expect(posUnprintedTitle('', [item(PosSlipKind.invoice, off), item(PosSlipKind.kitchen, off)]), 'Chưa in: hóa đơn, phiếu bếp');
    });

    test('lỗi tới sau thay thẻ cũ bằng thẻ nói đủ các lỗi', () {
      final m = NotificationOverlayManager()..clear();
      final alert = PosPrintAlert(place: 'Bàn 4', onOpen: () {});
      alert.add(item(PosSlipKind.kitchen, off));
      expect(m.notifications.single.title, 'Phiếu bếp chưa in');
      expect(m.notifications.single.message, 'Bàn 4. ${off.brief}');
      expect(m.notifications.single.actionLabel, 'Xem phiếu');
      alert.add(item(PosSlipKind.cupLabel, noTem), kept: false);
      expect(m.notifications.single.title, 'Chưa in: phiếu bếp, tem ly');
      expect(m.notifications.single.message, 'Bàn 4. ${off.brief} ${noTem.brief}');
      m.clear();
    });

    test('màn bán đã đóng thì thẻ không mời mở hộp phiếu', () {
      final m = NotificationOverlayManager()..clear();
      PosPrintAlert(onOpen: () {}, canOpen: () => false).add(item(PosSlipKind.kitchen, off));
      expect(m.notifications.single.actionLabel, isNull);
      expect(m.notifications.single.onTap, isNull);
      m.clear();
    });
  });
}
