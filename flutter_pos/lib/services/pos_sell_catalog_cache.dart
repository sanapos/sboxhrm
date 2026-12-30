import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_service.dart';
import '../models/pos_product.dart';

// Conditional File I/O — tránh import dart:io trên web (làm crash/spinner forever).
import 'pos_sell_catalog_cache_io.dart'
    if (dart.library.html) 'pos_sell_catalog_cache_web.dart' as cache_io;

class PosSellCatalogSnapshot {
  const PosSellCatalogSnapshot({
    required this.items,
    required this.cachedAt,
    this.catalogVersion,
  });

  final List<PosProduct> items;
  final DateTime cachedAt;
  final DateTime? catalogVersion;

  /// Mốc để hỏi phần thay đổi. Bản lưu chỉ có giờ máy POS, có thể lệch giờ máy chủ nên lùi rộng.
  DateTime get syncedAt => cachedAt.subtract(const Duration(minutes: 10));

  bool get isFresh =>
      DateTime.now().difference(cachedAt) < PosSellCatalogCache.ttl;
}

/// Tăng khi máy chủ trả thêm trường mà bản lưu cũ trên máy thiếu → tải lại danh mục sau khi nâng cấp app.
const _cacheFormat = 2;

/// Payload isolate: decode JSON → danh sách map + version.
class _CatalogDecodeResult {
  const _CatalogDecodeResult({
    required this.itemMaps,
    this.catalogVersionIso,
    this.outdated = false,
  });

  final List<Map<String, dynamic>> itemMaps;
  final String? catalogVersionIso;

  /// Bản lưu của app cũ, thiếu cờ tồn kho / nguyên liệu của thành phần combo: vẫn hiện ngay nhưng phải tải lại.
  final bool outdated;
}

_CatalogDecodeResult _decodeCatalogIsolate(String raw) {
  final root = jsonDecode(raw);
  if (root is! Map) {
    return const _CatalogDecodeResult(itemMaps: []);
  }
  final rawItems = root['items'] as List? ?? [];
  final itemMaps = <Map<String, dynamic>>[];
  for (final e in rawItems) {
    if (e is Map) itemMaps.add(Map<String, dynamic>.from(e));
  }
  final versionRaw = root['catalogVersion'];
  return _CatalogDecodeResult(
    itemMaps: itemMaps,
    catalogVersionIso: versionRaw?.toString(),
    outdated: root['format'] != _cacheFormat,
  );
}

String _encodeCatalogIsolate(Map<String, dynamic> root) => jsonEncode(root);

/// Giữ 1 dòng / productId — cache từng bị ghép trùng khi iOS gọi loadMore page 1.
List<PosProduct> uniquePosProductsById(Iterable<PosProduct> items) {
  final seen = <String>{};
  final out = <PosProduct>[];
  for (final p in items) {
    final id = p.id.trim().toLowerCase();
    if (id.isEmpty || !seen.add(id)) continue;
    out.add(p);
  }
  return out;
}

/// Cache catalog bán hàng theo storeId — hiển thị ngay, sync nền sau TTL.
class PosSellCatalogCache {
  PosSellCatalogCache._();
  static final PosSellCatalogCache instance = PosSellCatalogCache._();

  static const ttl = Duration(minutes: 20);
  static const _metaPrefix = 'pos_sell_catalog_v5_'; // v5 SellerCommissionPercent · // v4 (thêm CommissionPerSession) · v3: đệm + API bán trả trường dịch vụ / gói buổi — bỏ đệm cũ thiếu trường
  static const _diskDebounce = Duration(milliseconds: 700);

  /// Vá tồn sau mỗi hóa đơn (của cả cửa hàng): chỉ ghi đĩa gộp, tối đa 1 lần / 3 phút.
  /// Trước đây mỗi lần bán đều map + jsonEncode lại TOÀN BỘ danh mục (17k món ≈ hàng chục MB).
  static const _patchDiskDelay = Duration(minutes: 3);

  String? _lastStoreId;
  String? _memoryStoreId;
  PosSellCatalogSnapshot? _memory;
  Timer? _diskWriteTimer;
  DateTime? _lastWriteAt;

  /// Giờ máy chủ của lần hỏi phần thay đổi gần nhất cho bản đang ở trong bộ nhớ (lúc lưới món đóng). Nạp bản khác thì bỏ.
  DateTime? patchedAt;

  /// Dấu của bản đang ở trong bộ nhớ: đổi mỗi lần có số mới từ máy chủ, không đổi khi máy này tự trừ.
  String get mark => '${_memoryStoreId ?? ''} ${patchedAt ?? _memory?.syncedAt ?? ''}';
  int _diskWriteGen = 0;

  /// Store gần nhất đã đọc/ghi cache — dùng patch tồn khi lưới bán chưa mount.
  String? get lastStoreId => _lastStoreId;

  /// Decode sẵn catalog lúc đang xem sơ đồ — lần mở lưới không jsonDecode lại.
  Future<void> warmup(String storeId) async {
    await read(storeId);
  }

  /// Tồn trong danh mục là tồn của chi nhánh đang bán → mỗi chi nhánh một bản đệm. Trước đây dùng chung: đổi chi nhánh
  /// vẫn hiện tồn chi nhánh cũ (chỉ đồng bộ hàng có thay đổi nên có thể sai hàng giờ).
  static String _key(String storeId) {
    final b = ApiService.currentBranchId ?? '';
    return storeId.isEmpty || b.isEmpty || b == 'all' || storeId.contains('__b_') ? storeId : '${storeId}__b_$b';
  }

  static const _groupPrefix = 'pos_sell_groups_v1_';
  String? _groupStoreId;
  List<PosCatalogItem> _groups = const [];

  /// Nhóm hàng đã lưu trên máy: lưới món xếp đúng thứ tự thực đơn ngay lúc mở và lúc mất mạng vẫn có thanh nhóm. Trước
  /// đây đợi mạng: món hiện theo tên rồi nhảy sang chỗ khác khi nhóm tải về, bấm đúng lúc đó là trúng món khác.
  List<PosCatalogItem> groupsOf(String storeId) => _groupStoreId == storeId ? _groups : const [];

  Future<void> saveGroups(String storeId, List<PosCatalogItem> groups) async {
    if (storeId.isEmpty) return;
    _groupStoreId = storeId;
    _groups = List.unmodifiable(groups);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('$_groupPrefix$storeId', jsonEncode([
        for (final g in groups) {'id': g.id, 'name': g.name, 'parentId': g.parentId, 'sortOrder': g.sortOrder, 'productCount': g.productCount},
      ]));
    } catch (_) {}
  }

  Future<void> _loadGroups(String storeId) async {
    if (_groupStoreId == storeId) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('$_groupPrefix$storeId');
      final saved = raw == null ? null : [for (final e in jsonDecode(raw) as List) PosCatalogItem.fromJson(Map<String, dynamic>.from(e as Map))];
      if (_groupStoreId == storeId) return; // vừa tải xong từ máy chủ
      _groupStoreId = storeId;
      _groups = saved ?? const [];
    } catch (_) {}
  }

  Future<PosSellCatalogSnapshot?> read(String storeId) async {
    if (storeId.isEmpty) return null;
    final store = storeId.split('__b_').first;
    if (_groupStoreId != store) await _loadGroups(store);
    storeId = _key(storeId);
    if (_memory != null && _memoryStoreId == storeId) {
      final unique = uniquePosProductsById(_memory!.items);
      if (unique.length != _memory!.items.length) {
        _memory = PosSellCatalogSnapshot(
          items: unique,
          cachedAt: _memory!.cachedAt,
          catalogVersion: _memory!.catalogVersion,
        );
        _scheduleDiskWrite(storeId);
      }
      return _memory;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final metaKey = '$_metaPrefix$storeId';
      final cachedAtMs = prefs.getInt('${metaKey}_at');
      if (cachedAtMs == null) return null;

      final raw = await cache_io.readCatalogJson(storeId);
      if (raw == null || raw.isEmpty) return null;

      final decoded = await compute(_decodeCatalogIsolate, raw);
      final items = <PosProduct>[];
      for (final e in decoded.itemMaps) {
        try {
          items.add(PosProduct.fromJson(e));
        } catch (_) {}
      }
      if (items.isEmpty) return null;
      final unique = uniquePosProductsById(items);

      DateTime? catalogVersion;
      if (decoded.catalogVersionIso != null) {
        catalogVersion = DateTime.tryParse(decoded.catalogVersionIso!);
      }
      _lastStoreId = storeId;
      _memoryStoreId = storeId;
      patchedAt = null;
      _memory = PosSellCatalogSnapshot(
        items: unique,
        cachedAt: DateTime.fromMillisecondsSinceEpoch(decoded.outdated ? 0 : cachedAtMs),
        catalogVersion: catalogVersion,
      );
      if (unique.length != items.length) {
        _scheduleDiskWrite(storeId);
      }
      return _memory;
    } catch (_) {
      return null;
    }
  }

  Future<bool> shouldSync(String storeId) async {
    final snap = await read(storeId);
    if (snap == null) return true;
    return !snap.isFresh;
  }

  /// Cập nhật memory + ghi đĩa (debounce) — không chặn UI.
  Future<void> write(
    String storeId, {
    required List<PosProduct> items,
    DateTime? catalogVersion,
  }) async {
    if (storeId.isEmpty) return;
    storeId = _key(storeId);
    _lastStoreId = storeId;
    _memoryStoreId = storeId;
    patchedAt = null;
    // Hai lần nhận số mới trong cùng một nhịp đồng hồ vẫn phải ra hai [mark] khác nhau, kẻo phần máy chủ đã trừ bị trừ thêm lần nữa.
    var now = DateTime.now();
    final last = _lastWriteAt;
    if (last != null && !now.isAfter(last) && last.difference(now) < const Duration(seconds: 1)) {
      now = last.add(const Duration(milliseconds: 1));
    }
    _lastWriteAt = now;
    _memory = PosSellCatalogSnapshot(
      items: uniquePosProductsById(items),
      cachedAt: now,
      catalogVersion: catalogVersion ?? _memory?.catalogVersion,
    );
    _scheduleDiskWrite(storeId);
  }

  /// Patch tồn theo productId — không map toàn bộ catalog khi không cần.
  /// [productIds] null = hỏi [patch] từng món, món nào [patch] trả lại chính nó thì không đổi. [save] = ghi xuống máy ngay.
  void patchMemoryProducts(
    String storeId,
    Set<String>? productIds,
    PosProduct Function(PosProduct product) patch, {
    bool save = false,
  }) {
    storeId = _key(storeId);
    if (storeId.isEmpty ||
        productIds?.isEmpty == true ||
        _memory == null ||
        _memoryStoreId != storeId) {
      return;
    }
    final items = _memory!.items;
    var changed = false;
    final next = List<PosProduct>.from(items);
    for (var i = 0; i < next.length; i++) {
      if (productIds != null && !productIds.contains(next[i].id)) continue;
      final item = patch(next[i]);
      if (identical(item, next[i])) continue;
      next[i] = item;
      changed = true;
    }
    if (!changed) return;
    _memory = PosSellCatalogSnapshot(
      items: next,
      cachedAt: _memory!.cachedAt,
      catalogVersion: _memory!.catalogVersion,
    );
    save ? _scheduleDiskWrite(storeId) : _scheduleLazyDiskWrite(storeId);
  }

  /// Đã có lệnh ghi đang chờ → để nó ghi (đọc [_memory] mới nhất lúc chạy), không dời lịch.
  void _scheduleLazyDiskWrite(String storeId) {
    if (_diskWriteTimer?.isActive == true) return;
    final gen = ++_diskWriteGen;
    _diskWriteTimer = Timer(_patchDiskDelay, () {
      unawaited(_flushDisk(storeId, gen));
    });
  }

  void _scheduleDiskWrite(String storeId) {
    _diskWriteTimer?.cancel();
    final gen = ++_diskWriteGen;
    _diskWriteTimer = Timer(_diskDebounce, () {
      unawaited(_flushDisk(storeId, gen));
    });
  }

  Future<void> _flushDisk(String storeId, int gen) async {
    if (gen != _diskWriteGen) return;
    final snap = _memory;
    if (snap == null || _memoryStoreId != storeId) return;
    try {
      final itemMaps = snap.items.map((p) => p.toSellCacheJson()).toList();
      final payload = await compute(_encodeCatalogIsolate, {
        'format': _cacheFormat,
        'catalogVersion': snap.catalogVersion?.toUtc().toIso8601String(),
        'items': itemMaps,
      });
      if (gen != _diskWriteGen) return;
      await cache_io.writeCatalogJson(storeId, payload);

      final prefs = await SharedPreferences.getInstance();
      final metaKey = '$_metaPrefix$storeId';
      await prefs.setInt('${metaKey}_at', snap.cachedAt.millisecondsSinceEpoch);
      if (snap.catalogVersion != null) {
        await prefs.setString(
          '${metaKey}_ver',
          snap.catalogVersion!.toUtc().toIso8601String(),
        );
      }
    } catch (_) {
      // Cache thất bại không được chặn UI catalog.
    }
  }

  Future<void> invalidate(String storeId) async {
    if (storeId.isEmpty) return;
    storeId = _key(storeId);
    try {
      _diskWriteTimer?.cancel();
      _diskWriteGen++;
      final prefs = await SharedPreferences.getInstance();
      final metaKey = '$_metaPrefix$storeId';
      await prefs.remove('${metaKey}_at');
      await prefs.remove('${metaKey}_ver');
      await cache_io.deleteCatalogJson(storeId);
      if (_lastStoreId == storeId) _lastStoreId = null;
      if (_memoryStoreId == storeId) {
        _memoryStoreId = null;
        _memory = null;
      }
    } catch (_) {}
  }

  Future<void> invalidateLast() async {
    if (_lastStoreId != null && _lastStoreId!.isNotEmpty) {
      await invalidate(_lastStoreId!);
    }
  }
}
