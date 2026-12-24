import 'dart:convert';

/// Giờ mở cửa riêng của một thứ (1 = Thứ Hai … 7 = Chủ nhật). Ngày không có trong danh sách dùng giờ chung của chi nhánh.
class BranchDayHours {
  final int day;
  final String? open;
  final String? close;
  final bool closed;

  const BranchDayHours(this.day, {this.open, this.close, this.closed = false});

  static const dayLabels = ['T2', 'T3', 'T4', 'T5', 'T6', 'T7', 'CN'];

  static List<BranchDayHours> parse(String? json) {
    if (json == null || json.trim().isEmpty) return [];
    try {
      final list = jsonDecode(json);
      if (list is! List) return [];
      return [
        for (final e in list)
          if (e is Map && e['day'] is int)
            BranchDayHours(e['day'] as int,
                open: e['open']?.toString(),
                close: e['close']?.toString(),
                closed: e['closed'] == true),
      ];
    } catch (_) {
      return [];
    }
  }

  static String serialize(List<BranchDayHours> days) => jsonEncode([
        for (final d in days)
          d.closed
              ? {'day': d.day, 'closed': true}
              : {'day': d.day, 'open': d.open, 'close': d.close},
      ]);

  /// «T7 07:00–23:00 · CN nghỉ».
  static String summary(List<BranchDayHours> days) => days
      .map((d) => '${dayLabels[(d.day - 1).clamp(0, 6)]} '
          '${d.closed ? 'nghỉ' : '${d.open}–${d.close}'}')
      .join(' · ');
}

/// Model chi nhánh
class Branch {
  final String id;
  final String code;
  final String name;
  final String? description;
  final String? phone;
  final String? email;
  final String? address;
  final String? city;
  final String? district;
  final String? ward;
  final double? latitude;
  final double? longitude;
  final String? parentBranchId;
  final String? parentBranchName;
  final String? managerId;
  final String? managerName;
  final String? managerPhoto;
  final bool isHeadquarter;
  final int sortOrder;
  final String? taxCode;
  final String? openTime;
  final String? closeTime;

  /// Giờ khác theo thứ (JSON), null = mọi ngày theo openTime / closeTime.
  final String? weeklyHoursJson;
  final int? maxEmployees;
  final bool isActive;
  final int employeeCount;
  final DateTime? createdAt;

  Branch({
    required this.id,
    required this.code,
    required this.name,
    this.description,
    this.phone,
    this.email,
    this.address,
    this.city,
    this.district,
    this.ward,
    this.latitude,
    this.longitude,
    this.parentBranchId,
    this.parentBranchName,
    this.managerId,
    this.managerName,
    this.managerPhoto,
    this.isHeadquarter = false,
    this.sortOrder = 0,
    this.taxCode,
    this.openTime,
    this.closeTime,
    this.weeklyHoursJson,
    this.maxEmployees,
    this.isActive = true,
    this.employeeCount = 0,
    this.createdAt,
  });

  factory Branch.fromJson(Map<String, dynamic> json) {
    return Branch(
      id: json['id']?.toString() ?? '',
      code: json['code']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      description: json['description']?.toString(),
      phone: json['phone']?.toString(),
      email: json['email']?.toString(),
      address: json['address']?.toString(),
      city: json['city']?.toString(),
      district: json['district']?.toString(),
      ward: json['ward']?.toString(),
      latitude: (json['latitude'] as num?)?.toDouble(),
      longitude: (json['longitude'] as num?)?.toDouble(),
      parentBranchId: json['parentBranchId']?.toString(),
      parentBranchName: json['parentBranchName']?.toString(),
      managerId: json['managerId']?.toString(),
      managerName: json['managerName']?.toString(),
      managerPhoto: json['managerPhoto']?.toString(),
      isHeadquarter: json['isHeadquarter'] as bool? ?? false,
      sortOrder: json['sortOrder'] as int? ?? 0,
      taxCode: json['taxCode']?.toString(),
      openTime: json['openTime']?.toString(),
      closeTime: json['closeTime']?.toString(),
      weeklyHoursJson: json['weeklyHoursJson']?.toString(),
      maxEmployees: json['maxEmployees'] as int?,
      isActive: json['isActive'] as bool? ?? true,
      employeeCount: json['employeeCount'] as int? ?? 0,
      createdAt: json['createdAt'] != null
          ? DateTime.tryParse(json['createdAt'].toString())
          : null,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'code': code,
        'name': name,
        'description': description,
        'phone': phone,
        'email': email,
        'address': address,
        'city': city,
        'district': district,
        'ward': ward,
        'latitude': latitude,
        'longitude': longitude,
        'parentBranchId': parentBranchId,
        'managerId': managerId,
        'isHeadquarter': isHeadquarter,
        'sortOrder': sortOrder,
        'taxCode': taxCode,
        'openTime': openTime,
        'closeTime': closeTime,
        'weeklyHoursJson': weeklyHoursJson,
        'maxEmployees': maxEmployees,
        'isActive': isActive,
      };

  List<BranchDayHours> get weeklyHours => BranchDayHours.parse(weeklyHoursJson);

  String get fullAddress {
    final parts = <String>[];
    if (address != null && address!.isNotEmpty) parts.add(address!);
    if (ward != null && ward!.isNotEmpty) parts.add(ward!);
    if (district != null && district!.isNotEmpty) parts.add(district!);
    if (city != null && city!.isNotEmpty) parts.add(city!);
    return parts.join(', ');
  }
}

/// Node cây chi nhánh
class BranchTreeNode {
  final String id;
  final String code;
  final String name;
  final String? address;
  final String? city;
  final String? phone;
  final String? managerName;
  final String? managerPhoto;
  final bool isHeadquarter;
  final bool isActive;
  final int employeeCount;
  final List<BranchTreeNode> children;
  bool isExpanded;

  BranchTreeNode({
    required this.id,
    required this.code,
    required this.name,
    this.address,
    this.city,
    this.phone,
    this.managerName,
    this.managerPhoto,
    this.isHeadquarter = false,
    this.isActive = true,
    this.employeeCount = 0,
    this.children = const [],
    this.isExpanded = true,
  });

  factory BranchTreeNode.fromJson(Map<String, dynamic> json) {
    return BranchTreeNode(
      id: json['id']?.toString() ?? '',
      code: json['code']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      address: json['address']?.toString(),
      city: json['city']?.toString(),
      phone: json['phone']?.toString(),
      managerName: json['managerName']?.toString(),
      managerPhoto: json['managerPhoto']?.toString(),
      isHeadquarter: json['isHeadquarter'] as bool? ?? false,
      isActive: json['isActive'] as bool? ?? true,
      employeeCount: json['employeeCount'] as int? ?? 0,
      children: (json['children'] as List<dynamic>?)
              ?.map((c) => BranchTreeNode.fromJson(c as Map<String, dynamic>))
              .toList() ??
          [],
    );
  }
}

/// Thống kê chi nhánh
class BranchStats {
  final int totalBranches;
  final int activeBranches;
  final int inactiveBranches;
  final int headquarterCount;
  final int totalEmployees;

  BranchStats({
    this.totalBranches = 0,
    this.activeBranches = 0,
    this.inactiveBranches = 0,
    this.headquarterCount = 0,
    this.totalEmployees = 0,
  });

  factory BranchStats.fromJson(Map<String, dynamic> json) {
    return BranchStats(
      totalBranches: json['totalBranches'] as int? ?? 0,
      activeBranches: json['activeBranches'] as int? ?? 0,
      inactiveBranches: json['inactiveBranches'] as int? ?? 0,
      headquarterCount: json['headquarterCount'] as int? ?? 0,
      totalEmployees: json['totalEmployees'] as int? ?? 0,
    );
  }
}

/// Dropdown item
class BranchSelect {
  final String id;
  final String code;
  final String name;
  final bool isHeadquarter;

  BranchSelect({
    required this.id,
    required this.code,
    required this.name,
    this.isHeadquarter = false,
  });

  factory BranchSelect.fromJson(Map<String, dynamic> json) {
    return BranchSelect(
      id: json['id']?.toString() ?? '',
      code: json['code']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      isHeadquarter: json['isHeadquarter'] as bool? ?? false,
    );
  }
}

/// Phân quyền chi nhánh
class BranchPermissionModel {
  final String id;
  final String userId;
  final String userName;
  final String userEmail;
  final String? branchId;
  final bool includeChildren;
  final bool canView;
  final bool canCreate;
  final bool canEdit;
  final bool canDelete;
  final bool isActive;
  final String? grantedBy;
  final String? note;
  final DateTime createdAt;

  BranchPermissionModel({
    required this.id,
    required this.userId,
    required this.userName,
    required this.userEmail,
    this.branchId,
    this.includeChildren = true,
    this.canView = true,
    this.canCreate = false,
    this.canEdit = false,
    this.canDelete = false,
    this.isActive = true,
    this.grantedBy,
    this.note,
    required this.createdAt,
  });

  factory BranchPermissionModel.fromJson(Map<String, dynamic> json) {
    return BranchPermissionModel(
      id: json['id']?.toString() ?? '',
      userId: json['userId']?.toString() ?? '',
      userName: json['userName']?.toString() ?? '',
      userEmail: json['userEmail']?.toString() ?? '',
      branchId: json['branchId']?.toString(),
      includeChildren: json['includeChildren'] as bool? ?? true,
      canView: json['canView'] as bool? ?? true,
      canCreate: json['canCreate'] as bool? ?? false,
      canEdit: json['canEdit'] as bool? ?? false,
      canDelete: json['canDelete'] as bool? ?? false,
      isActive: json['isActive'] as bool? ?? true,
      grantedBy: json['grantedBy']?.toString(),
      note: json['note']?.toString(),
      createdAt: json['createdAt'] != null
          ? DateTime.tryParse(json['createdAt'].toString()) ?? DateTime.now()
          : DateTime.now(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'userId': userId,
        'branchId': branchId,
        'includeChildren': includeChildren,
        'canView': canView,
        'canCreate': canCreate,
        'canEdit': canEdit,
        'canDelete': canDelete,
        'isActive': isActive,
        'note': note,
      };
}
