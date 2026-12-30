import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../l10n/app_tr.dart';
import 'pos/pos_theme.dart';

import '../theme/sbox_tokens.dart';
/// Trạng thái mở sẵn của khung «Tổng quan & bộ lọc» ở các trang danh sách nhân sự. Điện thoại thì thu gọn:
/// mở sẵn là các ô số và bộ lọc chiếm hơn nửa màn, vào trang chỉ thấy được một tên nhân viên.
bool get hrmOverviewDefaultOpen {
  final views = WidgetsBinding.instance.platformDispatcher.views;
  if (views.isEmpty) return true;
  final v = views.first;
  return v.physicalSize.shortestSide / v.devicePixelRatio >= 600;
}

/// Tên kỳ đang lọc, để dòng tóm tắt lúc khung thu gọn vẫn cho biết danh sách đang xem khoảng nào.
String hrmTimePresetLabel(String preset, {DateTime? from, DateTime? to}) {
  switch (preset) {
    case 'today':
      return 'Hôm nay';
    case 'yesterday':
      return 'Hôm qua';
    case 'this_week':
      return 'Tuần này';
    case 'last_week':
      return 'Tuần trước';
    case 'this_month':
      return 'Tháng này';
    case 'last_month':
      return 'Tháng trước';
    case 'all':
      return 'Tất cả thời gian';
  }
  if (from == null) return 'Tùy chọn';
  final f = DateFormat('dd/MM');
  return to == null ? f.format(from) : '${f.format(from)} – ${f.format(to)}';
}

/// Dòng tóm tắt khi khung thu gọn: các phần có nội dung, cách nhau bằng « · ».
String hrmOverviewSummary(List<String?> parts) => [
      for (final p in parts)
        if (p != null && p.trim().isNotEmpty) tr(p),
    ].join(' · ');

/// Thanh «Tổng quan & bộ lọc» — bấm để ẩn/hiện. [subtitle] hiện khi đang thu.
class HrmCollapsibleOverview extends StatelessWidget {
  const HrmCollapsibleOverview({
    super.key,
    required this.expanded,
    required this.onToggle,
    required this.child,
    this.title = 'Tổng quan & bộ lọc',
    this.subtitle,
    this.trailing,
    this.showHeader = true,
  });

  /// false: chỉ hiện nội dung (vd điện thoại, bộ lọc ngắn — không cần thanh gập / mở).
  final bool showHeader;
  final bool expanded;
  final VoidCallback onToggle;
  final Widget child;
  final String title;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    if (!showHeader) return child;
    final accent = PosTheme.kiotBlue;
    // Điện thoại xoay ngang: mở ra là chiếm trọn màn, che hết danh sách → giới hạn chiều cao và cho cuộn.
    final screen = MediaQuery.sizeOf(context).height;
    final low = screen < 500;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          // BOSS: thẻ trắng trên nền ngà, không thành dải xám.
          color: SboxColors.isBoss ? SboxColors.white : accent.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            onTap: onToggle,
            borderRadius: BorderRadius.circular(10),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  Icon(Icons.analytics_outlined, size: 16, color: accent),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          tr(title),
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                            color: accent,
                          ),
                        ),
                        if (!expanded &&
                            subtitle != null &&
                            subtitle!.trim().isNotEmpty)
                          Text(
                            tr(subtitle!),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11,
                              color: SboxColors.slate500,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (trailing != null) ...[
                    trailing!,
                    const SizedBox(width: 4),
                  ],
                  Icon(
                    expanded ? Icons.expand_less : Icons.expand_more,
                    size: 20,
                    color: accent,
                  ),
                ],
              ),
            ),
          ),
        ),
        if (expanded) ...[
          const SizedBox(height: 8),
          // Cùng cấu trúc ở mọi cỡ: xoay máy không làm mất chữ đang gõ trong ô lọc.
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: low ? screen * 0.25 : double.infinity),
            child: SingleChildScrollView(
              primary: false,
              clipBehavior: low ? Clip.hardEdge : Clip.none,
              child: child,
            ),
          ),
        ],
      ],
    );
  }
}
