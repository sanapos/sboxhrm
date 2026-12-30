import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../l10n/app_locale.dart';
import '../l10n/app_tr.dart';
import '../theme/sbox_tokens.dart';
import '../utils/vietnamese_font.dart';

import '../utils/play_system_ui.dart';

/// Typography chuẩn tiếng Việt (Be Vietnam Pro) — lấy thang cỡ chữ từ [SboxType].
class AppTypography {
  AppTypography._();

  static TextTheme get lightTextTheme =>
      SboxType.textTheme(SboxColors.text, SboxColors.textSecondary, SboxColors.textMuted);

  static TextTheme get darkTextTheme =>
      SboxType.textTheme(SboxColors.darkText, SboxColors.darkTextSecondary, SboxColors.darkTextSecondary);
}

class ThemeProvider extends ChangeNotifier {
  bool _isDarkMode = false;
  Locale _locale = const Locale('vi');

  ThemeProvider() {
    _loadPreferences();
  }

  /// Chế độ tối chưa sẵn sàng: nhiều màn còn màu sáng cố định (SboxColors const).
  /// Bật lại khi các màn đã chuyển sang màu theo Theme.
  static const bool darkModeAvailable = false;

  bool get isDarkMode => darkModeAvailable && _isDarkMode;
  Locale get locale => _locale;
  String get languageLabel =>
      AppLocale.languages[_locale.languageCode] ?? 'Tiếng Việt';

  Future<void> _loadPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    _isDarkMode = prefs.getBool('isDarkMode') ?? false;
    final saved = prefs.getString('languageCode') ?? 'vi';
    final langCode = AppLocale.isSupported(saved) ? saved : 'vi';
    await trUseLanguage(langCode);
    _locale = Locale(langCode);
    notifyListeners();
  }

  Future<void> toggleTheme() async {
    _isDarkMode = !_isDarkMode;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('isDarkMode', _isDarkMode);
  }

  Future<void> setLocale(Locale locale) async {
    // Load the language pack before rebuilding, so the UI never shows a mix.
    await trUseLanguage(locale.languageCode);
    _locale = Locale(AppLocale.languageCode);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('languageCode', _locale.languageCode);
  }

  /// Màu chính (nút, liên kết, tab chọn) — xanh thương hiệu tông đậm đủ tương phản.
  static const Color primaryColor = SboxColors.primary;
  /// Màu thương hiệu gốc #158DC0 (logo, điểm nhấn).
  static const Color primaryColorLight = SboxColors.brand500;
  static const Color primaryColorDark = SboxColors.brand700;
  static const Color accentColor = primaryColorLight;

  ThemeData get lightTheme => _build(
        brightness: Brightness.light,
        page: SboxColors.page,
        surface: SboxColors.surface,
        surfaceMuted: SboxColors.surfaceMuted,
        border: SboxColors.border,
        text: SboxColors.text,
        textSecondary: SboxColors.textSecondary,
        textMuted: SboxColors.textMuted,
        primary: SboxColors.primary,
        primarySoft: SboxColors.primarySoft,
        textTheme: AppTypography.lightTextTheme,
      );

  ThemeData get darkTheme => _build(
        brightness: Brightness.dark,
        page: SboxColors.darkPage,
        surface: SboxColors.darkSurface,
        surfaceMuted: SboxColors.darkSurfaceRaised,
        border: SboxColors.darkBorder,
        text: SboxColors.darkText,
        textSecondary: SboxColors.darkTextSecondary,
        textMuted: SboxColors.darkTextSecondary,
        primary: SboxColors.brand400,
        primarySoft: const Color(0xFF0E3448),
        textTheme: AppTypography.darkTextTheme,
      );

  static ThemeData _build({
    required Brightness brightness,
    required Color page,
    required Color surface,
    required Color surfaceMuted,
    required Color border,
    required Color text,
    required Color textSecondary,
    required Color textMuted,
    required Color primary,
    required Color primarySoft,
    required TextTheme textTheme,
  }) {
    final dark = brightness == Brightness.dark;
    var tt = textTheme;
    if (kIsWeb) tt = vietnameseTextTheme(tt);
    final base = ThemeData(
      fontFamily: kVietnameseFontFamily,
      fontFamilyFallback: kVietnameseFontFallback,
      brightness: brightness,
      useMaterial3: true,
    );
    const btnShape = RoundedRectangleBorder(borderRadius: SboxRadius.mdAll);
    const btnPad = EdgeInsets.symmetric(horizontal: 18, vertical: 10);
    final btnText = TextStyle(
      fontFamily: kVietnameseFontFamily,
      fontSize: SboxType.body,
      fontWeight: SboxType.semibold,
    );
    OutlineInputBorder inBorder(Color c, [double w = 1]) => OutlineInputBorder(
          borderRadius: SboxRadius.mdAll,
          borderSide: BorderSide(color: c, width: w),
        );

    return base.copyWith(
      textTheme: tt,
      scaffoldBackgroundColor: page,
      canvasColor: surface,
      // Mặc định Android / web / Windows dùng hiệu ứng Zoom (vẽ lại cả 2 màn, nặng trên máy POS
      // Android 6 chạy Skia). FadeUpwards nhẹ hơn nhiều; iOS / macOS giữ Cupertino để vuốt lùi.
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: FadeUpwardsPageTransitionsBuilder(),
          TargetPlatform.fuchsia: FadeUpwardsPageTransitionsBuilder(),
          TargetPlatform.windows: FadeUpwardsPageTransitionsBuilder(),
          TargetPlatform.linux: FadeUpwardsPageTransitionsBuilder(),
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
          TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
        },
      ),
      primaryColor: primary,
      dividerColor: border,
      colorScheme: (dark ? const ColorScheme.dark() : const ColorScheme.light()).copyWith(
        primary: primary,
        onPrimary: Colors.white,
        primaryContainer: primarySoft,
        onPrimaryContainer: dark ? SboxColors.brand100 : SboxColors.brand900,
        secondary: SboxColors.brand500,
        onSecondary: Colors.white,
        secondaryContainer: primarySoft,
        onSecondaryContainer: dark ? SboxColors.brand100 : SboxColors.brand900,
        tertiary: SboxColors.brand700,
        onTertiary: Colors.white,
        surface: surface,
        onSurface: text,
        onSurfaceVariant: textSecondary,
        surfaceContainerLowest: surface,
        surfaceContainerLow: surfaceMuted,
        surfaceContainer: surfaceMuted,
        surfaceContainerHigh: surfaceMuted,
        surfaceContainerHighest: dark ? SboxColors.darkSurfaceRaised : SboxColors.slate100,
        surfaceTint: Colors.transparent,
        outline: border,
        outlineVariant: dark ? SboxColors.darkBorder : SboxColors.divider,
        error: SboxColors.danger,
        onError: Colors.white,
        errorContainer: SboxColors.dangerSoft,
        onErrorContainer: SboxColors.dangerText,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: SboxColors.appBarBg(surface),
        foregroundColor: SboxColors.appBarFg(text),
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        toolbarHeight: SboxColors.isBoss ? SboxColors.barHeight : null,
        leadingWidth: SboxColors.isBoss ? 44 : null,
        titleSpacing: SboxColors.isBoss ? 4 : null,
        titleTextStyle: SboxColors.isBoss ? tt.titleMedium?.copyWith(color: SboxColors.onBar, fontWeight: SboxType.bold) : null,
        // Không đặt titleTextStyle / iconTheme: Flutter tự lấy textTheme.titleLarge + màu theo
        // foregroundColor. Đặt cứng ở đây thì AppBar nền màu (foregroundColor: white — công tác phí,
        // nguy cơ gian lận, đơn nghỉ…) vẫn chữ / mũi tên tối, gần như không đọc được.
        shape: SboxColors.pageChrome ? null : Border(bottom: BorderSide(color: border)),
        systemOverlayStyle: playOverlayFor(darkTheme: dark),
      ),
      cardTheme: CardThemeData(
        color: surface,
        elevation: SboxColors.isBoss ? 1 : 0,
        shadowColor: SboxColors.isBoss ? const Color(0x22141B2C) : null,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: SboxRadius.lgAll,
          side: SboxColors.isBoss ? BorderSide.none : BorderSide(color: border),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: SboxColors.isBoss ? SboxColors.action : primary,
          foregroundColor: SboxColors.isBoss ? SboxColors.onAction : Colors.white,
          foregroundBuilder: SboxColors.isBoss ? _readableOnDark : null,
          minimumSize: const Size(0, SboxSize.control),
          padding: btnPad,
          shape: btnShape,
          elevation: 0,
          textStyle: btnText,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: SboxColors.isBoss ? SboxColors.action : primary,
          foregroundColor: SboxColors.isBoss ? SboxColors.onAction : Colors.white,
          foregroundBuilder: SboxColors.isBoss ? _readableOnDark : null,
          minimumSize: const Size(0, SboxSize.control),
          padding: btnPad,
          shape: btnShape,
          elevation: 0,
          textStyle: btnText,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: dark ? text : SboxColors.slate700,
          backgroundColor: surface,
          side: BorderSide(color: dark ? border : SboxColors.borderStrong),
          minimumSize: const Size(0, SboxSize.control),
          padding: btnPad,
          shape: btnShape,
          textStyle: btnText,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: primary,
          minimumSize: const Size(0, SboxSize.control),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          shape: btnShape,
          textStyle: btnText,
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          foregroundColor: textSecondary,
          shape: btnShape,
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: dark ? SboxColors.darkSurfaceRaised : SboxColors.white,
        isDense: true,
        border: inBorder(border),
        enabledBorder: inBorder(border),
        focusedBorder: inBorder(primary, 1.5),
        errorBorder: inBorder(SboxColors.danger),
        focusedErrorBorder: inBorder(SboxColors.danger, 1.5),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        labelStyle: tt.bodyMedium?.copyWith(color: textSecondary),
        hintStyle: tt.bodyMedium?.copyWith(color: textMuted),
        errorStyle: tt.labelSmall?.copyWith(color: SboxColors.danger),
        floatingLabelStyle: tt.labelMedium?.copyWith(color: primary),
        prefixIconColor: textMuted,
        suffixIconColor: textMuted,
      ),
      dividerTheme: DividerThemeData(
        color: dark ? SboxColors.darkBorder : SboxColors.divider,
        thickness: 1,
        space: 1,
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: surface,
        indicatorColor: primarySoft,
        selectedIconTheme: IconThemeData(color: primary),
        unselectedIconTheme: IconThemeData(color: textMuted),
        selectedLabelTextStyle: tt.labelMedium?.copyWith(color: primary, fontWeight: SboxType.semibold),
        unselectedLabelTextStyle: tt.labelMedium?.copyWith(color: textMuted),
      ),
      drawerTheme: DrawerThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: SboxColors.isBoss ? SboxColors.bar : surface,
        surfaceTintColor: Colors.transparent,
        // SBOX BOSS: cùng nền với trang, thấp hơn để dành chỗ; tab đang chọn là ô vàng, icon xanh đen.
        height: SboxColors.isBoss ? 56 : null,
        indicatorColor: SboxColors.isBoss ? SboxColors.action : primarySoft,
        elevation: 0,
        labelTextStyle: WidgetStateProperty.resolveWith((s) => tt.labelSmall?.copyWith(
              color: s.contains(WidgetState.selected)
                  ? (SboxColors.isBoss ? SboxColors.brand700 : primary)
                  : (SboxColors.isBoss ? SboxColors.textSecondary : textMuted),
              fontWeight: s.contains(WidgetState.selected) ? SboxType.semibold : SboxType.medium,
              fontSize: SboxColors.isBoss ? 11 : null,
              height: SboxColors.isBoss ? 1.1 : null,
            )),
        iconTheme: WidgetStateProperty.resolveWith((s) => IconThemeData(
              size: SboxColors.isBoss ? 22 : null,
              color: s.contains(WidgetState.selected)
                  ? (SboxColors.isBoss ? SboxColors.brand800 : primary)
                  : (SboxColors.isBoss ? SboxColors.textSecondary : textMuted),
            )),
      ),
      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        backgroundColor: surface,
        selectedItemColor: primary,
        unselectedItemColor: textMuted,
        selectedLabelStyle: const TextStyle(fontFamily: kVietnameseFontFamily, fontSize: SboxType.caption, fontWeight: SboxType.semibold),
        unselectedLabelStyle: const TextStyle(fontFamily: kVietnameseFontFamily, fontSize: SboxType.caption, fontWeight: SboxType.medium),
      ),
      tabBarTheme: TabBarThemeData(
        labelColor: primary,
        unselectedLabelColor: textSecondary,
        indicatorColor: primary,
        dividerColor: border,
        labelStyle: tt.labelLarge?.copyWith(fontWeight: SboxType.semibold),
        unselectedLabelStyle: tt.labelLarge,
      ),
      dataTableTheme: DataTableThemeData(
        headingRowColor: WidgetStatePropertyAll(dark ? SboxColors.darkSurfaceRaised : SboxColors.slate50),
        headingRowHeight: SboxSize.tableHeader,
        dataRowMinHeight: SboxSize.tableRowDense,
        dataRowMaxHeight: SboxSize.tableRow + 8,
        headingTextStyle: tt.labelMedium?.copyWith(color: textSecondary, fontWeight: SboxType.semibold),
        dataTextStyle: tt.bodyMedium?.copyWith(fontSize: SboxType.small),
        dividerThickness: 1,
        horizontalMargin: SboxSpace.lg,
        columnSpacing: SboxSpace.xl,
      ),
      chipTheme: ChipThemeData(
        backgroundColor: surface,
        selectedColor: primarySoft,
        checkmarkColor: primary,
        labelStyle: tt.labelMedium?.copyWith(color: text),
        secondaryLabelStyle: tt.labelMedium?.copyWith(color: primary),
        side: BorderSide(color: border),
        shape: const RoundedRectangleBorder(borderRadius: SboxRadius.smAll),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith(
              (s) => s.contains(WidgetState.selected) ? primarySoft : surface),
          foregroundColor: WidgetStateProperty.resolveWith(
              (s) => s.contains(WidgetState.selected) ? (dark ? SboxColors.brand100 : SboxColors.brand800) : textSecondary),
          side: WidgetStatePropertyAll(BorderSide(color: border)),
          shape: const WidgetStatePropertyAll(btnShape),
          textStyle: WidgetStatePropertyAll(btnText.copyWith(fontSize: SboxType.small)),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: SboxColors.slate900,
        contentTextStyle: tt.bodyMedium?.copyWith(color: Colors.white),
        shape: const RoundedRectangleBorder(borderRadius: SboxRadius.mdAll),
        behavior: SnackBarBehavior.floating,
      ),
      // «tháng 12 năm 2026» dài hơn chữ Anh: điện thoại 360 đặt chữ lớn bị cắt «tháng 12 năm 20…».
      datePickerTheme: const DatePickerThemeData(
        toggleButtonTextStyle: TextStyle(fontFamily: kVietnameseFontFamily, fontSize: 12.5, fontWeight: FontWeight.w600),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: tt.titleLarge,
        contentTextStyle: tt.bodyMedium,
        shape: const RoundedRectangleBorder(borderRadius: SboxRadius.lgAll),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        showDragHandle: false,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(SboxRadius.lg + 4)),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: surface,
        surfaceTintColor: Colors.transparent,
        textStyle: tt.bodyMedium,
        shape: RoundedRectangleBorder(borderRadius: SboxRadius.mdAll, side: BorderSide(color: border)),
      ),
      tooltipTheme: TooltipThemeData(
        decoration: const BoxDecoration(color: SboxColors.slate800, borderRadius: SboxRadius.smAll),
        textStyle: tt.labelSmall?.copyWith(color: Colors.white),
        waitDuration: const Duration(milliseconds: 400),
      ),
      listTileTheme: ListTileThemeData(
        iconColor: SboxColors.isBoss ? SboxColors.brand600 : textSecondary,
        titleTextStyle: tt.bodyMedium?.copyWith(fontWeight: SboxType.medium),
        subtitleTextStyle: tt.bodySmall,
        shape: const RoundedRectangleBorder(borderRadius: SboxRadius.mdAll),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: SboxColors.isBoss ? SboxColors.action : primary,
        foregroundColor: SboxColors.isBoss ? SboxColors.onAction : Colors.white,
        elevation: SboxColors.isBoss ? 4 : 2,
        shape: const RoundedRectangleBorder(borderRadius: SboxRadius.lgAll),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: primary,
        linearTrackColor: primarySoft,
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.selected) ? Colors.white : (dark ? textSecondary : SboxColors.white)),
        // Công tắc bị khóa (chỉ chủ đổi được, đang lưu…) phải nhạt hẳn: trước đây trông như bật tắt bình thường mà
        // bấm không ăn.
        trackColor: WidgetStateProperty.resolveWith((s) {
          final on = s.contains(WidgetState.selected);
          if (s.contains(WidgetState.disabled)) {
            return on ? primary.withValues(alpha: 0.35) : (dark ? border.withValues(alpha: 0.5) : SboxColors.slate200);
          }
          return on ? primary : (dark ? border : SboxColors.slate300);
        }),
        trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
      ),
      checkboxTheme: CheckboxThemeData(
        fillColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.selected) ? primary : Colors.transparent),
        checkColor: const WidgetStatePropertyAll(Colors.white),
        side: BorderSide(color: dark ? textSecondary : SboxColors.slate400, width: 1.5),
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(4))),
      ),
      radioTheme: RadioThemeData(
        fillColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.selected) ? primary : textMuted),
      ),
      scrollbarTheme: ScrollbarThemeData(
        thumbColor: WidgetStatePropertyAll((dark ? SboxColors.slate500 : SboxColors.slate400).withValues(alpha: 0.6)),
        radius: const Radius.circular(8),
        thickness: const WidgetStatePropertyAll(6),
      ),
    );
  }
}

/// Nút nền đậm trong app BOSS. Nhiều màn dùng chung chỉ đổi màu nền nút (xanh đen, đỏ, xanh lá) và trông vào chữ trắng mặc
/// định của các app kia; chữ mặc định của BOSS là xanh đen (hợp nền vàng) nên chìm vào nền → đổi sang trắng.
/// Nơi tự đặt màu chữ thì giữ nguyên.
Widget _readableOnDark(BuildContext _, Set<WidgetState> __, Widget? label) => Builder(builder: (context) {
      final button = context.findAncestorWidgetOfExactType<Material>();
      final background = button?.color;
      final child = label ?? const SizedBox.shrink();
      if (background == null ||
          button?.textStyle?.color != SboxColors.onAction ||
          background.a < 0.9 ||
          background.computeLuminance() > 0.3) {
        return child;
      }
      return IconTheme.merge(
        data: const IconThemeData(color: Colors.white),
        child: DefaultTextStyle.merge(style: const TextStyle(color: Colors.white), child: child),
      );
    });
