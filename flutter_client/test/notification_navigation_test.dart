import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/navigation_notifier.dart';
import 'package:zkteco_flutter_client/utils/notification_navigation.dart';
import 'package:zkteco_flutter_client/utils/pending_notification_launch.dart';

void main() {
  tearDown(() {
    notificationShellHandler = null;
    notificationShellCanOpen = null;
    NavigationNotifier.pendingOpenPosQuoteId = null;
    NavigationNotifier.pendingOpenPosSaleOrderId = null;
    NavigationNotifier.pendingOpenTableOrderId.value = null;
    NavigationNotifier.pendingOpenQrOnlineOrders.value = false;
    NavigationNotifier.notificationHighlightId.value = null;
    NavigationNotifier.posHubTab.value = null;
    NavigationNotifier.navigateToModule.value = null;
    NavigationNotifier.mainLayoutReady.value = false;
    NavigationNotifier.setScheduleDate(null);
  });

  NotificationNavigationTarget? targetOf(String? type, {String? category, String? title}) {
    final entity = resolveEntityTypeForNotification(
        relatedEntityType: type, categoryCode: category, title: title);
    return resolveNotificationNavigation(entity, title: title);
  }

  test('nhắc hẹn chăm sóc → báo giá (không rơi về hóa đơn bán hàng)', () {
    for (final title in ['Sắp đến hẹn chăm sóc Anh Nam', 'Quá hẹn chăm sóc Công ty ABC']) {
      final t = targetOf('PosQuote', category: 'pos', title: title);
      expect(t?.moduleCode, 'PosQuotes');
      expect(t?.opensPosQuote, isTrue);
    }
  });

  test('cảnh báo hạn sử dụng → báo cáo hàng sắp hết hạn', () {
    final t = targetOf('PosReportExpiry', category: 'pos', title: 'Cảnh báo hạn sử dụng');
    expect(t?.moduleCode, 'PosReportExpiry');
  });

  test('nhóm pos không nhận ra loại → danh sách thông báo, không mở hóa đơn', () {
    expect(targetOf('LoaiMoi', category: 'pos', title: 'Một thông báo lạ'), isNull);
    expect(targetOf('PosSaleOrder', category: 'pos', title: 'Gửi thu ngân')?.moduleCode,
        'PosSaleOrders');
  });

  test('bấm nhắc hẹn trong MainLayout → mở chi tiết đúng báo giá', () {
    NavigationNotifier.mainLayoutReady.value = true;
    navigateFromNotification(
      relatedEntityType: 'PosQuote',
      relatedEntityId: 'q-1',
      title: 'Sắp đến hẹn chăm sóc Anh Nam',
      categoryCode: 'pos',
    );
    expect(NavigationNotifier.pendingOpenPosQuoteId, 'q-1');
    expect(NavigationNotifier.navigateToModule.value, 'PosQuoteDetail');
  });

  test('app bán hàng riêng / Staff (không có MainLayout) → shell tự mở', () {
    String? gotKey;
    String? gotId;
    notificationShellHandler = (key, id, {day}) {
      gotKey = key;
      gotId = id;
      return true;
    };
    navigateFromNotification(
        relatedEntityType: 'PosQuote', relatedEntityId: 'q-2', title: 'Quá hẹn chăm sóc X', categoryCode: 'pos');
    expect(gotKey, 'posquote');
    expect(gotId, 'q-2');
    expect(NavigationNotifier.navigateToModule.value, isNull);

    // Loại chưa có màn trong khung chính vẫn gửi cho shell — shell tự quyết (thường mở danh sách thông báo).
    navigateFromNotification(relatedEntityType: 'LoaiMoi', title: 'Một thông báo lạ', categoryCode: 'pos');
    expect(gotKey, 'loaimoi');
  });

  test('đơn bán / cảnh báo chủ có id → mở tờ hóa đơn đúng đơn', () {
    NavigationNotifier.mainLayoutReady.value = true;
    navigateFromNotification(
        relatedEntityType: 'PosSaleOrder', relatedEntityId: 'o-1', title: 'Hủy đơn đã thu tiền · HD1', categoryCode: 'pos');
    expect(NavigationNotifier.pendingOpenPosSaleOrderId, 'o-1');
    expect(NavigationNotifier.navigateToModule.value, 'PosSaleOrderDetail');
  });

  test('món đã xong / gửi thu ngân / khách gọi → màn bán, mở đúng bàn', () {
    for (final type in ['PosKitchenReady', 'PosPaymentRequest', 'PosQrTableOrder', 'PosTableCall']) {
      expect(targetOf(type, category: 'pos', title: 'Bàn 1')?.moduleCode, 'PosSell', reason: type);
    }
    NavigationNotifier.mainLayoutReady.value = true;
    navigateFromNotification(
        relatedEntityType: 'PosKitchenReady', relatedEntityId: 'o-2', title: 'Bàn 1: món đã xong', categoryCode: 'pos');
    expect(NavigationNotifier.pendingOpenTableOrderId.value, 'o-2');
    expect(NavigationNotifier.navigateToModule.value, 'PosSell');

    // Khách QR gọi: id là bàn, không phải đơn → chỉ mở màn bán.
    NavigationNotifier.pendingOpenTableOrderId.value = null;
    navigateFromNotification(
        relatedEntityType: 'PosTableCall', relatedEntityId: 'r-1', title: 'Bàn 1 gọi nhân viên', categoryCode: 'pos');
    expect(NavigationNotifier.pendingOpenTableOrderId.value, isNull);
  });

  test('đóng ca lệch tiền → Ca thu ngân; khiếu nại thưởng phạt → Thưởng phạt', () {
    expect(targetOf('PosCashierShift', category: 'pos', title: 'Đóng ca thiếu 50.000')?.moduleCode, 'PosCashierShift');
    expect(targetOf('HrFinanceDispute', title: 'Khiếu nại')?.moduleCode, 'BonusPenalty');
  });

  test('danh sách thông báo hỏi «bấm vào có mở được không»: không tự mở màn Đơn online', () {
    expect(canNavigateFromNotification(relatedEntityType: 'PosQrOnlineOrder', categoryCode: 'pos', title: 'Đơn online mới'), isTrue);
    expect(NavigationNotifier.pendingOpenQrOnlineOrders.value, isFalse);
    expect(NavigationNotifier.posHubTab.value, isNull);
  });

  test('khung app riêng có màn thì hiện «Xem chi tiết», kể cả loại khung chính không có', () {
    bool ask(String type, String title) => canNavigateFromNotification(relatedEntityType: type, categoryCode: 'pos', title: title);
    expect(ask('PosRemoteApproval', 'Cần duyệt: Hủy món'), isFalse);
    // SBOX BOSS: máy bán hàng xin duyệt → tab Cần duyệt.
    notificationShellCanOpen = (key) => key == 'posremoteapproval';
    expect(ask('PosRemoteApproval', 'Cần duyệt: Hủy món'), isTrue);
    expect(ask('PosSaleOrder', 'Đơn HD1'), isFalse, reason: 'khung không mở được thì không hiện');
    NavigationNotifier.mainLayoutReady.value = true;
    expect(ask('PosRemoteApproval', 'Cần duyệt: Hủy món'), isFalse, reason: 'có khung chính thì theo bảng của khung chính');
  });

  test('bấm đơn online → mở màn Đơn online, đúng đơn', () {
    NavigationNotifier.mainLayoutReady.value = true;
    String? idWhenOpened;
    void listener() => idWhenOpened = NavigationNotifier.notificationHighlightId.value;
    NavigationNotifier.pendingOpenQrOnlineOrders.addListener(listener);
    addTearDown(() => NavigationNotifier.pendingOpenQrOnlineOrders.removeListener(listener));
    navigateFromNotification(
        relatedEntityType: 'PosQrOnlineOrder', relatedEntityId: 'o-9', title: 'Đơn online mới', categoryCode: 'pos');
    expect(NavigationNotifier.pendingOpenQrOnlineOrders.value, isTrue);
    expect(idWhenOpened, 'o-9', reason: 'màn đang mở nghe cờ này: mã đơn phải có trước khi cờ bật');
  });

  testWidgets('một lần bấm được báo hai lần → chỉ mở một màn', (tester) async {
    final opened = <String?>[];
    notificationShellHandler = (key, id, {day}) {
      opened.add(id);
      return true;
    };
    bool tap(String row, String order) {
      final isNew = PendingNotificationLaunch.store(
          relatedEntityType: 'PosSaleOrder', notificationRowId: row, highlightEntityId: order, title: 'Đơn HD1', categoryCode: 'pos');
      PendingNotificationLaunch.tryConsume();
      return isNew;
    }

    await tester.runAsync(() async {
      expect(tap('dup-1', 'o-1'), isTrue);
      expect(tap('dup-1', 'o-1'), isFalse, reason: 'hệ điều hành báo lại đúng lần bấm đó');
      expect(tap('dup-2', 'o-2'), isTrue, reason: 'thông báo khác vẫn mở');
      for (var i = 0; i < 100 && opened.length < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    expect(opened..sort(), ['o-1', 'o-2']);
  });

  final jan2 = DateTime(2027, 1, 2);

  test('ngày trong liên kết của tin lịch: đọc đúng, không làm lệch loại tin', () {
    expect(scheduleDateFromActionUrl('/workschedule?date=2027-01-02'), jan2);
    expect(scheduleDateFromActionUrl('/leaves?tab=1&date=2027-01-02&x=1'), jan2);
    for (final url in [null, '', '/workschedule', '/workschedule?date=mai', '/workschedule?update=2027-01-02']) {
      expect(scheduleDateFromActionUrl(url), isNull, reason: url);
    }
    for (final url in ['/workschedule', '/leaves']) {
      expect(entityTypeFromActionUrl('$url?date=2027-01-02'), entityTypeFromActionUrl(url));
    }
  });

  test('tin về ca trong khung chính → Ca làm việc, đúng ngày; bấm tin khác thì bỏ ngày cũ', () {
    NavigationNotifier.mainLayoutReady.value = true;
    void tap(String type, String title, {String? url}) => navigateFromNotification(
        relatedEntityType: type, relatedEntityId: 'c-1', title: title, categoryCode: 'shift', actionUrl: url);

    tap('WorkSchedule', 'Lịch mới ngày 02/01', url: '/workschedule?date=2027-01-02');
    expect(NavigationNotifier.navigateToModule.value, 'WorkSchedule');
    expect(NavigationNotifier.takeScheduleDate('ShiftSwap'), isNull, reason: 'ngày dành cho màn được mở');
    expect(NavigationNotifier.takeScheduleDate('WorkSchedule'), jan2);
    expect(NavigationNotifier.takeScheduleDate('WorkSchedule'), isNull, reason: 'chỉ dùng một lần');

    tap('ShiftSwap', 'Đổi ca đã duyệt', url: '/workschedule?date=2027-01-02');
    expect(NavigationNotifier.navigateToModule.value, 'ShiftSwap');
    expect(NavigationNotifier.scheduleDate.value, jan2);
    tap('WorkSchedule', 'Lịch làm việc đã đổi');
    expect(NavigationNotifier.scheduleDate.value, isNull);

    tap('Leave', 'Đơn nghỉ phép đã duyệt', url: '/leaves?date=2027-01-02');
    expect(NavigationNotifier.navigateToModule.value, 'Leave');
    expect(NavigationNotifier.scheduleDate.value, isNull, reason: 'màn Nghỉ phép không xem theo tuần');
  });

  // Trước đây kết quả gửi cho nhân viên cũng mở «Duyệt lịch làm việc»: nhân viên bị báo không có quyền.
  test('đăng ký lịch: tin kết quả → Ca làm việc, tin nhờ duyệt → Duyệt lịch', () {
    String? open(String title) => targetOf('ScheduleRegistration', category: 'shift', title: title)?.moduleCode;
    for (final t in [' đã duyệt', ' bị từ chối', ': xong cấp 1/2', ' quay lại chờ duyệt']) {
      expect(open('Đăng ký lịch 02/01$t'), 'WorkSchedule', reason: t);
    }
    expect(open('Cần duyệt đăng ký lịch'), 'ScheduleApproval');

    NavigationNotifier.mainLayoutReady.value = true;
    navigateFromNotification(
        relatedEntityType: 'ScheduleRegistration', title: 'Đăng ký lịch 02/01 có thay đổi', actionUrl: '/workschedule?date=2027-01-02');
    expect(NavigationNotifier.navigateToModule.value, 'WorkSchedule', reason: 'có ngày là lịch của chính người nhận');
    expect(NavigationNotifier.takeScheduleDate('WorkSchedule'), jan2);
  });

  test('khung app riêng nhận được ngày của tin', () {
    final got = <DateTime?>[];
    notificationShellHandler = (key, id, {day}) {
      got.add(day);
      return true;
    };
    navigateFromNotification(relatedEntityType: 'WorkSchedule', title: 'Lịch mới', actionUrl: '/workschedule?date=2027-01-02');
    navigateFromNotification(relatedEntityType: 'WorkSchedule', title: 'Lịch mới');
    expect(got, [jan2, null]);
  });

  test('chủ khác tắt cảnh báo → mở Thiết lập thông báo', () {
    expect(targetOf('NotificationSettings', category: 'system', title: 'Đã tắt cảnh báo cho chủ')?.moduleCode,
        'NotificationSettings');
  });
}
