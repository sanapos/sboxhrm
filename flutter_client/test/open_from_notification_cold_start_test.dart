import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/config/sbox_app_variant.dart';
import 'package:zkteco_flutter_client/features/boss/boss_shell.dart';
import 'package:zkteco_flutter_client/l10n/app_localizations.dart';
import 'package:zkteco_flutter_client/models/user.dart';
import 'package:zkteco_flutter_client/providers/auth_provider.dart';
import 'package:zkteco_flutter_client/providers/permission_provider.dart';
import 'package:zkteco_flutter_client/providers/theme_provider.dart';
import 'package:zkteco_flutter_client/screens/business_trip_case_detail_screen.dart';
import 'package:zkteco_flutter_client/screens/business_trip_expense_screen.dart';
import 'package:zkteco_flutter_client/screens/comm/comm_post.dart';
import 'package:zkteco_flutter_client/screens/main_layout.dart';
import 'package:zkteco_flutter_client/screens/main_layout_hrm_nav.dart';
import 'package:zkteco_flutter_client/screens/main_layout_nav_hook.dart';
import 'package:zkteco_flutter_client/screens/shift_hub/my_schedule_view.dart';
import 'package:zkteco_flutter_client/screens/shift_hub/shift_hub_ui.dart';
import 'package:zkteco_flutter_client/screens/staff/staff_entries.dart';
import 'package:zkteco_flutter_client/screens/staff/staff_nav.dart';
import 'package:zkteco_flutter_client/screens/staff/staff_shell.dart';
import 'package:zkteco_flutter_client/screens/work/work_task_detail.dart';
import 'package:zkteco_flutter_client/services/pos_offline_service.dart';
import 'package:zkteco_flutter_client/services/signalr_service.dart';
import 'package:zkteco_flutter_client/utils/notification_navigation.dart';
import 'package:zkteco_flutter_client/utils/pending_notification_launch.dart';
import 'package:zkteco_flutter_client/utils/pos_usb_printer.dart';
import 'package:zkteco_flutter_client/widgets/deferred_screen.dart';

import 'guide_shots/guide_shot_kit.dart' show loadGuideFonts;

/// Mở app bằng cách bấm thông báo / liên kết: khung app dựng xong trước khi quyền tải về. Trước đây app kiểm quyền ngay lúc
/// đó nên báo nhầm «không có quyền» và bỏ luôn màn cần mở; hoặc mở rồi lại bị màn lần trước / màn Bán hàng đè lên.
///
/// Bản SBOX POS chạy riêng: flutter test --dart-define=SBOX_POS_STANDALONE=true test/open_from_notification_cold_start_test.dart
http.Response _json(Object? data) => http.Response(jsonEncode({'isSuccess': true, 'data': data}), 200,
    headers: {'content-type': 'application/json; charset=utf-8'});

class _Phien {
  _Phien(this.t, this.api, this.coQuyen);
  final WidgetTester t;
  final MockClient api;
  final Completer<void> coQuyen;
  late final VoidCallback _traLai;

  static const _modules = [
    'Leave', 'WorkSchedule', 'Payroll', 'Communication', 'PosSell', 'PosSaleOrders', 'PosProducts', 'Employee', //
    'Task', 'BusinessTripExpense', 'Payslip', 'ShiftSwap',
  ];

  /// Tuần (thứ Hai) mà màn lịch xin máy chủ: «my 2026-12-28» là Lịch của tôi, «board …» là Bảng xếp ca.
  static final lich = <String>[];

  /// Lệnh lấy một việc, một bài, một hồ sơ công tác.
  static final _chiTiet = RegExp(r'/(Tasks|posts|BusinessTripCases)/(x|ct)\d$');

  /// Chỉ hiện ở chế độ gỡ lỗi / môi trường test, có sẵn từ trước: khung chính báo quyền của chủ ngay lúc dựng, thanh bên thu
  /// hẹp thiếu 4 điểm ảnh, máy quét của Sunmi không có trong test. Lỗi khác vẫn làm hỏng test.
  static final _boQua = RegExp('overflowed by|called during build|MissingPluginException');

  static Future<_Phien> mo(WidgetTester t, Widget khung, String role,
      {List<String> xem = _modules, Map<String, Object> nho = const {}, Size co = const Size(1280, 800)}) async {
    final coQuyen = Completer<void>();
    lich.clear();
    final api = MockClient((req) async {
      if (req.url.queryParameters['from'] case final tuan? when req.url.path.contains('shift-hub')) {
        lich.add('${req.url.pathSegments.last} $tuan');
      }
      if (req.url.path.contains('shift-hub')) return _json(const {});
      if (_chiTiet.hasMatch(req.url.path)) return _json({'id': req.url.pathSegments.last, 'title': 'Kiểm kho', 'status': 'Pending'});
      if (!req.url.path.endsWith('/my-permissions')) return _json(const []);
      await coQuyen.future;
      return _json([
        for (final m in xem)
          {'module': m, 'canView': true, 'canCreate': true, 'canEdit': true, 'canDelete': false, 'canExport': true, 'canApprove': true},
      ]);
    });
    SharedPreferences.setMockInitialValues(nho);
    await t.binding.setSurfaceSize(co);
    t.view.physicalSize = co;
    t.view.devicePixelRatio = 1;
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
      NavigationNotifier.resetForNewSession();
      PendingNotificationLaunch.clear();
    });
    final auth = AuthProvider()
      ..debugSetUser(User(
          id: 'u1', employeeId: 'e1', email: 'a@quan.vn', fullName: 'Nguyễn Văn An', role: role, storeId: 's1', allowedModules: _modules));
    final p = _Phien(t, api, coQuyen);
    final cu = FlutterError.onError;
    FlutterError.onError = (e) => _boQua.hasMatch('${e.exception}') ? null : cu?.call(e);
    p._traLai = () => FlutterError.onError = cu;
    await http.runWithClient(
        () => t.pumpWidget(MultiProvider(
              providers: [
                ChangeNotifierProvider<AuthProvider>.value(value: auth),
                ChangeNotifierProvider(create: (_) => PermissionProvider()),
              ],
              child: MaterialApp(
                theme: ThemeProvider().lightTheme,
                localizationsDelegates: const [
                  AppLocalizations.delegate,
                  GlobalMaterialLocalizations.delegate,
                  GlobalWidgetsLocalizations.delegate,
                  GlobalCupertinoLocalizations.delegate,
                ],
                supportedLocales: const [Locale('vi')],
                locale: const Locale('vi'),
                home: khung,
              ),
            )),
        () => api);
    await p.cho();
    return p;
  }

  Future<void> cho([int khungHinh = 8]) => http.runWithClient(() async {
        for (var i = 0; i < khungHinh; i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
          await t.pump(const Duration(milliseconds: 100));
        }
      }, () => api);

  /// Chờ tới khi màn hiện ra (tối đa 6 giây).
  Future<void> choThay(Finder f) async {
    for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
      await cho(1);
    }
    expect(f, findsOneWidget);
  }

  Future<void> quyenVe() async {
    coQuyen.complete();
    await cho();
  }

  Future<void> dong() async {
    await t.pumpWidget(const SizedBox.shrink());
    await http.runWithClient(SignalRService().disconnect, () => api); // dịch vụ dùng chung: dừng vòng nối lại
    await t.pump(const Duration(minutes: 1));
    _traLai();
  }

  String? get man => NavigationNotifier.currentModuleCode.value;
}

class _KhongNguCanh extends Fake implements BuildContext {}

final _baoSai = find.textContaining(RegExp('không có quyền|chưa được cấp quyền'));

void main() {
  final laPos = SboxAppVariant.standalonePos;

  setUpAll(() async {
    await loadGuideFonts();
    hrmNavItemsHook = hrmNavItems;
    // Bộ hẹn giờ của đơn offline sống suốt app: tạo trước, ngoài đồng hồ giả của từng test.
    SharedPreferences.setMockInitialValues({});
    await PosOfflineService.instance.init('s1');
    // Chạy trên máy Windows, vòng dò máy in cắm thêm cũng vậy: nghe trước ở đây thì nhịp 5 giây không rơi vào đồng hồ giả.
    PosUsbPrinter.deviceEvents.listen((_) {});
    // Bản tin nằm trong gói nạp trễ, khung chính và app Nhân Viên cùng nạp: nạp ngoài đồng hồ giả, không thì test sau chờ mãi.
    await (StaffEntries.news.builder(_KhongNguCanh()) as DeferredScreen).load!();
    // Màn nhân sự của khung chính cũng nạp trễ; trên máy `runSbox` nạp hết lúc khởi động.
    await hrmScreensLib.ensure();
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('dexterous.com/flutter/local_notifications'), (c) async => c.method == 'initialize' ? true : null);
  });

  group('Khung chính', () {
    testWidgets('quản lý bấm thông báo lúc app tắt: chờ quyền rồi mở đúng màn, không báo thiếu quyền', (t) async {
      PendingNotificationLaunch.store(relatedEntityType: 'Communication', highlightEntityId: 'p1');
      final p = await _Phien.mo(t, const MainLayout(), 'Manager');
      expect(_baoSai, findsNothing, reason: 'quyền chưa tải xong thì chưa biết có quyền hay không');
      expect(p.man, isNot('Communication'));
      await p.quyenVe();
      expect(_baoSai, findsNothing);
      expect(p.man, 'Communication');
      await p.dong();
    });

    testWidgets('không có quyền thật: vẫn báo, và chỉ báo sau khi quyền tải xong', (t) async {
      NavigationNotifier.goToModule('Payroll');
      final p = await _Phien.mo(t, const MainLayout(), 'Manager', xem: ['Leave']);
      NavigationNotifier.goToModule('PosSaleOrders');
      await p.cho();
      expect(_baoSai, findsNothing);
      await p.quyenVe();
      expect(_baoSai, findsWidgets);
      expect(p.man, isNot('PosSaleOrders'));
      await p.dong();
    });

    testWidgets('thu ngân mở từ thông báo: không bị kéo sang màn Bán hàng', (t) async {
      PendingNotificationLaunch.store(relatedEntityType: 'Communication', highlightEntityId: 'p1');
      final p = await _Phien.mo(t, const MainLayout(), 'Cashier');
      await p.quyenVe();
      expect(p.man, 'Communication');
      await p.dong();
    });

    testWidgets('thu ngân mở app bình thường: vẫn vào thẳng Bán hàng', (t) async {
      final p = await _Phien.mo(t, const MainLayout(), 'Cashier');
      await p.quyenVe();
      expect(p.man, 'PosSell');
      await p.dong();
    });

    testWidgets('chủ mở bằng liên kết: màn của lần trước không đè lên', (t) async {
      PendingNotificationLaunch.store(relatedEntityType: 'Communication', highlightEntityId: 'p1');
      final p = await _Phien.mo(t, const MainLayout(), 'Admin', nho: {'main_layout_last_nav_index': 1});
      expect(p.man, 'Communication');
      await p.dong();
    });
  }, skip: laPos ? 'chỉ chạy bản HRM' : false);

  group('Bản SBOX POS', () {
    for (final vai in ['Admin', 'Cashier']) {
      testWidgets('$vai mở app bình thường: vào thẳng Bán hàng, không quay về màn lần trước', (t) async {
        final p = await _Phien.mo(t, const MainLayout(), vai, nho: {'main_layout_last_nav_index': 1});
        await p.quyenVe();
        expect(p.man, 'PosSell');
        await p.dong();
      });

      testWidgets('$vai bấm thông báo sắp hết hàng: ở lại màn Hàng hóa', (t) async {
        PendingNotificationLaunch.store(relatedEntityType: 'PosProduct', highlightEntityId: 'sp1');
        final p = await _Phien.mo(t, const MainLayout(), vai);
        await p.quyenVe();
        expect(_baoSai, findsNothing);
        expect(p.man, 'PosProducts');
        await p.dong();
      });
    }
  }, skip: laPos ? false : 'cần --dart-define=SBOX_POS_STANDALONE=true');

  // App BOSS / Nhân Viên từng chỉ mở ra danh sách: màn Công việc và Bản tin chờ khung chính báo «đang xem màn này» mới
  // chịu mở bản ghi, mà hai app này không có khung chính.
  group('Bấm thông báo mở đúng bản ghi, không chỉ ra danh sách', () {
    for (final (app, khung, vai, loai, man) in [
      ('SBOX Nhân Viên', const StaffShell(), 'Employee', 'WorkTask', WorkTaskDetailPage),
      ('SBOX Nhân Viên', const StaffShell(), 'Employee', 'Communication', CommPostDetailPage),
      ('SBOX BOSS', const BossShell(), 'Manager', 'WorkTask', WorkTaskDetailPage),
      ('SBOX HRM', const MainLayout(), 'Manager', 'WorkTask', WorkTaskDetailPage),
      ('SBOX HRM', const MainLayout(), 'Manager', 'Communication', CommPostDetailPage),
    ]) {
      testWidgets('$app: tin $loai', (t) async {
        PendingNotificationLaunch.store(relatedEntityType: loai, highlightEntityId: 'x1');
        final p = await _Phien.mo(t, khung, vai, co: app == 'SBOX HRM' ? const Size(1280, 800) : const Size(390, 844));
        await p.quyenVe();
        await p.choThay(find.byType(man));
        expect(_baoSai, findsNothing);
        expect(NavigationNotifier.notificationHighlightId.value, isNull, reason: 'mở xong không để mã treo lại');
        await p.dong();
      });
    }

    testWidgets('SBOX Nhân Viên: đang xem việc cũ mà bấm tin việc mới → việc mới nằm trên cùng', (t) async {
      PendingNotificationLaunch.store(relatedEntityType: 'WorkTask', highlightEntityId: 'x1');
      final p = await _Phien.mo(t, const StaffShell(), 'Employee', co: const Size(390, 844));
      await p.quyenVe();
      await p.choThay(find.byType(WorkTaskDetailPage));
      navigateFromNotification(relatedEntityType: 'WorkTask', relatedEntityId: 'x2');
      final viecMoi = find.byWidgetPredicate((w) => w is WorkTaskDetailPage && w.taskId == 'x2');
      await p.choThay(viecMoi);
      await p.cho(10);
      expect(find.byType(WorkTaskDetailPage), findsOneWidget, reason: 'việc cũ nằm dưới, không hiện');
      expect(viecMoi, findsOneWidget);
      await p.dong();
    });

    // Màn không tự mở bản ghi (phiếu lương) để mã lại; màn khác vào sau không được lấy mã đó.
    for (final (loai, ma, moHoSo) in [('Payslip', 'x1', false), ('BusinessTripCase', 'ct1', true)]) {
      testWidgets('SBOX Nhân Viên: bấm tin $loai rồi vào Công tác phí → ${moHoSo ? 'mở đúng hồ sơ' : 'chỉ ra danh sách'}', (t) async {
        final p = await _Phien.mo(t, const StaffShell(), 'Employee', co: const Size(390, 844));
        await p.quyenVe();
        navigateFromNotification(relatedEntityType: loai, relatedEntityId: ma);
        await p.cho(10);
        if (!moHoSo) {
          unawaited(openStaffPage(t.element(find.byType(StaffShell, skipOffstage: false)),
              title: 'Công tác phí', child: const BusinessTripExpenseScreen()));
          await p.choThay(find.byType(BusinessTripExpenseScreen));
          await p.cho(12);
          expect(find.byType(BusinessTripCaseDetailScreen), findsNothing);
        } else {
          await p.choThay(find.byType(BusinessTripCaseDetailScreen));
          expect(t.widget<BusinessTripCaseDetailScreen>(find.byType(BusinessTripCaseDetailScreen)).caseId, ma);
        }
        await p.dong();
      });
    }
  }, skip: laPos ? 'chỉ chạy bản HRM' : false);

  testWidgets('SBOX Nhân Viên: phục vụ bấm thông báo lịch làm → xem lịch, không bị kéo sang tab gọi món', (t) async {
    PendingNotificationLaunch.store(relatedEntityType: 'WorkSchedule', highlightEntityId: 'c1');
    final p = await _Phien.mo(t, const StaffShell(), 'Waiter', co: const Size(390, 844));
    expect(_baoSai, findsNothing);
    await p.quyenVe();
    expect(_baoSai, findsNothing);
    expect(find.byType(MyScheduleView), findsOneWidget);
    await p.dong();
  }, skip: laPos);

  // Trước đây luôn mở tuần hiện tại: ca nằm ở tuần sau thì nhân viên đọc thành «Chưa có ca». Tin nghỉ phép, đổi ca trong app
  // Nhân Viên còn bật ngay tờ xin MỚI.
  group('Tin về lịch mở đúng tuần có ca', () {
    final tuanNay = ShiftUi.key(ShiftUi.monday(DateTime.now()));
    final ngay = DateTime.now().add(const Duration(days: 9));
    final tuanSau = ShiftUi.key(ShiftUi.monday(ngay));
    final (dd, link) = ('${ngay.day}/${ngay.month}', 'date=${ShiftUi.key(ngay)}');

    for (final (loai, tieuDe, url) in [
      ('WorkSchedule', 'Lịch mới ngày $dd', '/workschedule?$link'),
      ('ShiftSwap', 'Yêu cầu đổi ca', '/workschedule?$link'),
      ('Leave', 'Đơn nghỉ phép đã duyệt', '/leaves?$link'),
      ('ScheduleRegistration', 'Đăng ký lịch $dd đã duyệt', '/workschedule?$link'),
    ]) {
      testWidgets('SBOX Nhân Viên: «$tieuDe»; tự bấm lại tab Lịch thì về tuần này', (t) async {
        PendingNotificationLaunch.store(relatedEntityType: loai, highlightEntityId: 'c1', title: tieuDe, actionUrl: url);
        final p = await _Phien.mo(t, const StaffShell(), 'Employee', co: const Size(390, 844));
        await p.quyenVe();
        await p.choThay(find.byType(MyScheduleView));
        expect(_Phien.lich.where((x) => x.startsWith('my')), ['my $tuanSau']);
        expect(find.byType(BottomSheet), findsNothing, reason: 'không bật tờ yêu cầu mới');

        await t.tap(find.text('Trang chủ').hitTestable().last);
        await p.cho();
        _Phien.lich.clear();
        await t.tap(find.text('Lịch').hitTestable().last);
        await p.cho();
        expect(_Phien.lich.last, 'my $tuanNay');
        await p.dong();
      });
    }

    // Bản BOSS thật (--dart-define=SBOX_APP=boss) không có «Lịch của tôi» → Bảng xếp ca.
    testWidgets('SBOX BOSS: quản lý bấm «Lịch mới» của mình → đúng tuần, không vào «Cần duyệt»', (t) async {
      final man = SboxAppVariant.bossApp ? 'board' : 'my';
      PendingNotificationLaunch.store(
          relatedEntityType: 'WorkSchedule', highlightEntityId: 'c1', title: 'Lịch mới ngày $dd', actionUrl: '/workschedule?$link');
      final p = await _Phien.mo(t, const BossShell(), 'Manager', co: const Size(390, 844));
      await p.quyenVe();
      for (var i = 0; i < 40 && !_Phien.lich.any((x) => x.startsWith(man)); i++) {
        await p.cho(1);
      }
      expect(_Phien.lich.where((x) => x.startsWith(man)), ['$man $tuanSau']);
      expect(_baoSai, findsNothing);
      await p.dong();
    });

    for (final (loai, tieuDe, vai) in [
      ('WorkSchedule', 'Lịch mới ngày $dd', 'Employee'),
      ('ShiftSwap', 'Đổi ca đã duyệt', 'Manager'),
      ('ScheduleRegistration', 'Đăng ký lịch $dd bị từ chối', 'Employee'),
    ]) {
      testWidgets('SBOX HRM, $vai: «$tieuDe» → Lịch của tôi, đúng tuần', (t) async {
        PendingNotificationLaunch.store(
            relatedEntityType: loai, highlightEntityId: 'c1', title: tieuDe, actionUrl: '/workschedule?$link');
        final p = await _Phien.mo(t, const MainLayout(), vai);
        await p.quyenVe();
        await p.choThay(find.byType(MyScheduleView));
        expect(p.man, loai == 'ShiftSwap' ? 'ShiftSwap' : 'WorkSchedule');
        expect(_Phien.lich.where((x) => x.startsWith('my')), ['my $tuanSau']);
        expect(_baoSai, findsNothing);
        await p.dong();
      });
    }
  }, skip: laPos ? 'chỉ chạy bản HRM' : false);

  testWidgets('SBOX BOSS: quản lý bấm thông báo lương lúc app tắt → không báo «chưa được cấp quyền»', (t) async {
    PendingNotificationLaunch.store(relatedEntityType: 'Payroll', highlightEntityId: 'l1');
    final p = await _Phien.mo(t, const BossShell(), 'Manager', co: const Size(390, 844));
    expect(_baoSai, findsNothing);
    await p.quyenVe();
    expect(_baoSai, findsNothing);
    await p.dong();
  }, skip: laPos);
}
