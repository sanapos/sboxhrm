import 'dart:async';
import 'dart:math' as math;

import '../../config/sbox_app_variant.dart';

import 'package:barcode/barcode.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:intl/intl.dart';
import 'package:video_player/video_player.dart';

import '../../models/customer_display_models.dart';
import '../../services/api_service.dart';
import '../../services/customer_display_sync.dart';
import '../../utils/pos_qty_rules.dart';
import '../../utils/customer_display_media.dart';
import '../../utils/web_route_parser.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';

/// Màn hình phụ phía khách — máy thu ngân quyết định giai đoạn ([CustomerDisplayPhase]), màn này chỉ vẽ:
/// - Chờ khách: ảnh / video chiếu toàn màn; không có media → màn chào logo + tên cửa hàng.
/// - Mở bàn: media | lời chào kèm tên bàn, số khách.
/// - Có đơn: media | hóa đơn (món mới tự cuộn tới, tô nền 1 giây; các dòng tiền cộng được).
/// - Thanh toán: cần trả, khách đưa, tiền thối | hóa đơn.
/// - Mã QR: QR vẽ tại máy từ chuỗi VietQR (không tải ảnh, chạy cả trên trình duyệt / mất mạng) đúng số tiền
///   của mã, ngân hàng, chủ TK, nội dung | hóa đơn.
/// - Chuyển thiếu: số đã nhận, còn thiếu.
/// - Đã thanh toán: toàn màn «Thanh toán thành công» rồi «Cảm ơn quý khách».
/// Màn ngang chia trái | phải, màn dọc chia trên | dưới; chữ / QR co giãn theo cạnh ngắn (7″ … TV 1080p).
class PosCustomerDisplayScreen extends StatefulWidget {
  const PosCustomerDisplayScreen({super.key});

  @override
  State<PosCustomerDisplayScreen> createState() =>
      _PosCustomerDisplayScreenState();
}

class _PosCustomerDisplayScreenState extends State<PosCustomerDisplayScreen> {
  final _sync = CustomerDisplaySync.instance;
  final _api = ApiService();
  final _money = NumberFormat('#,##0', 'vi_VN');
  Timer? _idleTimer;
  Timer? _remotePoll;
  int _promoIndex = 0;
  VideoPlayerController? _video;
  String? _playingVideoUrl;
  String? _videoError;
  String _promoFingerprint = '';
  String? _viewerCode;
  bool _awaitingRemote = false;

  /// Tăng mỗi lần đổi media — kết quả khởi tạo video cũ (chậm) bị bỏ, không rò controller.
  int _mediaGen = 0;
  bool _advancing = false;

  /// Trình duyệt chặn tự phát có tiếng → đang phát tắt tiếng, chờ khách chạm để bật.
  bool _soundBlocked = false;

  /// Xem từ xa: tuổi state trên máy chủ (giây) và lúc bắt đầu hỏi lỗi liên tục.
  int _remoteAgeSec = 0;
  DateTime? _remoteFailSince;

  final _billScroll = ScrollController();
  String _linesSig = '';
  int? _flashIndex;
  Timer? _flashTimer;

  CustomerDisplayPhase? _lastPhase;
  bool _showThanks = false;
  Timer? _thanksTimer;

  static const _ink = SboxColors.slate900;
  static const _muted = SboxColors.slate500;
  static const _line = SboxColors.slate200;
  static const _mediaBg = Color(0xFF0B1220);

  @override
  void initState() {
    super.initState();
    _viewerCode = parseWebRouteQueryParams()['v']?.trim();
    if ((_viewerCode ?? '').isEmpty) {
      _viewerCode = parseWebRouteQueryParams()['code']?.trim();
    }
    if ((_viewerCode ?? '').isEmpty) {
      final fromInitial = InitialWebRoute.customerDisplayCode?.trim();
      if (fromInitial != null && fromInitial.length >= 4) {
        _viewerCode = fromInitial;
      }
    }
    _sync.startListening();
    _sync.addListener(_onSync);
    _promoFingerprint = _fingerprint();
    _linesSig = _sigOf(_sync.state);
    _lastPhase = _sync.state.phase;
    _armThanks(_sync.state);
    _restartIdleTimer();
    unawaited(_ensurePromoMedia());
    if ((_viewerCode ?? '').length >= 4) unawaited(_pollRemoteLoop());
  }

  // Xem từ xa (?v=CODE): hỏi trạng thái 1,5 giây/lần khi giỏ đang đổi; đứng yên 30 giây (không khách) → 3 giây/lần.
  // Hẹn lần sau khi lần trước xong — mạng chậm không chồng request.
  String? _lastRemoteJson;
  int _remoteUnchanged = 0;

  Future<void> _pollRemoteLoop() async {
    if (!mounted) return;
    await _pollRemoteState();
    if (!mounted) return;
    final idle = _remoteUnchanged >= 20;
    _remotePoll = Timer(Duration(milliseconds: idle ? 3000 : 1500), () => unawaited(_pollRemoteLoop()));
  }

  @override
  void dispose() {
    _idleTimer?.cancel();
    _remotePoll?.cancel();
    _flashTimer?.cancel();
    _thanksTimer?.cancel();
    _billScroll.dispose();
    _sync.removeListener(_onSync);
    _mediaGen++;
    _disposeVideo();
    super.dispose();
  }

  Future<void> _pollRemoteState() async {
    final code = _viewerCode;
    if (code == null || code.length < 4) return;
    final res = await _api.getPosCustomerDisplayPublicState(code);
    if (!mounted) return;
    final wasStale = _remoteStale;
    if (res['isSuccess'] == true && res['data'] is Map) {
      final data = res['data'] as Map;
      final json = data['stateJson']?.toString();
      if (json != null && json.isNotEmpty) {
        _remoteUnchanged = json == _lastRemoteJson ? _remoteUnchanged + 1 : 0;
        _lastRemoteJson = json;
        _remoteAgeSec = (data['ageSeconds'] as num?)?.toInt() ?? 0;
        _remoteFailSince = null;
        _sync.applyRemoteStateJson(json);
        if (_awaitingRemote || wasStale != _remoteStale) {
          setState(() => _awaitingRemote = false);
        }
        return;
      }
    }
    _remoteFailSince ??= DateTime.now();
    if (!_awaitingRemote && _sync.state.updatedAtMs == 0) {
      setState(() => _awaitingRemote = true);
    } else if (wasStale != _remoteStale) {
      setState(() {});
    }
  }

  /// Máy xem từ xa mất liên lạc với máy thu ngân: máy chủ báo state quá 2,5 phút
  /// (POS đẩy lại 45 giây/lần) hoặc hỏi lỗi liên tục quá 20 giây.
  bool get _remoteStale {
    if ((_viewerCode ?? '').length < 4) return false;
    if (_remoteAgeSec > 150) return true;
    final f = _remoteFailSince;
    return f != null && DateTime.now().difference(f).inSeconds > 20;
  }

  void _onSync() {
    if (!mounted) return;
    final s = _sync.state;
    // Món mới / đổi số lượng → cuộn tới và tô nền dòng đó.
    final sig = _sigOf(s);
    if (sig != _linesSig) {
      final changed = _changedLineIndex(_linesSig, s);
      _linesSig = sig;
      if (changed != null) {
        _flashIndex = changed;
        _flashTimer?.cancel();
        _flashTimer = Timer(const Duration(milliseconds: 1400), () {
          if (mounted) setState(() => _flashIndex = null);
        });
        WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToLine(changed, s.lines.length));
      }
    }
    final phase = s.phase;
    if (phase != _lastPhase) {
      _lastPhase = phase;
      _armThanks(s);
    }
    _onSyncMedia();
  }

  /// «Thanh toán thành công» ~60 % thời gian giữ, phần còn lại «Cảm ơn quý khách».
  void _armThanks(CustomerDisplayState s) {
    _thanksTimer?.cancel();
    _showThanks = false;
    if (s.phase != CustomerDisplayPhase.paid) return;
    final hold = s.holdSeconds > 0 ? s.holdSeconds : 8;
    final ms = (hold * 600).clamp(3000, 20000).toInt();
    _thanksTimer = Timer(Duration(milliseconds: ms), () {
      if (mounted) setState(() => _showThanks = true);
    });
  }

  static String _lineKey(CustomerDisplayLine l) => '${l.name}|${l.unitLabel ?? ''}|${l.note ?? ''}';

  static String _lineSig(CustomerDisplayLine l) => '${_lineKey(l)}#${l.qty}#${l.lineTotal}';

  static String _sigOf(CustomerDisplayState s) => s.lines.map(_lineSig).join(';');

  /// Dòng vừa thêm / đổi so với lần trước (null = chỉ xóa bớt / không đổi).
  static int? _changedLineIndex(String prevSig, CustomerDisplayState s) {
    final prev = prevSig.isEmpty ? <String>{} : prevSig.split(';').toSet();
    for (var i = s.lines.length - 1; i >= 0; i--) {
      if (!prev.contains(_lineSig(s.lines[i]))) return i;
    }
    return null;
  }

  void _scrollToLine(int index, int count) {
    if (!mounted || !_billScroll.hasClients || count == 0) return;
    final max = _billScroll.position.maxScrollExtent;
    final target = count <= 1 ? 0.0 : (max * index / (count - 1)).clamp(0.0, max).toDouble();
    unawaited(_billScroll.animateTo(target, duration: const Duration(milliseconds: 350), curve: Curves.easeOut));
  }

  String _fingerprint() => _promoList
      .map((e) => '${e.videoUrl ?? ''}|${e.imageUrl ?? ''}')
      .join(';');

  /// Thiết lập «Bật tiếng video»: state do máy thu ngân đóng dấu (máy xem từ xa chỉ có state).
  bool get _wantSound => _sync.state.updatedAtMs > 0 ? _sync.state.videoSound : _sync.config.videoSound;

  void _onSyncMedia() {
    if (!mounted) return;
    setState(() {});
    // Đổi thiết lập tiếng khi video đang phát.
    final v = _video;
    if (v != null && v.value.isInitialized && !_soundBlocked) {
      final want = _wantSound ? 1.0 : 0.0;
      if (v.value.volume != want) unawaited(v.setVolume(want));
    }
    final fp = _fingerprint();
    if (fp == _promoFingerprint) {
      // Vẫn cập nhật timer nếu idleSeconds đổi.
      _restartIdleTimer();
      return;
    }
    _promoFingerprint = fp;
    final n = _promoList.length;
    if (n > 0 && _promoIndex >= n) _promoIndex = 0;
    _restartIdleTimer();
    unawaited(_ensurePromoMedia());
  }

  int get _idleSeconds {
    final fromState = _sync.state.idleSeconds;
    if (fromState >= 3) return fromState.clamp(3, 60);
    return _sync.config.idleSeconds.clamp(3, 60);
  }

  bool get _videoPlaying =>
      _video != null &&
      _video!.value.isInitialized &&
      !_video!.value.hasError &&
      (_playingVideoUrl ?? '').isNotEmpty;

  void _restartIdleTimer() {
    _idleTimer?.cancel();
    final sec = _idleSeconds;
    _idleTimer = Timer.periodic(Duration(seconds: sec), (_) {
      if (!mounted) return;
      // Video đang phát: chờ phát hết (listener tự chuyển), không cắt giữa chừng.
      if (_videoPlaying) return;
      _next();
    });
  }

  /// Sang mục trình chiếu kế tiếp.
  void _next() {
    final items = _promoList;
    if (items.isEmpty || !mounted) return;
    setState(() => _promoIndex = (_promoIndex + 1) % items.length);
    unawaited(_ensurePromoMedia());
  }

  List<CustomerDisplayPromoItem> get _promoList {
    final fromState = _sync.state.promoItems;
    if (fromState.isNotEmpty) return fromState;
    final videos = _sync.config.promoVideoUrls;
    final images = _sync.config.promoImageUrls;
    return [
      for (final u in videos)
        CustomerDisplayPromoItem(title: 'Giới thiệu', videoUrl: u),
      for (final u in images)
        CustomerDisplayPromoItem(title: '', imageUrl: u),
    ];
  }

  String _resolveMediaUrl(String? raw) =>
      resolveCustomerDisplayMediaUrl(_api, raw);

  bool _looksLikeDirectVideo(String url) {
    final lower = url.toLowerCase();
    if (lower.contains('youtube.com') ||
        lower.contains('youtu.be') ||
        lower.contains('vimeo.com')) {
      return false;
    }
    return lower.startsWith('http');
  }

  /// Máy Android: lần đầu phát qua mạng và tải file về bộ nhớ đệm; các vòng sau phát từ file
  /// (không tải lại video mỗi lượt, không bị Drive giới hạn lượt tải).
  Future<VideoPlayerController> _videoControllerFor(String url) async {
    if (!kIsWeb) {
      try {
        final cached = await DefaultCacheManager().getFileFromCache(url);
        if (cached != null) return VideoPlayerController.file(cached.file);
        unawaited(DefaultCacheManager().downloadFile(url).then((_) {}, onError: (_) {}));
      } catch (_) {}
    }
    return VideoPlayerController.networkUrl(
      Uri.parse(url),
      videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
    );
  }

  /// Tải trước ảnh của mục kế tiếp — chuyển slide không còn khoảng tối chờ tải ảnh.
  void _precacheNext(List<CustomerDisplayPromoItem> items) {
    if (items.length < 2 || !mounted) return;
    final next = items[(_promoIndex + 1) % items.length];
    if ((next.videoUrl ?? '').trim().isNotEmpty) return;
    final url = _resolveMediaUrl(next.imageUrl);
    if (url.isEmpty) return;
    // Sau khung hình: precacheImage đọc MediaQuery, không gọi được ngay trong initState.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final provider = ResizeImage.resizeIfNeeded(
          _slideDecodeWidth(context), null, CachedNetworkImageProvider(url));
      unawaited(precacheImage(provider, context).catchError((_) {}));
    });
  }

  Future<void> _ensurePromoMedia() async {
    final gen = ++_mediaGen;
    final items = _promoList;
    if (items.isEmpty) {
      _disposeVideo();
      if (mounted) setState(() => _videoError = null);
      return;
    }
    final item = items[_promoIndex % items.length];
    _precacheNext(items);
    final raw = (item.videoUrl ?? '').trim();
    if (raw.isEmpty) {
      _disposeVideo();
      if (mounted) setState(() => _videoError = null);
      return;
    }
    final url = _resolveMediaUrl(raw);
    if (url.isEmpty || !_looksLikeDirectVideo(url)) {
      _disposeVideo();
      if (mounted) {
        setState(() => _videoError =
            'Video không hợp lệ — dùng link file .mp4 / Google Drive (không YouTube)');
      }
      return;
    }
    if (_video != null && _playingVideoUrl == url) {
      // Cùng video (danh sách chỉ có 1 mục) — phát lại từ đầu nếu đã dừng.
      _video!.setLooping(items.length == 1);
      if (!_video!.value.isPlaying) {
        await _video!.seekTo(Duration.zero);
        await _video!.play();
      }
      return;
    }
    _disposeVideo();
    if (mounted) setState(() => _videoError = null);
    VideoPlayerController? c;
    try {
      c = await _videoControllerFor(url);
      await c.initialize().timeout(const Duration(seconds: 25));
      if (!mounted || gen != _mediaGen) {
        await c.dispose();
        return;
      }
      await c.setLooping(items.length == 1);
      final ctrl = c;
      ctrl.addListener(() => _onVideoTick(ctrl, gen));
      final blocked = await _playWithSoundSetting(ctrl);
      if (!mounted || gen != _mediaGen) {
        await c.dispose();
        return;
      }
      setState(() {
        _video = c;
        _playingVideoUrl = url;
        _videoError = null;
        _soundBlocked = blocked;
      });
    } catch (_) {
      await c?.dispose();
      if (!mounted || gen != _mediaGen) return;
      _disposeVideo();
      setState(() => _videoError = 'Không phát được video — chuyển mục khác');
      // Bỏ qua video hỏng thay vì đứng ở màn lỗi.
      if (items.length > 1) {
        Future.delayed(const Duration(seconds: 3), () {
          if (mounted && gen == _mediaGen) _next();
        });
      }
    }
  }

  /// Phát theo thiết lập tiếng. Trả true nếu trình duyệt chặn phát có tiếng (đã chuyển sang tắt tiếng).
  /// Android / iOS không chặn; trình duyệt chỉ cho phát có tiếng sau khi người xem chạm vào trang.
  Future<bool> _playWithSoundSetting(VideoPlayerController c) async {
    if (!_wantSound) {
      await c.setVolume(0);
      await c.play();
      return false;
    }
    if (!kIsWeb) {
      await c.setVolume(1);
      await c.play();
      return false;
    }
    // Trình duyệt: phát có tiếng khi chưa có thao tác của người xem sẽ bị từ chối (và plugin báo lỗi video).
    // Luôn bắt đầu tắt tiếng (được phép), rồi mới bật tiếng: bị chặn thì trình duyệt dừng video →
    // quay lại tắt tiếng và hiện nút «Chạm để bật tiếng».
    await c.setVolume(0);
    await c.play();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await c.setVolume(1);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    if (c.value.isPlaying && !c.value.hasError) return false;
    await c.setVolume(0);
    await c.play();
    return true;
  }

  Future<void> _unblockSound() async {
    final v = _video;
    if (v == null) return;
    await v.setVolume(1);
    if (!v.value.isPlaying) await v.play();
    if (mounted) setState(() => _soundBlocked = false);
  }

  /// Phát hết (khi có nhiều mục) hoặc lỗi giữa chừng → sang mục kế.
  void _onVideoTick(VideoPlayerController c, int gen) {
    if (gen != _mediaGen || _advancing || !identical(c, _video)) return;
    final v = c.value;
    final ended = v.isInitialized &&
        !v.isLooping &&
        v.duration > Duration.zero &&
        v.position >= v.duration - const Duration(milliseconds: 300) &&
        !v.isPlaying;
    if (!ended && !v.hasError) return;
    _advancing = true;
    scheduleMicrotask(() {
      _advancing = false;
      if (!mounted || gen != _mediaGen) return;
      if (_promoList.length > 1) {
        _next();
      } else {
        unawaited(c.seekTo(Duration.zero).then((_) => c.play()));
      }
    });
  }

  void _disposeVideo() {
    final v = _video;
    _video = null;
    _playingVideoUrl = null;
    _soundBlocked = false;
    v?.dispose();
  }

  // ───────────────────────── Định dạng ─────────────────────────

  String _vnd(double v) => '${_money.format(v.round())} đ';

  String _storeName(CustomerDisplayState s) => (s.storeName ?? '').trim();

  String _resolvedLogo(CustomerDisplayState s) {
    final raw = (s.logoUrl ?? '').trim().isNotEmpty ? s.logoUrl : _sync.config.logoUrl;
    return _resolveMediaUrl(raw);
  }

  /// Logo cửa hàng; chưa có → chữ cái đầu tên cửa hàng; không có tên → logo app.
  Widget _logo(CustomerDisplayState s, double size, {bool onDark = false}) {
    final url = _resolvedLogo(s);
    final store = _storeName(s);
    Widget fallback() {
      if (store.isEmpty) {
        return Padding(
          padding: EdgeInsets.all(size * 0.16),
          child: Image.asset(SboxAppVariant.markAsset, fit: BoxFit.contain,
              errorBuilder: (_, __, ___) => Icon(Icons.storefront_rounded, size: size * 0.5, color: SboxColors.brand600)),
        );
      }
      return Center(
        child: Text(
          store.characters.first.toUpperCase(),
          style: TextStyle(color: SboxColors.brand600, fontSize: size * 0.46, fontWeight: FontWeight.w800, height: 1),
        ),
      );
    }

    return Container(
      width: size,
      height: size,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Colors.white,
        shape: BoxShape.circle,
        border: Border.all(color: onDark ? Colors.white54 : SboxColors.brand100, width: math.max(1.5, size * 0.03)),
      ),
      child: url.isEmpty
          ? fallback()
          : CachedNetworkImage(imageUrl: url, fit: BoxFit.contain, errorWidget: (_, __, ___) => fallback()),
    );
  }

  // ───────────────────────── Bố cục ─────────────────────────

  @override
  Widget build(BuildContext context) {
    final s = _sync.state;
    final stale = _remoteStale;
    var phase = s.phase;
    // Mất liên lạc máy thu ngân: không để QR / tiền cũ trước mặt khách.
    if (stale && phase != CustomerDisplayPhase.idle) phase = CustomerDisplayPhase.idle;

    final body = LayoutBuilder(
      builder: (context, c) {
        final w = c.maxWidth;
        final h = c.maxHeight;
        // 600 px cạnh ngắn = cỡ chuẩn (màn 7″ 1024×600); TV 1080p → ×1.8.
        final scale = (math.min(w, h) / 600).clamp(0.8, 2.0).toDouble();
        Widget content;
        switch (phase) {
          case CustomerDisplayPhase.idle:
            content = _buildMediaPane(s, scale, idle: true);
            break;
          case CustomerDisplayPhase.paid:
            content = _showThanks ? _buildThanks(s, scale) : _buildPaid(s, scale);
            break;
          default:
            final Widget hero;
            switch (phase) {
              case CustomerDisplayPhase.qr:
                hero = _buildQrPanel(s, scale);
                break;
              case CustomerDisplayPhase.checkout:
                hero = _buildCheckoutPanel(s, scale);
                break;
              case CustomerDisplayPhase.underpaid:
                hero = _buildUnderpaidPanel(s, scale);
                break;
              default:
                hero = _buildMediaPane(s, scale);
            }
            final Widget side =
                phase == CustomerDisplayPhase.table ? _buildTableWelcome(s, scale) : _buildBillPane(s, scale);
            final payFocus = phase == CustomerDisplayPhase.qr ||
                phase == CustomerDisplayPhase.checkout ||
                phase == CustomerDisplayPhase.underpaid;
            if (w >= h * 1.1) {
              final billW = (w * 0.42).clamp(340 * scale, math.max(340 * scale, w * 0.55)).toDouble();
              content = Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: hero),
                  Container(width: 1, color: _line),
                  SizedBox(width: math.min(billW, w * 0.6), child: side),
                ],
              );
            } else {
              // Màn dọc / vuông: media 16:9 phía trên; khi thanh toán vùng trên lớn hơn cho mã QR.
              final heroH = payFocus ? h * 0.56 : math.min(w * 9 / 16, h * 0.42);
              content = Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(height: heroH, child: hero),
                  Container(height: 1, color: _line),
                  Expanded(child: side),
                ],
              );
            }
        }
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 320),
            child: KeyedSubtree(key: ValueKey('p:${phase.name}:$_showThanks'), child: content),
          ),
        );
      },
    );
    String? banner;
    if (_awaitingRemote && s.updatedAtMs == 0) {
      banner = tr('Đang chờ máy thu ngân… Mở màn bán hàng trên máy thu ngân và bật màn hình phụ');
    } else if (stale) {
      banner = tr('Mất kết nối với máy thu ngân — đang thử lại…');
    }
    return Scaffold(
      backgroundColor: Colors.white,
      // Thông báo nằm trên cùng, đẩy nội dung xuống — không đè lên tiêu đề hóa đơn.
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (banner != null)
            Material(
              color: stale ? SboxColors.warning : SboxColors.brand700,
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  child: Text(
                    banner,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ),
          Expanded(child: body),
        ],
      ),
    );
  }

  // ───────────────────────── Trình chiếu ─────────────────────────

  Widget _buildMediaPane(CustomerDisplayState s, double scale, {bool idle = false}) {
    final items = _promoList;
    if (items.isEmpty) {
      return _buildWelcome(s, scale);
    }
    final item = items[_promoIndex % items.length];
    final hasVideo = _video != null && _video!.value.isInitialized;
    final imageUrl = (item.videoUrl ?? '').trim().isEmpty ? _resolveMediaUrl(item.imageUrl) : '';
    final caption = item.title.trim() == 'Giới thiệu' ? '' : item.title.trim();
    final store = _storeName(s);

    Widget media;
    if (hasVideo) {
      media = Center(
        key: ValueKey('v:$_playingVideoUrl'),
        child: AspectRatio(
          aspectRatio: _video!.value.aspectRatio > 0 ? _video!.value.aspectRatio : 16 / 9,
          child: VideoPlayer(_video!),
        ),
      );
    } else if (imageUrl.isNotEmpty) {
      media = _buildImageSlide(imageUrl, s, scale);
    } else if ((_videoError ?? '').isNotEmpty) {
      media = _buildWelcome(s, scale, hint: _videoError);
    } else {
      // Video đang tải.
      media = const Center(
        key: ValueKey('loading'),
        child: SizedBox(width: 36, height: 36, child: CircularProgressIndicator(color: Colors.white54, strokeWidth: 3)),
      );
    }

    return ColoredBox(
      color: _mediaBg,
      child: Stack(
        fit: StackFit.expand,
        children: [
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 450),
            child: KeyedSubtree(key: ValueKey('m:$_promoIndex:${media.key}'), child: media),
          ),
          if (hasVideo && _soundBlocked)
            Positioned(
              top: 12 * scale,
              right: 12 * scale,
              child: Material(
                color: const Color(0xCC000000),
                borderRadius: BorderRadius.circular(24),
                child: InkWell(
                  borderRadius: BorderRadius.circular(24),
                  onTap: _unblockSound,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.volume_up_rounded, color: Colors.white, size: 20 * scale),
                        const SizedBox(width: 6),
                        Text(tr('Chạm để bật tiếng'),
                            style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          if (caption.isNotEmpty || item.price != null || (idle && store.isNotEmpty))
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: _buildCaption(
                title: caption.isNotEmpty ? caption : store,
                price: item.price,
                scale: scale,
                logo: idle && caption.isEmpty ? _logo(s, 40 * scale, onDark: true) : null,
              ),
            ),
        ],
      ),
    );
  }

  /// Ảnh hiện trọn (không cắt); khoảng trống quanh ảnh lấp bằng chính ảnh đó làm mờ — không còn viền đen
  /// khi ảnh vuông (ảnh hàng hóa) chiếu trên màn ngang.
  /// Giải mã ảnh quảng cáo theo bề ngang màn hình — ảnh chụp điện thoại 12MP giải mã nguyên cỡ
  /// ~48MB, vượt đệm ảnh 16MB của máy RAM thấp → mỗi lần chuyển slide lại giải mã từ đầu.
  int _slideDecodeWidth(BuildContext context) {
    final mq = MediaQuery.of(context);
    return (mq.size.width * mq.devicePixelRatio).round().clamp(320, 2560);
  }

  Widget _buildImageSlide(String url, CustomerDisplayState s, double scale) {
    final decodeW = _slideDecodeWidth(context);
    return Stack(
      key: ValueKey('i:$url'),
      fit: StackFit.expand,
      children: [
        // Nền mờ: giải mã ảnh còn vài chục điểm rồi phóng to kín màn. Trước đây làm mờ (blur) cả màn hình bằng GPU ở
        // từng khung lúc chuyển ảnh — máy T1 / C20 tốn chip liên tục, màn thu ngân bên cạnh giật theo.
        CachedNetworkImage(
          imageUrl: url,
          fit: BoxFit.cover,
          memCacheWidth: 14,
          filterQuality: FilterQuality.high,
          errorWidget: (_, __, ___) => const SizedBox.shrink(),
        ),
        const ColoredBox(color: Color(0x66000000)),
        CachedNetworkImage(
          imageUrl: url,
          fit: BoxFit.contain,
          alignment: Alignment.center,
          memCacheWidth: decodeW,
          fadeInDuration: const Duration(milliseconds: 250),
          errorWidget: (_, __, ___) => _buildWelcome(s, scale, hint: tr('Không tải được ảnh')),
        ),
      ],
    );
  }

  Widget _buildCaption({required String title, double? price, required double scale, Widget? logo}) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x00000000), Color(0xB3000000)],
        ),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(20 * scale, 28 * scale, 20 * scale, 14 * scale),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            if (logo != null) ...[logo, SizedBox(width: 12 * scale)],
            Expanded(
              child: Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w700, height: 1.2),
              ),
            ),
            if (price != null && price > 0) ...[
              const SizedBox(width: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(color: SboxColors.danger, borderRadius: BorderRadius.circular(8)),
                child: Text(
                  _vnd(price),
                  style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w800),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Không có ảnh / video: màn chào sáng màu của cửa hàng (logo cửa hàng, không phải logo SBOX).
  Widget _buildWelcome(CustomerDisplayState s, double scale, {String? hint}) {
    final store = _storeName(s);
    return Container(
      key: ValueKey('welcome:${hint ?? ''}'),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [SboxColors.brand50, Colors.white, SboxColors.brand50],
        ),
      ),
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _logo(s, 112 * scale),
              SizedBox(height: 20 * scale),
              Text(
                store.isNotEmpty ? store : tr('Xin chào quý khách'),
                textAlign: TextAlign.center,
                style: const TextStyle(color: _ink, fontSize: 30, fontWeight: FontWeight.w800, letterSpacing: 0.2),
              ),
              if (store.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  tr('Xin chào quý khách'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: SboxColors.brand600, fontSize: 18, fontWeight: FontWeight.w600),
                ),
              ],
              if ((hint ?? '').isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(hint!, textAlign: TextAlign.center, style: const TextStyle(color: _muted, fontSize: 13)),
              ],
            ],
          ),
        ),
      ),
    );
  }

  // ───────────────────────── Mở bàn ─────────────────────────

  Widget _buildTableWelcome(CustomerDisplayState s, double scale) {
    final table = (s.tableLabel ?? '').trim();
    return Container(
      color: Colors.white,
      padding: EdgeInsets.all(20 * scale),
      child: Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _logo(s, 84 * scale),
              SizedBox(height: 18 * scale),
              Text(tr('Chào mừng quý khách'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: _ink, fontSize: 28, fontWeight: FontWeight.w800)),
              if (_storeName(s).isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(_storeName(s),
                    textAlign: TextAlign.center, style: const TextStyle(color: _muted, fontSize: 16)),
              ],
              if (table.isNotEmpty) ...[
                SizedBox(height: 20 * scale),
                Container(
                  padding: EdgeInsets.symmetric(horizontal: 22 * scale, vertical: 10 * scale),
                  decoration: BoxDecoration(
                    color: SboxColors.brand50,
                    borderRadius: BorderRadius.circular(40),
                    border: Border.all(color: SboxColors.brand200),
                  ),
                  child: Text(table,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: SboxColors.brand700, fontSize: 24, fontWeight: FontWeight.w800)),
                ),
              ],
              if (s.guestCount > 0) ...[
                const SizedBox(height: 10),
                Text(tr('${s.guestCount} khách'),
                    style: const TextStyle(color: SboxColors.slate600, fontSize: 17, fontWeight: FontWeight.w600)),
              ],
              SizedBox(height: 22 * scale),
              Text(tr('Mời quý khách chọn món'),
                  textAlign: TextAlign.center, style: const TextStyle(color: _muted, fontSize: 16)),
            ],
          ),
        ),
      ),
    );
  }

  // ───────────────────────── Hóa đơn ─────────────────────────

  Widget _buildBillPane(CustomerDisplayState s, double scale) {
    final table = (s.tableLabel ?? '').trim();
    final title = table.isEmpty || table == 'Đơn hiện tại' ? tr('Đơn hàng') : table;
    final sub = [
      if ((s.orderNo ?? '').isNotEmpty) s.orderNo!,
      if (s.guestCount > 0) tr('${s.guestCount} khách'),
    ].join(' · ');
    final pad = 14 + 8 * scale;
    final hasAdjust = s.lineDiscount > 0 || s.discount > 0 || s.feeAmount != 0 || s.vatAmount > 0;

    return Container(
      color: Colors.white,
      padding: EdgeInsets.fromLTRB(pad, pad * 0.9, pad, pad * 0.8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _logo(s, 40 * scale),
              SizedBox(width: 10 * scale),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: _ink, fontSize: 19, fontWeight: FontWeight.w800)),
                    Text(
                      sub.isNotEmpty ? sub : _storeName(s),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: _muted, fontSize: 13.5),
                    ),
                  ],
                ),
              ),
              if (s.lines.isNotEmpty)
                Container(
                  padding: EdgeInsets.symmetric(horizontal: 10 * scale, vertical: 4 * scale),
                  decoration: BoxDecoration(color: SboxColors.brand50, borderRadius: BorderRadius.circular(20)),
                  child: Text(tr('${s.itemCount} món'),
                      style: const TextStyle(color: SboxColors.brand700, fontSize: 13, fontWeight: FontWeight.w700)),
                ),
            ],
          ),
          SizedBox(height: 10 * scale),
          Container(height: 1, color: _line),
          Expanded(
            child: s.lines.isEmpty
                ? Center(
                    child: Text(tr('Chưa có món'), style: const TextStyle(color: _muted, fontSize: 18)),
                  )
                : ListView.builder(
                    controller: _billScroll,
                    padding: EdgeInsets.symmetric(vertical: 6 * scale),
                    itemCount: s.lines.length,
                    itemBuilder: (_, i) => _lineRow(s.lines[i], scale, flash: i == _flashIndex),
                  ),
          ),
          Container(height: 1, color: _line),
          SizedBox(height: 8 * scale),
          if (hasAdjust) ...[
            _billRow(tr('Tạm tính'), _vnd(s.subtotal)),
            if (s.lineDiscount > 0) _billRow(tr('Khuyến mãi'), '-${_vnd(s.lineDiscount)}', valueColor: SboxColors.danger),
            if (s.discount > 0) _billRow(tr('Giảm giá'), '-${_vnd(s.discount)}', valueColor: SboxColors.danger),
            if (s.feeAmount != 0) _billRow(tr('Phụ phí / phí giao'), _vnd(s.feeAmount)),
            if (s.vatAmount > 0) _billRow(tr('Thuế VAT'), _vnd(s.vatAmount)),
            SizedBox(height: 4 * scale),
          ],
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Text(tr('TỔNG CỘNG'),
                  style: const TextStyle(color: _ink, fontSize: 17, fontWeight: FontWeight.w800, letterSpacing: 0.3)),
              const SizedBox(width: 10),
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Text(_vnd(s.total),
                      style: const TextStyle(color: SboxColors.brand700, fontSize: 32, fontWeight: FontWeight.w900)),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _lineRow(CustomerDisplayLine l, double scale, {bool flash = false}) {
    final qty = PosQtyRules.format(l.qty);
    final unit = (l.unitLabel ?? '').trim();
    final notes = (l.note ?? '').split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    return AnimatedContainer(
      duration: const Duration(milliseconds: 400),
      margin: EdgeInsets.symmetric(vertical: 2 * scale),
      padding: EdgeInsets.symmetric(horizontal: 8 * scale, vertical: 6 * scale),
      decoration: BoxDecoration(
        color: flash ? SboxColors.brand100 : Colors.white,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            constraints: BoxConstraints(minWidth: 34 * scale),
            padding: EdgeInsets.symmetric(horizontal: 6 * scale, vertical: 2 * scale),
            margin: EdgeInsets.only(top: 1 * scale),
            decoration: BoxDecoration(color: SboxColors.brand50, borderRadius: BorderRadius.circular(6)),
            child: Text('$qty×',
                textAlign: TextAlign.center,
                style: const TextStyle(color: SboxColors.brand700, fontSize: 15, fontWeight: FontWeight.w800)),
          ),
          SizedBox(width: 10 * scale),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: _ink, fontSize: 16.5, fontWeight: FontWeight.w600, height: 1.25)),
                const SizedBox(height: 1),
                Text.rich(
                  TextSpan(children: [
                    if (l.hasLineDiscount)
                      TextSpan(
                        text: '${_money.format(l.listUnitPrice!.round())} ',
                        style: const TextStyle(decoration: TextDecoration.lineThrough, color: SboxColors.slate400),
                      ),
                    TextSpan(text: _vnd(l.unitPrice)),
                    if (unit.isNotEmpty) TextSpan(text: ' / $unit'),
                  ]),
                  style: TextStyle(
                    color: l.hasLineDiscount ? SboxColors.danger : _muted,
                    fontSize: 13,
                    fontWeight: l.hasLineDiscount ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
                for (final n in notes)
                  Text(n,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: SboxColors.slate600, fontSize: 12.5, fontStyle: FontStyle.italic)),
              ],
            ),
          ),
          SizedBox(width: 8 * scale),
          Text(_vnd(l.lineTotal),
              style: const TextStyle(color: _ink, fontSize: 16.5, fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }

  Widget _billRow(String label, String value, {Color? valueColor, double size = 15}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1.5),
      child: Row(
        children: [
          Text(label, style: TextStyle(color: SboxColors.slate600, fontSize: size)),
          const SizedBox(width: 8),
          Expanded(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Text(value,
                  style: TextStyle(color: valueColor ?? _ink, fontSize: size + 1, fontWeight: FontWeight.w700)),
            ),
          ),
        ],
      ),
    );
  }

  // ───────────────────────── Thanh toán ─────────────────────────

  double _due(CustomerDisplayState s) => s.dueAmount ?? s.total;

  Widget _panel({required Color color, required Widget child, required double scale, Key? key}) => ColoredBox(
        key: key,
        color: color,
        child: LayoutBuilder(
          builder: (context, c) => SingleChildScrollView(
            padding: EdgeInsets.symmetric(horizontal: 24 * scale, vertical: 18 * scale),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: math.max(0, c.maxHeight - 36 * scale),
                minWidth: math.max(0, c.maxWidth - 48 * scale),
              ),
              child: Center(child: child),
            ),
          ),
        ),
      );

  Widget _bigMoney(String label, double v, {Color color = _ink, double size = 46}) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: const TextStyle(color: SboxColors.slate600, fontSize: 17, fontWeight: FontWeight.w600)),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(_vnd(v), style: TextStyle(color: color, fontSize: size, fontWeight: FontWeight.w900)),
          ),
        ],
      );

  Widget _paymentsCard(CustomerDisplayState s, double scale, {bool includeChange = true}) {
    final rows = <Widget>[
      if (s.depositAmount > 0) _billRow(tr('Đã đặt cọc'), _vnd(s.depositAmount), size: 16),
      for (final p in s.payments)
        if (p.amount > 0) _billRow(p.label, _vnd(p.amount), size: 16),
    ];
    if (rows.isEmpty && !(includeChange && s.changeAmount > 0)) return const SizedBox.shrink();
    return Container(
      constraints: BoxConstraints(maxWidth: 460 * scale),
      margin: EdgeInsets.only(top: 14 * scale),
      padding: EdgeInsets.symmetric(horizontal: 16 * scale, vertical: 10 * scale),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _line),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ...rows,
          if (includeChange && s.changeAmount > 0) ...[
            if (rows.isNotEmpty) Divider(height: 14 * scale, color: _line),
            Row(
              children: [
                Text(tr('Tiền thối lại'),
                    style: const TextStyle(color: SboxColors.brand700, fontSize: 19, fontWeight: FontWeight.w800)),
                const SizedBox(width: 8),
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: Text(_vnd(s.changeAmount),
                        style: const TextStyle(color: SboxColors.brand700, fontSize: 30, fontWeight: FontWeight.w900)),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCheckoutPanel(CustomerDisplayState s, double scale) {
    return _panel(
      key: const ValueKey('checkout'),
      scale: scale,
      color: SboxColors.brand50,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.point_of_sale_rounded, color: SboxColors.brand600, size: 48 * scale),
          SizedBox(height: 10 * scale),
          _bigMoney(tr('Số tiền cần thanh toán'), _due(s), color: SboxColors.brand800, size: 52),
          _paymentsCard(s, scale),
        ],
      ),
    );
  }

  Widget _buildUnderpaidPanel(CustomerDisplayState s, double scale) {
    final need = s.qrAmount ?? _due(s);
    final got = s.receivedAmount ?? 0;
    final missing = (need - got).clamp(0, double.infinity).toDouble();
    return _panel(
      key: const ValueKey('underpaid'),
      scale: scale,
      color: SboxColors.warningSoft,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.error_outline_rounded, color: SboxColors.warning, size: 64 * scale),
          SizedBox(height: 10 * scale),
          Text(tr('Chuyển khoản chưa đủ'),
              textAlign: TextAlign.center,
              style: const TextStyle(color: SboxColors.warningText, fontSize: 28, fontWeight: FontWeight.w800)),
          SizedBox(height: 16 * scale),
          Container(
            constraints: BoxConstraints(maxWidth: 460 * scale),
            padding: EdgeInsets.symmetric(horizontal: 16 * scale, vertical: 12 * scale),
            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14)),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _billRow(tr('Cần chuyển'), _vnd(need), size: 17),
                _billRow(tr('Đã nhận'), _vnd(got), size: 17),
                Divider(height: 14 * scale, color: _line),
                _billRow(tr('Còn thiếu'), _vnd(missing), valueColor: SboxColors.danger, size: 20),
              ],
            ),
          ),
          SizedBox(height: 14 * scale),
          Text(tr('Vui lòng chờ thu ngân hướng dẫn thanh toán phần còn lại'),
              textAlign: TextAlign.center, style: const TextStyle(color: SboxColors.warningText, fontSize: 16)),
        ],
      ),
    );
  }

  Widget _buildQrPanel(CustomerDisplayState s, double scale) {
    final amount = s.qrAmount ?? _due(s);
    final split = amount + 0.5 < s.total;
    final paidOther = s.payments.where((p) => p.amount > 0).toList();
    final auto = s.qrProvider == 'tingee' || s.qrProvider == 'momo';
    final info = <MapEntry<String, String>>[
      if ((s.bankName ?? '').isNotEmpty) MapEntry(tr('Ngân hàng'), s.bankName!),
      if ((s.accountName ?? '').isNotEmpty) MapEntry(tr('Chủ tài khoản'), s.accountName!),
      if ((s.accountNo ?? '').isNotEmpty) MapEntry(tr('Số tài khoản'), s.accountNo!),
      if ((s.transferNote ?? '').isNotEmpty) MapEntry(tr('Nội dung'), s.transferNote!),
    ];
    return ColoredBox(
      key: const ValueKey('qr-panel'),
      color: SboxColors.brand50,
      child: LayoutBuilder(builder: (context, c) {
        // Chừa chỗ: tiêu đề + số tiền + dòng trạng thái (+ thông tin TK nếu đặt dưới QR).
        final sideInfo = c.maxWidth > c.maxHeight * 1.35 && info.isNotEmpty;
        final reserved = (176 + (split ? 26 : 0) + (sideInfo ? 0 : info.length * 27)) * scale;
        final qr = math
            .min(sideInfo ? c.maxWidth * 0.5 : c.maxWidth * 0.78, c.maxHeight - reserved)
            .clamp(140.0, 640.0)
            .toDouble();
        final qrBox = Container(
          width: qr,
          height: qr,
          padding: EdgeInsets.all(8 * scale),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
            boxShadow: const [BoxShadow(color: Color(0x1A000000), blurRadius: 18, offset: Offset(0, 6))],
          ),
          child: _qrImage(s, qr),
        );
        final infoCol = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: sideInfo ? CrossAxisAlignment.start : CrossAxisAlignment.center,
          children: [
            for (final e in info)
              Padding(
                padding: EdgeInsets.symmetric(vertical: 1.5 * scale),
                child: Text.rich(
                  TextSpan(children: [
                    TextSpan(text: '${e.key}: ', style: const TextStyle(color: SboxColors.slate600)),
                    TextSpan(text: e.value, style: const TextStyle(color: _ink, fontWeight: FontWeight.w700)),
                  ]),
                  textAlign: sideInfo ? TextAlign.start : TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 14.5),
                ),
              ),
          ],
        );
        return SingleChildScrollView(
          padding: EdgeInsets.symmetric(horizontal: 18 * scale, vertical: 14 * scale),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: math.max(0, c.maxHeight - 28 * scale),
              minWidth: math.max(0, c.maxWidth - 36 * scale),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(tr('Quét mã để chuyển khoản'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: _ink, fontSize: 20, fontWeight: FontWeight.w700)),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(_vnd(amount),
                      style: const TextStyle(color: SboxColors.brand800, fontSize: 40, fontWeight: FontWeight.w900)),
                ),
                if (split)
                  Text(
                    [
                      '${tr('Tổng đơn')} ${_vnd(s.total)}',
                      for (final p in paidOther) '${p.label} ${_vnd(p.amount)}',
                    ].join(' · '),
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    style: const TextStyle(color: SboxColors.slate600, fontSize: 14),
                  ),
                SizedBox(height: 10 * scale),
                if (sideInfo)
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      qrBox,
                      SizedBox(width: 20 * scale),
                      Flexible(child: infoCol),
                    ],
                  )
                else ...[
                  qrBox,
                  SizedBox(height: 10 * scale),
                  infoCol,
                ],
                SizedBox(height: 10 * scale),
                _qrStatus(s, auto, scale),
              ],
            ),
          ),
        );
      }),
    );
  }

  Widget _qrStatus(CustomerDisplayState s, bool auto, double scale) {
    final Widget icon;
    final String text;
    final Color color;
    if (s.qrReceived) {
      icon = Icon(Icons.check_circle_rounded, color: SboxColors.success, size: 22 * scale);
      text = tr('Đã nhận tiền — đang hoàn tất đơn');
      color = SboxColors.successText;
    } else if (auto) {
      icon = SizedBox(
        width: 18 * scale,
        height: 18 * scale,
        child: const CircularProgressIndicator(strokeWidth: 2.4, color: SboxColors.brand600),
      );
      text = tr('Đang chờ ngân hàng xác nhận…');
      color = SboxColors.brand700;
    } else {
      icon = Icon(Icons.info_outline_rounded, color: SboxColors.slate600, size: 20 * scale);
      text = tr('Chuyển xong, vui lòng báo thu ngân để xác nhận');
      color = SboxColors.slate700;
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        icon,
        SizedBox(width: 8 * scale),
        Flexible(
          child: Text(text, style: TextStyle(color: color, fontSize: 15, fontWeight: FontWeight.w600)),
        ),
      ],
    );
  }

  /// QR vẽ tại máy từ chuỗi VietQR; máy thu ngân bản cũ chỉ gửi URL ảnh → tải ảnh
  /// (trình duyệt: bản .svg của img.vietqr.io, vì trình duyệt luôn bị chuyển sang SVG).
  Widget _qrImage(CustomerDisplayState s, double size) {
    final payload = (s.qrPayload ?? '').trim();
    if (payload.isNotEmpty) {
      return CustomPaint(painter: _QrPainter(payload), size: Size.square(size));
    }
    final url = (s.paymentQrUrl ?? '').trim();
    final broken = Icon(Icons.qr_code_2, size: size * 0.5, color: _muted);
    if (url.isEmpty) return broken;
    if (kIsWeb && url.contains('img.vietqr.io')) {
      final svg = url.replaceFirst(RegExp(r'\.png(?=\?|$)'), '.svg');
      return SvgPicture.network(svg,
          fit: BoxFit.contain, placeholderBuilder: (_) => const Center(child: CircularProgressIndicator()));
    }
    return CachedNetworkImage(imageUrl: url, fit: BoxFit.contain, errorWidget: (_, __, ___) => broken);
  }

  // ───────────────────────── Đã thanh toán / cảm ơn ─────────────────────────

  Widget _buildPaid(CustomerDisplayState s, double scale) {
    return Container(
      key: const ValueKey('paid'),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [SboxColors.successSoft, Colors.white],
        ),
      ),
      child: _panel(
        scale: scale,
        color: Colors.transparent,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 108 * scale,
              height: 108 * scale,
              decoration: const BoxDecoration(color: SboxColors.success, shape: BoxShape.circle),
              child: Icon(Icons.check_rounded, color: Colors.white, size: 76 * scale),
            ),
            SizedBox(height: 16 * scale),
            Text(tr('Thanh toán thành công'),
                textAlign: TextAlign.center,
                style: const TextStyle(color: SboxColors.successText, fontSize: 32, fontWeight: FontWeight.w900)),
            SizedBox(height: 6 * scale),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(_vnd(s.total),
                  style: const TextStyle(color: _ink, fontSize: 44, fontWeight: FontWeight.w900)),
            ),
            if ((s.orderNo ?? '').isNotEmpty)
              Text('${tr('Hóa đơn')} ${s.orderNo}', style: const TextStyle(color: _muted, fontSize: 15)),
            _paymentsCard(s, scale),
          ],
        ),
      ),
    );
  }

  Widget _buildThanks(CustomerDisplayState s, double scale) {
    final store = _storeName(s);
    return Container(
      key: const ValueKey('thanks'),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [SboxColors.brand50, Colors.white, SboxColors.brand50],
        ),
      ),
      child: _panel(
        scale: scale,
        color: Colors.transparent,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _logo(s, 120 * scale),
            SizedBox(height: 22 * scale),
            Text(tr('Cảm ơn quý khách!'),
                textAlign: TextAlign.center,
                style: const TextStyle(color: SboxColors.brand700, fontSize: 40, fontWeight: FontWeight.w900)),
            SizedBox(height: 8 * scale),
            Text(tr('Hẹn gặp lại quý khách'),
                textAlign: TextAlign.center,
                style: const TextStyle(color: SboxColors.slate600, fontSize: 20, fontWeight: FontWeight.w500)),
            if (store.isNotEmpty) ...[
              SizedBox(height: 18 * scale),
              Text(store, textAlign: TextAlign.center, style: const TextStyle(color: _muted, fontSize: 16)),
            ],
          ],
        ),
      ),
    );
  }
}

/// Vẽ mã QR (ô vuông nguyên điểm, viền trắng) — sắc nét ở mọi cỡ màn, không cần mạng.
class _QrPainter extends CustomPainter {
  _QrPainter(this.data);

  final String data;

  static final _cache = <String, _QrMatrix?>{};

  static _QrMatrix? _matrix(String data) {
    if (_cache.containsKey(data)) return _cache[data];
    _QrMatrix? out;
    try {
      final qr = Barcode.qrCode(errorCorrectLevel: BarcodeQRCorrectionLevel.medium);
      const probe = 100000.0;
      final rowH = qr.make(data, width: probe, height: probe, drawText: false).whereType<BarcodeBar>().first.height;
      final cells = (probe / rowH).round();
      final rects = <Rect>[
        for (final e in qr.make(data, width: cells.toDouble(), height: cells.toDouble(), drawText: false))
          if (e is BarcodeBar && e.black)
            Rect.fromLTWH(e.left.roundToDouble(), e.top.roundToDouble(), e.width.roundToDouble(), e.height.roundToDouble()),
      ];
      out = _QrMatrix(cells, rects);
    } catch (_) {
      out = null;
    }
    if (_cache.length > 16) _cache.clear();
    _cache[data] = out;
    return out;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final m = _matrix(data);
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    if (m == null) return;
    final side = size.shortestSide;
    // Viền trắng 2 ô mỗi bên (khung trắng của thẻ đã có thêm lề).
    var module = (side / (m.cells + 4)).floorToDouble();
    if (module < 1) module = side / (m.cells + 4);
    final ox = ((size.width - m.cells * module) / 2).roundToDouble();
    final oy = ((size.height - m.cells * module) / 2).roundToDouble();
    final ink = Paint()
      ..color = Colors.black
      ..isAntiAlias = false;
    for (final r in m.rects) {
      canvas.drawRect(Rect.fromLTWH(ox + r.left * module, oy + r.top * module, r.width * module, r.height * module), ink);
    }
  }

  @override
  bool shouldRepaint(covariant _QrPainter old) => old.data != data;
}

class _QrMatrix {
  const _QrMatrix(this.cells, this.rects);
  final int cells;
  final List<Rect> rects;
}
