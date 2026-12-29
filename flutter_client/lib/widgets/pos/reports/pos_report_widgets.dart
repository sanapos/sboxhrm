import '../../export_file_icon.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import '../../../utils/pos_payment_label.dart';
import 'package:flutter/rendering.dart';
import 'package:provider/provider.dart';
import '../../../providers/permission_provider.dart';
import 'package:intl/intl.dart';

import '../../../utils/api_datetime.dart';
import '../../../utils/media_query_safe_padding.dart';
import '../../../utils/pos_kiot_time_range.dart';
import '../../../providers/auth_provider.dart';
import '../../../utils/excel_report_builder.dart';
import '../../../utils/report_screen_helpers.dart';
import '../pos_list_filters.dart';
import '../pos_mobile_widgets.dart';
import '../pos_theme.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../../theme/sbox_tokens.dart';
const _kiotBlue = PosTheme.kiotBlue;
const _ink = Color(0xFF2B3437);
const _muted = SboxColors.slate600;
const _hint = Color(0xFF8A9199);
const _pageBg = (SboxColors.posApp ? SboxColors.page : SboxColors.isBoss ? SboxColors.page : Color(0xFFF1F4F6));
const _rose = Color(0xFFB42318);
const _teal = (SboxColors.posApp ? SboxColors.brand600 : SboxColors.isBoss ? SboxColors.brand500 : Color(0xFF0F766E));
const _cogs = Color(0xFFCA8A04);

final _dotFmt = NumberFormat('#,##0', 'vi_VN');

String posReportMoneyOf(num value, [NumberFormat? fmt]) {
  if (fmt != null && value.abs() < 1000000) return fmt.format(value);
  return posReportMoney(value);
}

/// Rút gọn tiền trên T1: `363.642.719` → `363,6 tr` để không vỡ hàng.
String posReportMoney(num value) {
  final v = value.toDouble();
  final sign = v < 0 ? '-' : '';
  final abs = v.abs();
  if (abs >= 1000000000) {
    final n = abs / 1000000000;
    return tr('$sign${_oneDec(n)} tỷ');
  }
  if (abs >= 1000000) {
    final n = abs / 1000000;
    return tr('$sign${_oneDec(n)} tr');
  }
  return '$sign${_dotFmt.format(abs.round())}';
}

/// Trục Y «đẹp»: bước 1/2/5×10ⁿ, min/max làm tròn ra bội số bước — ~4 vạch lưới,
/// không còn nhãn đỉnh lẻ («211k» đè «200k») hay lưới dày đặc khi chỉ 1 điểm.
({double min, double max, double step}) posReportNiceAxis(
  double minV,
  double maxV, {
  int ticks = 4,
}) {
  var lo = minV < 0 ? minV : 0.0;
  var hi = maxV > 0 ? maxV : 0.0;
  if (hi - lo <= 0) hi = lo + 1000;
  final raw = (hi - lo) / ticks;
  var mag = 1.0;
  while (mag * 10 <= raw) {
    mag *= 10;
  }
  final norm = raw / mag;
  final step = (norm <= 1 ? 1 : norm <= 2 ? 2 : norm <= 5 ? 5 : 10) * mag;
  lo = (lo / step).floorToDouble() * step;
  hi = (hi / step).ceilToDouble() * step;
  if (hi <= maxV) hi += step;
  return (min: lo, max: hi, step: step);
}

String posReportAxis(double v) {
  final sign = v < 0 ? '-' : '';
  final abs = v.abs();
  if (abs >= 1000000000) {
    return '$sign${_oneDec(abs / 1000000000)}tỷ';
  }
  if (abs >= 1000000) {
    return '$sign${_oneDec(abs / 1000000)}tr';
  }
  if (abs >= 1000) {
    return '$sign${(abs / 1000).toStringAsFixed(0)}k';
  }
  return '$sign${abs.toStringAsFixed(0)}';
}

String _oneDec(double n) {
  if (n >= 100) return n.toStringAsFixed(0);
  final s = n.toStringAsFixed(n >= 10 ? 1 : 1);
  return s.replaceAll('.', ',').replaceAll(RegExp(r',0$'), '');
}

Color posReportSignedColor(num value, {Color positive = _ink}) {
  return value < 0 ? _rose : positive;
}

/// Số tiền 1 dòng, tự co để không tràn / vỡ glyph.
class PosReportMoneyLabel extends StatelessWidget {
  const PosReportMoneyLabel(
    this.value, {
    super.key,
    this.prefix = '',
    this.color,
    this.fontSize = 13,
    this.fontWeight = FontWeight.w700,
    this.align = Alignment.centerRight,
    this.maxWidth = 120,
    this.format,
    this.full = false,
  });

  final num value;
  final String prefix;
  final Color? color;
  final double fontSize;
  final FontWeight fontWeight;
  final Alignment align;
  final double maxWidth;
  final NumberFormat? format;
  /// Đủ chỗ (màn rộng): hiện số đầy đủ thay vì «1,4 tr» — cùng danh sách không lẫn 2 kiểu.
  final bool full;

  @override
  Widget build(BuildContext context) {
    final f = format;
    final text = '$prefix${full && f != null ? f.format(value) : posReportMoneyOf(value, f)}';
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: full ? maxWidth + 80 : maxWidth),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: align,
        child: Text(
          text,
          maxLines: 1,
          softWrap: false,
          style: TextStyle(
            fontSize: fontSize,
            fontWeight: fontWeight,
            color: color ?? posReportSignedColor(value),
            height: 1.15,
            letterSpacing: -0.2,
          ),
        ),
      ),
    );
  }
}

class PosReportEmpty extends StatelessWidget {
  const PosReportEmpty({
    super.key,
    this.message = 'Chưa có dữ liệu',
    this.height = 40,
  });

  final String message;
  final double height;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      child: Center(
        child: Text(
          tr(message),
          textAlign: TextAlign.center,
          style: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: _hint,
            height: 1.3,
          ),
        ),
      ),
    );
  }
}

/// Khung màn báo cáo mobile kiểu KiotViet.
class PosReportMobileScaffold extends StatelessWidget {
  const PosReportMobileScaffold({
    super.key,
    required this.title,
    required this.time,
    required this.onTimeChanged,
    required this.body,
    this.onFilterTap,
    this.onRefresh,
    this.showTimeFilter = true,
    this.filterBar,
    this.onExportExcel,
    this.onExportPng,
    this.pngKey,
    this.exportModule,
  });

  final String title;
  final PosKiotTimeFilterState time;
  final ValueChanged<PosKiotTimeFilterState> onTimeChanged;
  final Widget body;
  final VoidCallback? onFilterTap;
  final Future<void> Function()? onRefresh;
  final bool showTimeFilter;
  final Widget? filterBar;
  final VoidCallback? onExportExcel;
  final VoidCallback? onExportPng;
  final GlobalKey? pngKey;

  /// Mã chức năng để kiểm quyền Xuất (không có quyền → ẩn nút xuất Excel / PNG).
  final String? exportModule;

  @override
  Widget build(BuildContext context) {
    var canExport = true;
    if (exportModule != null) {
      try {
        canExport = Provider.of<PermissionProvider>(context).canExport(exportModule);
      } on ProviderNotFoundException {
        canExport = true; // màn nhúng / test không có PermissionProvider — giữ như cũ
      }
    }
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final timeChip = PosTimeRangeChip(state: time, onChanged: onTimeChanged);
    Widget action(String tip, IconData icon, VoidCallback? onTap) => IconButton(
          tooltip: tr(tip),
          icon: Icon(icon, color: SboxColors.isBoss ? SboxColors.onBar : _muted, size: 22),
          onPressed: onTap,
        );
    // Xuất: icon tệp Excel / PNG (màn hẹp chỉ icon, màn rộng kèm chữ ngắn).
    Widget exportAction(ExportFileKind kind, String tip, VoidCallback? onTap) => narrow
        ? IconButton(tooltip: tr(tip), icon: ExportFileIcon(kind, size: 24), onPressed: onTap)
        : Padding(
            padding: const EdgeInsets.only(left: 4),
            child: ExportFileButton(kind: kind, tooltip: tr(tip), onPressed: onTap),
          );
    // Một hàng (desktop): ← Tiêu đề · Thời gian ▾ · PNG · Excel · Lọc — thay khối chọn kỳ 3 dòng cũ.
    final header = Material(
      color: SboxColors.bar,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ColoredBox(
            color: SboxColors.bar,
            child: SizedBox(
            height: SboxColors.barHeight,
            child: Row(
              children: [
                IconButton(
                  icon: const Icon(Icons.arrow_back, color: SboxColors.isBoss ? SboxColors.onBar : _ink),
                  onPressed: () => Navigator.maybePop(context),
                ),
                Expanded(
                  child: Text(
                    tr(title),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: SboxColors.isBoss ? SboxColors.onBar : _ink,
                      letterSpacing: -0.3,
                    ),
                  ),
                ),
                if (showTimeFilter && !narrow) ...[timeChip, const SizedBox(width: 8)],
                if (onExportPng != null && canExport) exportAction(ExportFileKind.png, 'Xuất PNG', onExportPng),
                if (onExportExcel != null && canExport) exportAction(ExportFileKind.excel, 'Xuất Excel', onExportExcel),
                if (onFilterTap != null) action('Bộ lọc', Icons.filter_alt_outlined, onFilterTap),
                const SizedBox(width: 8),
              ],
            ),
          ),
          ),
                    if (showTimeFilter && narrow)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              child: Align(alignment: Alignment.centerLeft, child: timeChip),
            ),
          if (filterBar != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              child: filterBar,
            ),
          if (!SboxColors.isBoss) const Divider(height: 1, color: SboxColors.slate200),
        ],
      ),
    );
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.05,
      child: ColoredBox(
        color: _pageBg,
        child: Column(
          children: [
            posNeedsTopSafeArea(context)
                ? withFallbackTopInset(
                    context,
                    SafeArea(bottom: false, child: header),
                  )
                : withFallbackTopInset(context, header),
            Expanded(
              // ListTile / InkWell trong báo cáo cần Material phía trên — thiếu thì lỗi
              // «Null check operator» khi vẽ (vd mục «Theo hàng / dịch vụ» của Hoa hồng NV).
              child: Material(
                type: MaterialType.transparency,
                child: DefaultTextStyle(
                // Lấy font của app (Be Vietnam) từ theme — thiếu thì chữ ngoài thẻ (khung kết luận, ô chỉ số…)
                // rơi về font hệ thống.
                style: TextStyle(
                  fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
                  fontFamilyFallback: Theme.of(context).textTheme.bodyMedium?.fontFamilyFallback,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: _ink,
                  height: 1.25,
                  letterSpacing: -0.1,
                ),
                child: RefreshIndicator(
                  color: _kiotBlue,
                  onRefresh: onRefresh ?? () async {},
                  child: pngKey == null
                      ? body
                      : PosReportPngCapture(
                          pngKey: pngKey!,
                          title: title,
                          periodLabel: showTimeFilter ? time.exportLabel : null,
                          child: body,
                        ),
                ),
              ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class PosReportCard extends StatelessWidget {
  const PosReportCard({
    super.key,
    required this.title,
    required this.child,
    this.trailing,
    this.subtitle,
    this.onTap,
  });

  final String title;
  final String? subtitle;
  final Widget child;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: PosTheme.mobileCardDecoration(),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          tr(title),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: _ink,
                            letterSpacing: -0.2,
                          ),
                        ),
                        if (subtitle != null)
                          Text(
                            tr(subtitle!),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12,
                              color: _muted,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (trailing != null) trailing!,
                ],
              ),
              const SizedBox(height: 12),
              child,
            ],
          ),
        ),
      ),
    );
  }
}

class PosReportChipBar extends StatelessWidget {
  const PosReportChipBar({
    super.key,
    required this.labels,
    required this.selected,
    required this.onSelected,
  });

  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        for (var i = 0; i < labels.length; i++)
          Material(
            color: selected == i
                ? _kiotBlue.withOpacity(0.12)
                : const Color(0xFFF3F5F7),
            borderRadius: BorderRadius.circular(14),
            child: InkWell(
              onTap: () => onSelected(i),
              borderRadius: BorderRadius.circular(14),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: Text(
                  trLabel(labels[i]),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight:
                        selected == i ? FontWeight.w600 : FontWeight.w500,
                    color: selected == i ? _kiotBlue : _muted,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Thanh xếp hạng có progress bar (top hàng / nhân viên).
class PosReportRankList extends StatelessWidget {
  const PosReportRankList({
    super.key,
    required this.items,
    required this.labelOf,
    required this.valueOf,
    this.moneyFmt,
    this.allowNegative = false,
    this.onItemTap,
  });

  final List<Map<String, dynamic>> items;
  /// Hiện nguyên văn: nơi gọi dịch phần chữ của app, giữ tên món / tên người.
  final String Function(Map<String, dynamic>) labelOf;
  final double Function(Map<String, dynamic>) valueOf;
  final NumberFormat? moneyFmt;
  final bool allowNegative;
  final void Function(Map<String, dynamic> item)? onItemTap;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) {
      return const PosReportEmpty();
    }
    final maxVal = items
        .map(valueOf)
        .map((v) => allowNegative ? v.abs() : v.clamp(0.0, double.infinity))
        .fold<double>(0, (a, b) => a > b ? a : b);

    return Column(
      children: [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) const SizedBox(height: 10),
          _RankRow(
            label: labelOf(items[i]),
            value: valueOf(items[i]),
            maxValue: maxVal <= 0 ? 1 : maxVal,
            moneyFmt: moneyFmt,
            onTap: onItemTap == null ? null : () => onItemTap!(items[i]),
          ),
        ],
      ],
    );
  }
}

class _RankRow extends StatelessWidget {
  const _RankRow({
    required this.label,
    required this.value,
    required this.maxValue,
    this.moneyFmt,
    this.onTap,
  });

  final String label;
  final double value;
  final double maxValue;
  final NumberFormat? moneyFmt;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final ratio = (value.abs() / maxValue).clamp(0.0, 1.0);
    final barColor = value < 0 ? const Color(0xFFE4A0A0) : _kiotBlue.withOpacity(0.35);
    final row = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(builder: (context, c) => Row(
          children: [
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 13,
                  color: _ink,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            const SizedBox(width: 8),
            PosReportMoneyLabel(
              value,
              format: moneyFmt,
              color: value < 0 ? _rose : _ink,
              fontSize: 13,
              full: c.maxWidth >= 560,
            ),
            if (onTap != null)
              const Padding(
                padding: EdgeInsets.only(left: 2),
                child: Icon(Icons.chevron_right, size: 18, color: _hint),
              ),
          ],
        )),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: LinearProgressIndicator(
            value: ratio,
            minHeight: 4,
            backgroundColor: (SboxColors.posApp ? SboxColors.page : Color(0xFFEEF1F4)),
            color: barColor,
          ),
        ),
      ],
    );
    if (onTap == null) return row;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: row,
      ),
    );
  }
}

class PosReportInventoryBanner extends StatelessWidget {
  const PosReportInventoryBanner({
    super.key,
    required this.inventoryValue,
    required this.productCount,
    this.moneyFmt,
  });

  final double inventoryValue;
  final int productCount;
  final NumberFormat? moneyFmt;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: _kiotBlue,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            tr('Tồn kho'),
            style: TextStyle(
              color: Colors.white.withOpacity(0.85),
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 2),
          SizedBox(
            width: double.infinity,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                posReportMoneyOf(inventoryValue, moneyFmt),
                maxLines: 1,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.4,
                ),
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            tr('$productCount sản phẩm'),
            style: TextStyle(
              color: Colors.white.withOpacity(0.88),
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }
}

class PosReportBarChart extends StatelessWidget {
  const PosReportBarChart({
    super.key,
    required this.points,
    this.height = 180,
    this.maxLabels,
  });

  final List<({DateTime date, double value})> points;
  final double height;
  /// Nhiều ngày (vd 30) → chỉ ghi nhãn cách quãng để không đè chữ. null = nhãn mọi cột.
  final int? maxLabels;

  @override
  Widget build(BuildContext context) {
    if (points.isEmpty) {
      return PosReportEmpty(height: height);
    }
    final fmt = DateFormat('dd/MM', 'vi_VN');
    final values = points.map((p) => p.value).toList();
    final minY = values.reduce((a, b) => a < b ? a : b);
    final maxY = values.reduce((a, b) => a > b ? a : b);
    final axis = posReportNiceAxis(minY, maxY);

    return SizedBox(
      height: height,
      child: BarChart(
        BarChartData(
          alignment: BarChartAlignment.spaceAround,
          minY: axis.min,
          maxY: axis.max,
          gridData: FlGridData(
            show: true,
            drawVerticalLine: false,
            horizontalInterval: axis.step,
            getDrawingHorizontalLine: (_) => const FlLine(
              color: Color(0xFFE8ECF0),
              strokeWidth: 1,
            ),
          ),
          titlesData: FlTitlesData(
            leftTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 48,
                interval: axis.step,
                getTitlesWidget: (v, _) => Text(
                  tr(posReportAxis(v)),
                  textAlign: TextAlign.right,
                  style: const TextStyle(fontSize: 10, color: _hint, height: 1),
                ),
              ),
            ),
            bottomTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                getTitlesWidget: (v, meta) {
                  final i = v.toInt();
                  if (i < 0 || i >= points.length) return const SizedBox.shrink();
                  final step = maxLabels == null ? 1 : (points.length / maxLabels!).ceil().clamp(1, points.length);
                  if ((points.length - 1 - i) % step != 0) return const SizedBox.shrink();
                  return Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      fmt.format(points[i].date),
                      style: const TextStyle(fontSize: 9, color: _hint),
                    ),
                  );
                },
              ),
            ),
            rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
            topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
          ),
          borderData: FlBorderData(show: false),
          barGroups: [
            for (var i = 0; i < points.length; i++)
              BarChartGroupData(
                x: i,
                barRods: [
                  BarChartRodData(
                    toY: points[i].value,
                    color: points[i].value < 0
                        ? const Color(0xFFE4A0A0)
                        : _kiotBlue,
                    width: points.length <= 7 ? 22 : 12,
                    borderRadius:
                        const BorderRadius.vertical(top: Radius.circular(3)),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class PosReportMultiLineChart extends StatelessWidget {
  const PosReportMultiLineChart({
    super.key,
    required this.points,
    this.height = 200,
  });

  final List<({DateTime date, double revenue, double cogs, double profit})>
      points;
  final double height;

  @override
  Widget build(BuildContext context) {
    if (points.isEmpty) {
      return PosReportEmpty(height: height);
    }
    final allVals = points.expand((p) => [p.revenue, p.cogs, p.profit]).toList();
    final minY = allVals.reduce((a, b) => a < b ? a : b);
    final maxY = allVals.reduce((a, b) => a > b ? a : b);
    final axis = posReportNiceAxis(minY, maxY);

    List<FlSpot> spots(List<double> vals) =>
        [for (var i = 0; i < vals.length; i++) FlSpot(i.toDouble(), vals[i])];

    return SizedBox(
      height: height,
      child: LineChart(
        LineChartData(
          minY: axis.min,
          maxY: axis.max,
          gridData: FlGridData(
            show: true,
            drawVerticalLine: false,
            horizontalInterval: axis.step,
            getDrawingHorizontalLine: (_) => const FlLine(
              color: Color(0xFFE8ECF0),
              strokeWidth: 1,
            ),
          ),
          titlesData: FlTitlesData(
            leftTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 48,
                interval: axis.step,
                getTitlesWidget: (v, _) => Text(
                  tr(posReportAxis(v)),
                  textAlign: TextAlign.right,
                  style: const TextStyle(fontSize: 10, color: _hint, height: 1),
                ),
              ),
            ),
            bottomTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                getTitlesWidget: (v, _) {
                  final i = v.toInt();
                  if (i < 0 || i >= points.length) return const SizedBox.shrink();
                  return Text(
                    DateFormat('dd/MM').format(points[i].date),
                    style: const TextStyle(fontSize: 9, color: _hint),
                  );
                },
              ),
            ),
            rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
            topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
          ),
          borderData: FlBorderData(show: false),
          lineBarsData: [
            LineChartBarData(
              spots: spots(points.map((p) => p.revenue).toList()),
              isCurved: true,
              color: _teal,
              barWidth: 2,
              dotData: const FlDotData(show: false),
            ),
            LineChartBarData(
              spots: spots(points.map((p) => p.profit).toList()),
              isCurved: true,
              color: _kiotBlue,
              barWidth: 2,
              dotData: const FlDotData(show: false),
            ),
            LineChartBarData(
              spots: spots(points.map((p) => p.cogs).toList()),
              isCurved: true,
              color: _cogs,
              barWidth: 2,
              dotData: const FlDotData(show: false),
            ),
          ],
        ),
      ),
    );
  }
}

class PosReportDonut extends StatelessWidget {
  const PosReportDonut({
    super.key,
    required this.total,
    required this.slices,
    this.size = 160,
    this.moneyFmt,
  });

  final double total;
  final List<({String label, double value, Color color})> slices;
  final double size;
  final NumberFormat? moneyFmt;

  @override
  Widget build(BuildContext context) {
    if (total <= 0 || slices.isEmpty) {
      return PosReportEmpty(height: size);
    }
    return SizedBox(
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          PieChart(
            PieChartData(
              sectionsSpace: 2,
              centerSpaceRadius: size * 0.32,
              sections: [
                for (final s in slices)
                  PieChartSectionData(
                    value: s.value.clamp(0.0, double.infinity),
                    color: s.color,
                    radius: size * 0.22,
                    showTitle: false,
                  ),
              ],
            ),
          ),
          SizedBox(
            width: size * 0.52,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  tr('Tổng'),
                  style: const TextStyle(fontSize: 11, color: _hint),
                ),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    posReportMoneyOf(total, moneyFmt),
                    maxLines: 1,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: _ink,
                      letterSpacing: -0.2,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class PosReportMetricTiles extends StatelessWidget {
  const PosReportMetricTiles({
    super.key,
    required this.tiles,
    this.moneyFmt,
    this.onTileTap,
  });

  final List<({String label, double value, Color color})> tiles;
  final NumberFormat? moneyFmt;
  final void Function(int index)? onTileTap;

  @override
  Widget build(BuildContext context) {
    // Màn rộng: số đầy đủ ở mọi ô (FittedBox vẫn thu nhỏ nếu thiếu chỗ) — trước đây cùng hàng
    // lẫn «77.677» với «1,5 tr».
    final fmt = moneyFmt;
    final full = fmt != null && MediaQuery.sizeOf(context).width >= 900;
    return Row(
      children: [
        for (var i = 0; i < tiles.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: onTileTap == null ? null : () => onTileTap!(i),
                borderRadius: BorderRadius.circular(10),
                // Viền trái màu nhấn + viền xám: Flutter không cho borderRadius với viền khác màu
                // → bo góc bằng ClipRRect.
                child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Container(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
              decoration: BoxDecoration(
                color: (SboxColors.posApp ? SboxColors.page : Color(0xFFF7F9FB)),
                border: Border(
                  left: BorderSide(color: tiles[i].color, width: 3),
                  top: const BorderSide(color: Color(0xFFE8ECF0)),
                  right: const BorderSide(color: Color(0xFFE8ECF0)),
                  bottom: const BorderSide(color: Color(0xFFE8ECF0)),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    tr(tiles[i].label),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                      color: _muted,
                    ),
                  ),
                  const SizedBox(height: 4),
                  SizedBox(
                    width: double.infinity,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                              full ? fmt!.format(tiles[i].value) : posReportMoneyOf(tiles[i].value, fmt),
                        maxLines: 1,
                        softWrap: false,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: _ink,
                          height: 1.15,
                          letterSpacing: -0.2,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
                ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class PosReportBranchFooter extends StatelessWidget {
  const PosReportBranchFooter({super.key, required this.branchName});

  final String branchName;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: (SboxColors.posApp ? SboxColors.page : Color(0xFFF7F9FB)),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFE8ECF0)),
      ),
      child: Row(
        children: [
          const Icon(Icons.check_circle, color: _kiotBlue, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              tr(branchName.isEmpty ? 'Chi nhánh' : branchName),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: _ink,
              ),
            ),
          ),
          const Icon(Icons.keyboard_arrow_up, color: _hint, size: 20),
        ],
      ),
    );
  }
}

/// Dòng báo cáo có thể bấm để mở phiếu / danh sách.
class PosReportNavRow extends StatelessWidget {
  const PosReportNavRow({super.key, required this.child, this.onTap});

  final Widget child;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    if (onTap == null) return child;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Row(
          children: [
            Expanded(child: child),
            const Icon(Icons.chevron_right, size: 18, color: _hint),
          ],
        ),
      ),
    );
  }
}

/// Danh sách hóa đơn gốc trong báo cáo — bấm dòng mở phiếu.
class PosReportInvoiceList extends StatelessWidget {
  const PosReportInvoiceList({
    super.key,
    required this.items,
    required this.moneyFmt,
    required this.onOpen,
    this.total,
    this.onSeeAll,
    this.emptyLabel = 'Chưa có hóa đơn trong kỳ',
  });

  final List<Map<String, dynamic>> items;
  final NumberFormat moneyFmt;
  final void Function(Map<String, dynamic> row) onOpen;
  final int? total;
  final VoidCallback? onSeeAll;
  final String emptyLabel;

  static final _dt = DateFormat('dd/MM HH:mm', 'vi_VN');

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) {
      return PosReportEmpty(message: emptyLabel);
    }
    final shown = total != null && total! > items.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) const Divider(height: 12),
          _row(context, items[i]),
        ],
        if (shown && onSeeAll != null) ...[
          const SizedBox(height: 8),
          TextButton(
            onPressed: onSeeAll,
            child: Text(tr('Xem tất cả $total hóa đơn')),
          ),
        ],
      ],
    );
  }

  Widget _row(BuildContext context, Map<String, dynamic> e) {
    final no = (e['orderNo'] ?? e['OrderNo'] ?? '').toString();
    final name = (e['customerName'] ?? e['CustomerName'] ?? '').toString();
    final pay = posPaymentLabelOf(e);
    final sold = (e['soldByName'] ?? e['soldBy'] ?? e['SoldBy'] ?? e['createdBy'] ?? '').toString();
    final totalAmt = _num(e['total'] ?? e['Total']);
    final paid = _num(e['paidAmount'] ?? e['PaidAmount']);
    final dt = parseApiUtcDateTime(e['saleDate'] ?? e['SaleDate'] ?? e['createdAt'] ?? e['CreatedAt']);
    return InkWell(
      onTap: () => onOpen(e),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    no.isEmpty ? '—' : no,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      color: _ink,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    [
                      if (dt != null) _dt.format(dt),
                      if (name.isNotEmpty) name,
                      if (pay.isNotEmpty) pay,
                      if (sold.isNotEmpty) sold,
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: _muted),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                PosReportMoneyLabel(totalAmt, format: moneyFmt, maxWidth: 110, full: true),
                if (paid > 0 && paid != totalAmt)
                  Text(
                    tr('thu ${posReportMoneyOf(paid, moneyFmt)}'),
                    style: const TextStyle(fontSize: 11, color: _muted),
                  ),
              ],
            ),
            const Icon(Icons.chevron_right, size: 18, color: _hint),
          ],
        ),
      ),
    );
  }

  static double _num(dynamic v) =>
      v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
}


/// Bọc nội dung báo cáo để xuất PNG ĐỦ TRANG: lúc chụp, nới chiều cao bằng toàn bộ nội dung cuộn
/// (danh sách dựng hết các mục) và thêm đầu trang (tên báo cáo · kỳ · cửa hàng · giờ xuất).
class PosReportPngCapture extends StatefulWidget {
  const PosReportPngCapture({
    super.key,
    required this.pngKey,
    required this.title,
    required this.child,
    this.periodLabel,
  });

  final GlobalKey pngKey;
  final String title;
  final String? periodLabel;
  final Widget child;

  @override
  State<PosReportPngCapture> createState() => _PosReportPngCaptureState();
}

class _PosReportPngCaptureState extends State<PosReportPngCapture> implements PngFullCaptureHost {
  final _contentKey = GlobalKey();
  double? _fullHeight;

  @override
  void initState() {
    super.initState();
    PngFullCapture.hosts[widget.pngKey] = this;
  }

  @override
  void didUpdateWidget(covariant PosReportPngCapture oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pngKey != widget.pngKey) {
      PngFullCapture.hosts.remove(oldWidget.pngKey);
      PngFullCapture.hosts[widget.pngKey] = this;
    }
  }

  @override
  void dispose() {
    if (identical(PngFullCapture.hosts[widget.pngKey], this)) {
      PngFullCapture.hosts.remove(widget.pngKey);
    }
    super.dispose();
  }

  /// Vị trí cuộn dọc đầu tiên trong nội dung (ListView của báo cáo).
  ScrollPosition? _position() {
    ScrollPosition? found;
    void visit(Element e) {
      if (found != null) return;
      if (e is StatefulElement && e.state is ScrollableState) {
        final pos = (e.state as ScrollableState).position;
        if (pos.axis == Axis.vertical && pos.hasContentDimensions) {
          found = pos;
          return;
        }
      }
      e.visitChildElements(visit);
    }

    _contentKey.currentContext?.visitChildElements(visit);
    return found;
  }

  @override
  Future<void> prepareFullCapture() async {
    final viewport = _contentKey.currentContext?.size?.height ?? 0;
    var height = viewport;
    // Danh sách dựng dần → chiều cao ước tính; nới tới khi hết cuộn (tối đa vài lượt).
    for (var i = 0; i < 6; i++) {
      final pos = _position();
      if (pos == null || pos.maxScrollExtent <= 0.5) break;
      height = pos.maxScrollExtent + pos.viewportDimension;
      if (!mounted) return;
      setState(() => _fullHeight = height);
      await WidgetsBinding.instance.endOfFrame;
      await Future<void>.delayed(const Duration(milliseconds: 60));
    }
    if (!mounted) return;
    // Luôn bật đầu trang khi chụp (kể cả báo cáo ngắn không cần nới).
    setState(() => _fullHeight ??= viewport);
    await WidgetsBinding.instance.endOfFrame;
    // Chiều cao ước tính của danh sách thường lớn hơn thật → thu về đúng nội dung (khỏi khoảng trắng cuối ảnh).
    final actual = _contentExtent();
    if (mounted && actual != null && actual > 0 && _fullHeight != null && actual < _fullHeight! - 1) {
      setState(() => _fullHeight = actual);
      await WidgetsBinding.instance.endOfFrame;
    }
  }

  /// Tổng chiều cao thật các sliver của danh sách (đã dựng hết vì viewport đủ cao).
  double? _contentExtent() {
    RenderViewportBase? viewport;
    void visit(RenderObject r) {
      if (viewport != null) return;
      if (r is RenderViewportBase && r.axis == Axis.vertical) {
        viewport = r;
        return;
      }
      r.visitChildren(visit);
    }

    final root = _contentKey.currentContext?.findRenderObject();
    if (root == null) return null;
    visit(root);
    final vp = viewport;
    if (vp == null) return null;
    var sum = 0.0;
    vp.visitChildren((c) {
      if (c is RenderSliver && c.geometry != null) sum += c.geometry!.scrollExtent;
    });
    return sum;
  }

  @override
  void endFullCapture() {
    if (mounted && _fullHeight != null) setState(() => _fullHeight = null);
  }

  Widget _header(BuildContext context) {
    String? store;
    try {
      final auth = context.read<AuthProvider>();
      store = ExcelReportContext.resolve(
        token: auth.token,
        email: auth.user?.email,
        fullName: auth.user?.fullName,
      ).storeName;
    } catch (_) {}
    final meta = [
      if ((widget.periodLabel ?? '').isNotEmpty) 'Kỳ: ${widget.periodLabel}',
      if ((store ?? '').isNotEmpty) store!,
      'Xuất lúc ${DateFormat('dd/MM/yyyy HH:mm').format(DateTime.now())}',
    ].join('  ·  ');
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(tr(widget.title.toUpperCase()),
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: _ink, letterSpacing: 0.2)),
          const SizedBox(height: 4),
          Text(tr(meta), style: const TextStyle(fontSize: 12, color: _muted)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final content = KeyedSubtree(key: _contentKey, child: widget.child);
    final full = _fullHeight;
    if (full == null) {
      return RepaintBoundary(key: widget.pngKey, child: content);
    }
    // Lúc chụp: nội dung cao bằng toàn bộ danh sách, tràn khỏi màn hình (không ảnh hưởng ảnh chụp).
    return ClipRect(
      child: OverflowBox(
        alignment: Alignment.topCenter,
        minHeight: 0,
        maxHeight: double.infinity,
        child: RepaintBoundary(
          key: widget.pngKey,
          child: ColoredBox(
            color: _pageBg,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _header(context),
                const Divider(height: 1, color: SboxColors.slate200),
                SizedBox(height: full, child: content),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
