import '../utils/api_datetime.dart';
import '../utils/pos_device_identity.dart';
import '../utils/pos_server_clock.dart';

class PosStorePrinter {
  const PosStorePrinter({
    required this.id,
    required this.name,
    required this.connectionType,
    this.printerBrand,
    this.paperSize = 'K80',
    this.textMode,
    this.bluetoothAddress,
    this.bluetoothName,
    this.lanHost,
    this.lanPort = 9100,
    this.usbDeviceName,
    this.feedBeforeCut = 8,
    this.partialCut = true,
    this.cutPerItem = false,
    this.openCashDrawer = false,
    this.openDrawerCashOnly = true,
    this.beepOnPrint = false,
    this.cashDrawerPin = 0,
    this.kitchenCopyAll = false,
    this.isDefault = false,
    this.requiresAgent = false,
    this.isDeviceLocal = false,
    this.ownerDeviceId,
    this.sharedFromPrinterId,
    this.healthStatus = 'Unknown',
    this.lastSeenAt,
    this.lastErrorMessage,
    this.sortOrder = 0,
    this.isActive = true,
    this.documentTypes = const [],
    this.defaultCopies = 1,
    this.branchId,
    this.branchName,
    this.slotCode,
    this.aliasPrinterIds = const [],
  });

  final String id;
  final String name;
  final String connectionType;
  final String? printerBrand;
  final String paperSize;
  final String? textMode;
  final String? bluetoothAddress;
  final String? bluetoothName;
  final String? lanHost;
  final int lanPort;
  final String? usbDeviceName;
  final int feedBeforeCut;
  final bool partialCut;
  final bool cutPerItem;
  final bool openCashDrawer;
  final bool openDrawerCashOnly;
  final bool beepOnPrint;
  /// Chân xung mở két ESC p: 0 = chân 2 (phổ biến), 1 = chân 5.
  final int cashDrawerPin;

  /// Phiếu tổng: nhận bản sao mọi món báo bếp (ngoài máy đã gán món).
  final bool kitchenCopyAll;
  final bool isDefault;
  final bool requiresAgent;
  /// Máy in nội bộ trên thiết bị POS (không gán cho Print Agent).
  final bool isDeviceLocal;
  final String? ownerDeviceId;
  /// Bản cloud tạo từ «In hộ máy khác» của máy nội bộ này (Id PosStorePrinter nội bộ).
  final String? sharedFromPrinterId;
  final String healthStatus;
  final DateTime? lastSeenAt;
  final String? lastErrorMessage;
  final int sortOrder;
  final bool isActive;
  final List<String> documentTypes;
  final int defaultCopies;

  /// Chi nhánh của máy in — null = dùng chung mọi chi nhánh.
  final String? branchId;
  final String? branchName;

  /// Mã máy in khớp cột máy in của file Excel nhập món (KitchenA…, BartenderA…, StampA…).
  final String? slotCode;

  /// Id máy in ở CHI NHÁNH KHÁC cùng [slotCode] — món gán máy đó in ra máy này khi bán ở chi nhánh này.
  final List<String> aliasPrinterIds;

  bool get isLan => connectionType == 'Lan';
  bool get isBluetooth => connectionType == 'Bluetooth';
  bool get isSunmi => connectionType == 'Sunmi';
  /// Máy in tích hợp máy POS iMin (máy nội bộ của một thiết bị, giống Sunmi).
  bool get isImin => connectionType == 'Imin';
  bool get isUsb => connectionType == 'Usb';
  bool get isLabelPrinter => printerBrand == 'label';
  /// Agent cloud: cần Print Agent. Máy nội bộ thiết bị: không.
  bool get needsPrintAgent => !isDeviceLocal && requiresAgent;
  /// Danh sách «cloud / Agent» — máy nội bộ sync luôn RequiresAgent=false.
  bool get isCloudAgentPrinter => !isDeviceLocal && requiresAgent;

  /// Máy đang gán vai trò báo bếp / tem bếp — không dùng làm máy hóa đơn cloud.
  bool get hasKitchenDocumentRole =>
      documentTypes.contains(PosCloudDocumentTypes.kitchenSlip) ||
      documentTypes.contains(PosCloudDocumentTypes.kitchenVoid) ||
      documentTypes.contains(PosCloudDocumentTypes.kitchenLabel);

  bool get looksLikeReceiptPrinter {
    if (isSunmi || isImin) return true;
    final n = name.toLowerCase();
    return n.contains('sunmi') ||
        n.contains('hóa đơn') ||
        n.contains('hoa don') ||
        n.contains('thu ngân') ||
        n.contains('thu ngan') ||
        n.contains('receipt');
  }

  /// Phiếu bếp / in lại: máy bếp + máy hóa đơn (Sunmi) khi máy bếp hỏng.
  bool get canPrintKitchenSlip {
    if (isLabelPrinter) return false;
    if (isSunmi || isImin) return true;
    return documentTypes.contains(PosCloudDocumentTypes.kitchenSlip) ||
        documentTypes.contains(PosCloudDocumentTypes.kitchenVoid) ||
        documentTypes.contains(PosCloudDocumentTypes.saleInvoice);
  }

  /// Online/Busy chỉ còn hiệu lực 4 phút kể từ lastSeenAt (tránh Zywell/tem Offline vẫn Online). Trạm in ghi lại
  /// «thấy máy» khoảng 2 phút một lần: để 90 giây thì máy in đang chạy cứ chốc chốc lại bị báo tắt.
  bool get isOnline {
    if (healthStatus != 'Online' && healthStatus != 'Busy') return false;
    final seen = lastSeenAt;
    if (seen == null) return false;
    final age = posServerUtcNow().difference(seen.toUtc());
    return age.inSeconds <= 240;
  }

  static String? _jsonId(dynamic v) {
    final s = v?.toString().trim() ?? '';
    return s.isEmpty || s == 'null' ? null : s;
  }

  static bool _jsonBool(dynamic v) =>
      v == true || v == 1 || v?.toString().toLowerCase() == 'true';

  /// Bản ghi cũ mang tên nội bộ «Máy in Sunmi (máy này)» do thiết bị KHÁC đẩy lên —
  /// trên máy này hiện «(máy khác)» để khỏi tưởng là máy in gắn trên máy đang cầm.
  static String _displayName(String name, String? ownerDeviceId) {
    if (!name.contains('(máy này)')) return name;
    final owner = (ownerDeviceId ?? '').trim().toLowerCase();
    final me = (PosDeviceIdentity.cachedId ?? '').trim().toLowerCase();
    if (owner.isEmpty || me.isEmpty || owner == me) return name;
    return name.replaceAll('(máy này)', '(máy khác)');
  }

  factory PosStorePrinter.fromJson(Map<String, dynamic> json) => PosStorePrinter(
        id: (json['id'] ?? json['Id'])?.toString() ?? '',
        name: _displayName(
          (json['name'] ?? json['Name'])?.toString() ?? '',
          (json['ownerDeviceId'] ?? json['OwnerDeviceId'])?.toString(),
        ),
        connectionType:
            (json['connectionType'] ?? json['ConnectionType'])?.toString() ??
                'Lan',
        printerBrand:
            (json['printerBrand'] ?? json['PrinterBrand'])?.toString(),
        paperSize:
            (json['paperSize'] ?? json['PaperSize'])?.toString() ?? 'K80',
        textMode: (json['textMode'] ?? json['TextMode'])?.toString(),
        bluetoothAddress:
            (json['bluetoothAddress'] ?? json['BluetoothAddress'])?.toString(),
        bluetoothName:
            (json['bluetoothName'] ?? json['BluetoothName'])?.toString(),
        lanHost: (json['lanHost'] ?? json['LanHost'])?.toString(),
        lanPort: (json['lanPort'] as num?)?.toInt() ??
            (json['LanPort'] as num?)?.toInt() ??
            9100,
        usbDeviceName:
            (json['usbDeviceName'] ?? json['UsbDeviceName'])?.toString(),
        feedBeforeCut: (json['feedBeforeCut'] as num?)?.toInt() ??
            (json['FeedBeforeCut'] as num?)?.toInt() ??
            8,
        partialCut: _jsonBool(json['partialCut'] ?? json['PartialCut']),
        cutPerItem: _jsonBool(json['cutPerItem'] ?? json['CutPerItem']),
        openCashDrawer:
            _jsonBool(json['openCashDrawer'] ?? json['OpenCashDrawer']),
        openDrawerCashOnly: json['openDrawerCashOnly'] != false &&
            json['OpenDrawerCashOnly'] != false,
        beepOnPrint: _jsonBool(json['beepOnPrint'] ?? json['BeepOnPrint']),
        cashDrawerPin: ((json['cashDrawerPin'] ?? json['CashDrawerPin']) as num?)?.toInt() == 1 ? 1 : 0,
        kitchenCopyAll:
            _jsonBool(json['kitchenCopyAll'] ?? json['KitchenCopyAll']),
        isDefault: _jsonBool(json['isDefault'] ?? json['IsDefault']),
        requiresAgent:
            _jsonBool(json['requiresAgent'] ?? json['RequiresAgent']),
        isDeviceLocal:
            _jsonBool(json['isDeviceLocal'] ?? json['IsDeviceLocal']),
        ownerDeviceId:
            (json['ownerDeviceId'] ?? json['OwnerDeviceId'])?.toString(),
        sharedFromPrinterId: _jsonId(
            json['sharedFromPrinterId'] ?? json['SharedFromPrinterId']),
        healthStatus:
            (json['healthStatus'] ?? json['HealthStatus'])?.toString() ??
                'Unknown',
        lastSeenAt: json['lastSeenAt'] != null || json['LastSeenAt'] != null
            ? parseApiUtcDateTime(
                (json['lastSeenAt'] ?? json['LastSeenAt']).toString())
            : null,
        lastErrorMessage:
            (json['lastErrorMessage'] ?? json['LastErrorMessage'])?.toString(),
        sortOrder: (json['sortOrder'] as num?)?.toInt() ??
            (json['SortOrder'] as num?)?.toInt() ??
            0,
        isActive: json['isActive'] != false && json['IsActive'] != false,
        documentTypes: (json['documentTypes'] as List? ??
                    json['DocumentTypes'] as List?)
                ?.map((e) => e.toString())
                .toList() ??
            const [],
        defaultCopies: (json['defaultCopies'] as num?)?.toInt() ??
            (json['DefaultCopies'] as num?)?.toInt() ??
            1,
        branchId: _jsonId(json['branchId'] ?? json['BranchId']),
        branchName: _jsonId(json['branchName'] ?? json['BranchName']),
        slotCode: _jsonId(json['slotCode'] ?? json['SlotCode']),
        aliasPrinterIds: [
          for (final e in (json['aliasPrinterIds'] ?? json['AliasPrinterIds']) as List? ?? const [])
            if (_jsonId(e) != null) _jsonId(e)!,
        ],
      );

  Map<String, dynamic> toSaveJson() => {
        'name': name,
        'connectionType': connectionType,
        'printerBrand': printerBrand,
        'paperSize': paperSize,
        'textMode': textMode,
        'bluetoothAddress': bluetoothAddress,
        'bluetoothName': bluetoothName,
        'lanHost': lanHost,
        'lanPort': lanPort,
        'usbDeviceName': usbDeviceName,
        'feedBeforeCut': feedBeforeCut,
        'partialCut': partialCut,
        'cutPerItem': cutPerItem,
        'openCashDrawer': openCashDrawer,
        'openDrawerCashOnly': openDrawerCashOnly,
        'beepOnPrint': beepOnPrint,
        'cashDrawerPin': cashDrawerPin,
        'kitchenCopyAll': kitchenCopyAll,
        'isDefault': isDefault,
        'sortOrder': sortOrder,
        'isActive': isActive,
      };
}

class PosPrinterRoute {
  const PosPrinterRoute({
    required this.documentType,
    required this.printerId,
    this.defaultCopies = 1,
  });

  final String documentType;
  final String printerId;
  final int defaultCopies;

  factory PosPrinterRoute.fromJson(Map<String, dynamic> json) => PosPrinterRoute(
        documentType: json['documentType']?.toString() ?? '',
        printerId: json['printerId']?.toString() ?? '',
        defaultCopies: (json['defaultCopies'] as num?)?.toInt() ?? 1,
      );

  Map<String, dynamic> toJson() => {
        'documentType': documentType,
        'printerId': printerId,
        'defaultCopies': defaultCopies,
      };
}

class PosPrintJobInfo {
  const PosPrintJobInfo({
    required this.jobId,
    required this.printerId,
    required this.printerName,
    required this.status,
    this.requiresAgent = false,
    this.connectionType,
    this.referenceNo,
    this.errorMessage,
  });

  final String jobId;
  final String printerId;
  final String printerName;
  final String status;
  final bool requiresAgent;
  final String? connectionType;
  final String? referenceNo;
  final String? errorMessage;

  factory PosPrintJobInfo.fromJson(Map<String, dynamic> json) => PosPrintJobInfo(
        jobId: json['jobId']?.toString() ?? json['id']?.toString() ?? '',
        printerId: json['printerId']?.toString() ?? '',
        printerName: json['printerName']?.toString() ?? '',
        status: json['status']?.toString() ?? 'Queued',
        requiresAgent: json['requiresAgent'] == true,
        connectionType: json['connectionType']?.toString(),
        referenceNo: json['referenceNo']?.toString(),
        errorMessage: json['errorMessage']?.toString(),
      );
}

/// Loại chứng từ in cloud (khớp server PosPrintDocumentType).
abstract final class PosCloudDocumentTypes {
  static const saleInvoice = 'SaleInvoice';
  static const saleOrder = 'SaleOrder';
  static const delivery = 'Delivery';
  static const saleReturn = 'SaleReturn';
  static const purchaseReceipt = 'PurchaseReceipt';
  static const purchaseReturn = 'PurchaseReturn';
  static const stockIssue = 'StockIssue';
  static const endOfDayReport = 'EndOfDayReport';
  static const barcodeLabel = 'BarcodeLabel';
  static const stockCount = 'StockCount';
  static const cashReceipt = 'CashReceipt';
  static const cashPayment = 'CashPayment';
  static const kitchenSlip = 'KitchenSlip';
  static const kitchenVoid = 'KitchenVoid';
  static const kitchenLabel = 'KitchenLabel';
  /// Tem vận đơn — máy tem khổ lớn (100×150).
  static const shippingLabel = 'ShippingLabel';

  static const labels = <String, String>{
    saleInvoice: 'Hóa đơn bán hàng',
    saleOrder: 'Đặt hàng',
    delivery: 'Giao hàng',
    saleReturn: 'Trả hàng',
    purchaseReceipt: 'Phiếu nhập hàng',
    purchaseReturn: 'Trả hàng nhập',
    stockIssue: 'Phiếu xuất kho',
    endOfDayReport: 'Tổng kết cuối ngày',
    barcodeLabel: 'Tem sản phẩm',
    kitchenLabel: 'Tem báo bếp',
    shippingLabel: 'Tem vận đơn',
    kitchenSlip: 'Phiếu chế biến',
    kitchenVoid: 'Phiếu hủy bếp',
    stockCount: 'Kiểm kho',
    cashReceipt: 'Phiếu thu',
    cashPayment: 'Phiếu chi',
  };
}

/// Mã máy in khớp file Excel nhập món (máy chủ: GET /api/pos/printers/slot-codes).
/// Món nhập Excel ghi «KitchenA» / «Bếp A»… tự in ra máy mang mã đó.
class PosPrinterSlotCode {
  const PosPrinterSlotCode({
    required this.code,
    required this.label,
    required this.lane,
  });

  final String code;
  final String label;

  /// kitchen | bar | label.
  final String lane;

  bool get isLabelLane => lane == 'label';

  factory PosPrinterSlotCode.fromJson(Map<String, dynamic> json) {
    final code = (json['code'] ?? json['Code'])?.toString().trim() ?? '';
    final known = byCode(code);
    return PosPrinterSlotCode(
      code: code,
      label: (json['label'] ?? json['Label'])?.toString().trim().isNotEmpty == true
          ? (json['label'] ?? json['Label']).toString().trim()
          : (known?.label ?? code),
      lane: (json['lane'] ?? json['Lane'])?.toString().trim().isNotEmpty == true
          ? (json['lane'] ?? json['Lane']).toString().trim().toLowerCase()
          : (known?.lane ?? 'kitchen'),
    );
  }

  /// Danh sách cứng dự phòng — giống hệt máy chủ (máy chủ cũ / mất mạng vẫn chọn được).
  static const fallback = <PosPrinterSlotCode>[
    PosPrinterSlotCode(code: 'KitchenA', label: 'Bếp A', lane: 'kitchen'),
    PosPrinterSlotCode(code: 'KitchenB', label: 'Bếp B', lane: 'kitchen'),
    PosPrinterSlotCode(code: 'KitchenC', label: 'Bếp C', lane: 'kitchen'),
    PosPrinterSlotCode(code: 'KitchenD', label: 'Bếp D', lane: 'kitchen'),
    PosPrinterSlotCode(code: 'BartenderA', label: 'Pha chế A', lane: 'bar'),
    PosPrinterSlotCode(code: 'BartenderB', label: 'Pha chế B', lane: 'bar'),
    PosPrinterSlotCode(code: 'BartenderC', label: 'Pha chế C', lane: 'bar'),
    PosPrinterSlotCode(code: 'BartenderD', label: 'Pha chế D', lane: 'bar'),
    PosPrinterSlotCode(code: 'StampA', label: 'Tem A', lane: 'label'),
    PosPrinterSlotCode(code: 'StampB', label: 'Tem B', lane: 'label'),
    PosPrinterSlotCode(code: 'StampC', label: 'Tem C', lane: 'label'),
    PosPrinterSlotCode(code: 'StampD', label: 'Tem D', lane: 'label'),
  ];

  static PosPrinterSlotCode? byCode(String? code) {
    final want = (code ?? '').trim().toLowerCase();
    if (want.isEmpty) return null;
    for (final s in fallback) {
      if (s.code.toLowerCase() == want) return s;
    }
    return null;
  }

  /// Nhãn hiển thị của mã (không rõ mã → trả nguyên mã).
  static String labelOf(String? code) => byCode(code)?.label ?? (code ?? '').trim();
}
