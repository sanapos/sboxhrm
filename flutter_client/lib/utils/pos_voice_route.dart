/// Chọn cách đọc món cho máy bếp / máy bán hàng.
///
/// Máy Sunmi D2, T2 bản Android 7 chỉ có bộ đọc Pico (Anh, Đức, Pháp, Ý, Tây Ban Nha): không có
/// tiếng Việt, không có Google Text-to-Speech. App phải tự lo giọng, không bắt khách cài thêm.
/// File này giống hệt nhau ở flutter_client và flutter_pos.
library;

/// Một bộ đọc (TTS) đang cài và đang bật trên máy Android.
class PosTtsEngineInfo {
  const PosTtsEngineInfo({
    required this.package,
    this.label = '',
    this.isDefault = false,
    this.vi = false,
    this.offline = false,
  });

  factory PosTtsEngineInfo.fromMap(Map<dynamic, dynamic> m) => PosTtsEngineInfo(
        package: (m['package'] ?? '').toString(),
        label: (m['label'] ?? '').toString(),
        isDefault: m['isDefault'] == true,
        vi: m['vi'] == true,
        offline: m['offline'] == true,
      );

  final String package;
  final String label;
  final bool isDefault;

  /// Bộ đọc nhận tiếng Việt.
  final bool vi;

  /// Đã có sẵn giọng Việt trên máy, đọc được khi mất mạng.
  final bool offline;
}

const kGoogleTtsPackage = 'com.google.android.tts';

/// Kết quả dò bộ đọc của máy.
class PosTtsProbe {
  const PosTtsProbe({
    this.engines = const [],
    this.googleInstalled = false,
    this.googleEnabled = false,
    this.playStore = false,
  });

  factory PosTtsProbe.fromMap(Map<dynamic, dynamic>? m) {
    if (m == null) return const PosTtsProbe();
    final raw = m['engines'];
    return PosTtsProbe(
      engines: [
        if (raw is List)
          for (final e in raw)
            if (e is Map && (e['package'] ?? '').toString().isNotEmpty) PosTtsEngineInfo.fromMap(e),
      ],
      googleInstalled: m['googleInstalled'] == true,
      googleEnabled: m['googleEnabled'] == true,
      playStore: m['playStore'] == true,
    );
  }

  final List<PosTtsEngineInfo> engines;
  final bool googleInstalled;
  final bool googleEnabled;
  final bool playStore;
}

enum PosVoiceRoute {
  /// Bộ đọc app vẫn dùng từ trước (mặc định của máy).
  system,

  /// Bộ đọc khác trên máy có tiếng Việt trong khi bộ mặc định thì không.
  engine,

  /// Giọng Việt đóng sẵn trong app.
  pack,

  /// Không đọc được: chỉ kêu chuông.
  chime,
}

class PosVoicePlan {
  const PosVoicePlan(this.route, {this.engine});

  final PosVoiceRoute route;

  /// Chỉ có khi [route] là [PosVoiceRoute.engine].
  final String? engine;

  bool get canSpeak => route != PosVoiceRoute.chime;

  @override
  String toString() => engine == null ? route.name : '${route.name}:$engine';
}

/// [systemHasVi]: bộ đọc app đang dùng có tiếng Việt → giữ nguyên, không đụng tới máy đang chạy tốt.
/// Sau đó: bộ đọc khác đã có sẵn giọng Việt trên máy → giọng đóng sẵn trong app → bộ đọc phải có
/// mạng mới ra tiếng → chuông.
PosVoicePlan planPosVoice({
  required bool systemHasVi,
  List<PosTtsEngineInfo> engines = const [],
  required bool packReady,
}) {
  if (systemHasVi) return const PosVoicePlan(PosVoiceRoute.system);
  final vi = engines.where((e) => e.vi && e.package.isNotEmpty).toList()
    ..sort((a, b) => _engineRank(b).compareTo(_engineRank(a)));
  if (vi.isNotEmpty && vi.first.offline) {
    return PosVoicePlan(PosVoiceRoute.engine, engine: vi.first.package);
  }
  if (packReady) return const PosVoicePlan(PosVoiceRoute.pack);
  if (vi.isNotEmpty) return PosVoicePlan(PosVoiceRoute.engine, engine: vi.first.package);
  return const PosVoicePlan(PosVoiceRoute.chime);
}

int _engineRank(PosTtsEngineInfo e) =>
    (e.offline ? 4 : 0) + (e.package == kGoogleTtsPackage ? 2 : 0) + (e.isDefault ? 1 : 0);

/// Hướng dẫn đúng cho máy khi không đọc được bằng cách nào.
String posVoiceGuide(PosTtsProbe p) {
  if (p.googleInstalled && !p.googleEnabled) {
    return 'Bộ đọc của Google trên máy này đang bị tắt. Mở Cài đặt máy, vào Ứng dụng, chọn bộ đọc của Google rồi bấm Bật.';
  }
  if (p.googleInstalled) {
    return 'Bộ đọc của Google chưa có tiếng Việt. Mở Cài đặt máy, tìm «giọng nói», chọn bộ đọc của Google rồi tải tiếng Việt.';
  }
  if (p.playStore) {
    return 'Máy này không có bộ đọc tiếng Việt. Mở CH Play, đăng nhập tài khoản Google, cài bộ đọc của Google rồi mở lại màn bếp.';
  }
  return 'Máy này không có bộ đọc tiếng Việt và không có CH Play. Cập nhật app SBOX lên bản mới nhất để dùng giọng đọc có sẵn trong app.';
}
