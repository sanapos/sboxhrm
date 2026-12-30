import '../config/sbox_app_variant.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:permission_handler/permission_handler.dart';
import '../services/app_permission_service.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import '../utils/app_error_utils.dart';
import '../utils/play_system_ui.dart';

import '../theme/sbox_tokens.dart';
/// iphone-style circular face registration with ML Kit face detection.
/// Only captures when a face is detected AND matches the required direction.
class CircleFaceCaptureWidget extends StatefulWidget {
  final void Function(List<String> images)? onComplete;
  final VoidCallback? onCancel;

  const CircleFaceCaptureWidget({
    super.key,
    this.onComplete,
    this.onCancel,
  });

  static Future<List<String>?> show(BuildContext context) {
    return Navigator.of(context).push<List<String>>(
      PageRouteBuilder(
        opaque: true,
        pageBuilder: (ctx, anim, secAnim) => CircleFaceCaptureWidget(
          onComplete: (images) => Navigator.of(ctx).pop(images),
          onCancel: () => Navigator.of(ctx).pop(),
        ),
        transitionsBuilder: (ctx, anim, secAnim, child) {
          return FadeTransition(opacity: anim, child: child);
        },
      ),
    );
  }

  @override
  State<CircleFaceCaptureWidget> createState() =>
      _CircleFaceCaptureWidgetState();
}

/// Face detection status for UI feedback.
enum _FaceStatus {
  noFace,        // No face detected
  wrongDirection, // Face detected but wrong direction
  aligned,       // Face detected and correct direction
}

enum _AdvanceOutcome { retry, nextStep, allDone }

class _CircleFaceCaptureWidgetState extends State<CircleFaceCaptureWidget>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  CameraController? _cameraController;
  bool _isCameraReady = false;
  String? _cameraError;

  int _currentStep = 0;
  bool _isCapturing = false;
  bool _isAdvancing = false;
  bool _allDone = false;
  final List<String> _capturedImages = [];

  // Face detection
  late final FaceDetector _faceDetector;
  bool _isProcessingFrame = false;
  _FaceStatus _faceStatus = _FaceStatus.noFace;
  String _faceHint = '';
  bool _alignedAtCapture = false;
  int _stepRetryCount = 0;
  // Hold progress: only advances while face is aligned
  double _stepProgress = 0.0;
  Timer? _progressTimer;

  late AnimationController _pulseController;
  late AnimationController _segmentController;
  late AnimationController _successController;
  late Animation<double> _pulseAnim;

  static const _steps = [
    _FaceStep('Nhìn thẳng vào camera', Icons.face, 'front'),
    _FaceStep('Quay mặt sang TRÁI', Icons.chevron_left, 'left'),
    _FaceStep('Quay mặt sang PHẢI', Icons.chevron_right, 'right'),
    _FaceStep('Ngẩng mặt lên TRÊN', Icons.expand_less, 'up'),
    _FaceStep('Cúi mặt xuống DƯỚI', Icons.expand_more, 'down'),
  ];

  // Direction thresholds (euler angles in degrees)
  // headEulerAngleY: left/right — front camera mirrors, normalize via [_normalizeYaw].
  // headEulerAngleX: positive = up, negative = down
  static const double _yawThreshold = 15.0;
  static const double _yawThresholdIos = 10.0;
  static const double _pitchThreshold = 12.0;
  static const double _pitchThresholdIos = 10.0;
  static const double _frontMaxAngle = 14.0;
  static const double _lateralMaxPitchIos = 28.0;
  static const double _minFaceAreaRatioAndroid = 0.05;
  static const double _minFaceAreaRatioIos = 0.03;
  static const double _minSharpnessScoreAndroid = 60.0;
  static const Duration _iosCameraSettleDelay = Duration(milliseconds: 280);
  static const Duration _iosPreCaptureDelay = Duration(milliseconds: 420);
  static const int _progressTicksIos = 32; // ~1.6s hold on iOS
  static const int _progressTicksAndroid = 40;

  @override
  void initState() {
    super.initState();
    _faceDetector = FaceDetector(
      options: FaceDetectorOptions(
        enableClassification: false,
        enableLandmarks: false,
        enableContours: false,
        enableTracking: false,
        performanceMode: FaceDetectorMode.fast,
      ),
    );
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat(reverse: true);
    _pulseAnim = Tween(begin: 1.0, end: 1.06).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
    );
    _segmentController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
    );
    _successController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 800),
    );
    WidgetsBinding.instance.addObserver(this);
    _initCamera();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        _cameraError != null &&
        !_isCameraReady &&
        mounted) {
      _initCamera();
    }
  }

  Future<void> _initCamera() async {
    if (mounted) {
      setState(() {
        _cameraError = null;
        _isCameraReady = false;
      });
    }
    try {
      final status = await AppPermissionService.ensureCameraPermission();
      final allowed = status.isGranted ||
          status.isLimited ||
          await AppPermissionService.hasCameraAccess();
      if (!allowed) {
        if (!mounted) return;
        final needsSettings =
            status.isPermanentlyDenied || status.isRestricted;
        setState(() => _cameraError = needsSettings
            ? SboxAppVariant.rebrand('Cần bật quyền Camera cho SBOX HRM.\n'
                'Vào Cài đặt > Ứng dụng > SBOX HRM > Quyền > Camera → Cho phép.')
            : 'Cần cấp quyền camera để đăng ký khuôn mặt.\n'
                'Nhấn «Thử lại» hoặc cấp quyền khi hệ thống hỏi.');
        return;
      }

      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        if (!mounted) return;
        setState(() => _cameraError = 'Không tìm thấy camera nào.');
        return;
      }

      CameraDescription? frontCamera;
      for (final cam in cameras) {
        if (cam.lensDirection == CameraLensDirection.front) {
          frontCamera = cam;
        }
      }
      final selectedCamera = frontCamera ?? cameras.first;

      _cameraController = CameraController(
        selectedCamera,
        ResolutionPreset.medium, // medium for faster ML processing
        enableAudio: false,
        imageFormatGroup: Platform.isAndroid
            ? ImageFormatGroup.nv21
            : ImageFormatGroup.bgra8888,
      );

      await _cameraController!.initialize();
      try {
        await _cameraController!.lockCaptureOrientation(DeviceOrientation.portraitUp);
      } catch (_) {}

      if (!mounted) return;
      setState(() => _isCameraReady = true);

      // Start image stream for face detection
      await _cameraController!.startImageStream(_onCameraFrame);

      Future.delayed(const Duration(milliseconds: 800), () {
        if (mounted) _startStep();
      });
    } catch (e) {
      debugPrint('📸 Error: $e');
      if (!mounted) return;
      setState(() => _cameraError = AppErrorUtils.cameraMessage(e));
    }
  }

  /// Process each camera frame for face detection.
  void _onCameraFrame(CameraImage image) {
    if (_isProcessingFrame ||
        _isAdvancing ||
        !_isCapturing ||
        _allDone ||
        !mounted) {
      return;
    }
    _isProcessingFrame = true;
    _detectFace(image).then((_) {
      _isProcessingFrame = false;
    });
  }

  Future<void> _detectFace(CameraImage image) async {
    try {
      final inputImage = _buildInputImage(image);
      if (inputImage == null) return;

      final faces = await _faceDetector.processImage(inputImage);

      if (!mounted) return;

      if (faces.isEmpty) {
        _updateFaceStatus(_FaceStatus.noFace, 'Không phát hiện khuôn mặt');
        return;
      }

      if (faces.length > 1) {
        _updateFaceStatus(_FaceStatus.noFace, 'Chỉ được có 1 khuôn mặt');
        return;
      }

      final face = faces.first;
      final rawYaw = face.headEulerAngleY ?? 0.0;
      final pitch = face.headEulerAngleX ?? 0.0;
      final yaw = _normalizeYaw(rawYaw);

      final step = _steps[_currentStep];
      final isAligned = _checkDirection(
        step.direction,
        yaw,
        pitch,
        slack: Platform.isIOS ? 6.0 : 0.0,
        yawThreshold: _activeYawThreshold,
        pitchThreshold: _activePitchThreshold,
        lateralMaxPitch: Platform.isIOS ? _lateralMaxPitchIos : null,
        iosStream: Platform.isIOS,
      );

      if (isAligned) {
        _updateFaceStatus(_FaceStatus.aligned, _getAlignedHint(step.direction));
      } else {
        _updateFaceStatus(
          _FaceStatus.wrongDirection,
          _getDirectionHint(step.direction, yaw, pitch),
        );
      }
    } catch (e) {
      debugPrint('📸 ML Kit error: $e');
    }
  }

  InputImage? _buildInputImage(CameraImage image) {
    final camera = _cameraController!.description;
    final sensorOrientation = camera.sensorOrientation;

    InputImageRotation? rotation;
    if (Platform.isAndroid) {
      // Front camera on Android: rotation = (sensorOrientation + deviceRotation) % 360
      // Since we lock portrait, deviceRotation = 0
      final rotationCompensation = sensorOrientation;
      rotation = InputImageRotationValue.fromRawValue(rotationCompensation);
    } else {
      rotation = InputImageRotationValue.fromRawValue(sensorOrientation);
    }
    if (rotation == null) return null;

    final format = Platform.isAndroid
        ? InputImageFormat.nv21
        : InputImageFormat.bgra8888;

    final plane = image.planes.first;

    return InputImage.fromBytes(
      bytes: plane.bytes,
      metadata: InputImageMetadata(
        size: Size(image.width.toDouble(), image.height.toDouble()),
        rotation: rotation,
        format: format,
        bytesPerRow: plane.bytesPerRow,
      ),
    );
  }

  /// Front camera mirrors preview — invert yaw for live stream pose checks.
  double _normalizeYaw(double yaw) {
    final lens = _cameraController?.description.lensDirection;
    if (lens == CameraLensDirection.front) return -yaw;
    return yaw;
  }

  double get _activeYawThreshold =>
      Platform.isIOS ? _yawThresholdIos : _yawThreshold;

  double get _activePitchThreshold =>
      Platform.isIOS ? _pitchThresholdIos : _pitchThreshold;

  String _directionMismatchMessage(String direction) {
    switch (direction) {
      case 'front':
        return 'Ảnh chưa nhìn thẳng — giữ mặt vuông với camera';
      case 'left':
        return 'Ảnh chưa quay trái đủ — thử lại bước này';
      case 'right':
        return 'Ảnh chưa quay phải đủ — thử lại bước này';
      case 'up':
        return 'Ảnh chưa ngẩng lên đủ — thử lại bước này';
      case 'down':
        return 'Ảnh chưa cúi xuống đủ — thử lại bước này';
      default:
        return 'Tư thế chưa đúng — thử lại bước này';
    }
  }

  /// Check if face direction matches the required step.
  bool _checkDirection(
    String direction,
    double yaw,
    double pitch, {
    double slack = 0,
    double? yawThreshold,
    double? pitchThreshold,
    double? lateralMaxPitch,
    bool iosStream = false,
  }) {
    final yawMin = (yawThreshold ?? _yawThreshold) - slack;
    final pitchMin = (pitchThreshold ?? _pitchThreshold) - slack;
    final maxPitch = lateralMaxPitch ?? double.infinity;

    switch (direction) {
      case 'front':
        return yaw.abs() < _frontMaxAngle + slack &&
            pitch.abs() < _frontMaxAngle + slack;
      case 'left':
        // iOS BGRA live stream reports lateral yaw with opposite sign vs Android.
        if (iosStream) {
          return yaw < -yawMin && pitch.abs() < maxPitch + slack;
        }
        return yaw > yawMin && pitch.abs() < maxPitch + slack;
      case 'right':
        if (iosStream) {
          return yaw > yawMin && pitch.abs() < maxPitch + slack;
        }
        return yaw < -yawMin && pitch.abs() < maxPitch + slack;
      case 'up':
        return pitch > pitchMin;
      case 'down':
        return pitch < -pitchMin;
      default:
        return false;
    }
  }

  String _getAlignedHint(String direction) {
    switch (direction) {
      case 'front':
        return 'Giữ nguyên — đủ sáng, máy ổn định...';
      case 'left': return 'Tốt! Giữ nguyên...';
      case 'right': return 'Tốt! Giữ nguyên...';
      case 'up': return 'Tốt! Giữ nguyên...';
      case 'down': return 'Tốt! Giữ nguyên...';
      default: return '';
    }
  }

  String _getDirectionHint(String direction, double yaw, double pitch) {
    switch (direction) {
      case 'front':
        if (yaw.abs() > pitch.abs()) {
          return yaw > 0 ? 'Quay mặt sang phải thêm' : 'Quay mặt sang trái thêm';
        }
        return pitch > 0 ? 'Cúi mặt xuống thêm' : 'Ngẩng mặt lên thêm';
      case 'left': return 'Quay mặt sang trái nhiều hơn';
      case 'right': return 'Quay mặt sang phải nhiều hơn';
      case 'up': return 'Ngẩng mặt lên cao hơn';
      case 'down': return 'Cúi mặt xuống thấp hơn';
      default: return '';
    }
  }

  void _updateFaceStatus(_FaceStatus status, String hint) {
    if (!mounted) return;
    setState(() {
      _faceStatus = status;
      _faceHint = hint;
    });


  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _progressTimer?.cancel();
    _pulseController.dispose();
    _segmentController.dispose();
    _successController.dispose();
    _faceDetector.close();
    final controller = _cameraController;
    _cameraController = null;
    if (controller != null) {
      if (controller.value.isStreamingImages) {
        controller.stopImageStream().catchError((_) {});
      }
      controller.dispose();
    }
    super.dispose();
  }

  void _startStep() {
    if (_currentStep >= _steps.length || !mounted) return;
    unawaited(_ensureStreamRunning());
    setState(() {
      _isCapturing = true;
      _stepProgress = 0.0;
      _faceStatus = _FaceStatus.noFace;
      _faceHint = '';
      _alignedAtCapture = false;
    });

    // Progress timer: only advances when face is aligned
    const tick = Duration(milliseconds: 50);
    final totalTicks =
        Platform.isIOS ? _progressTicksIos : _progressTicksAndroid;

    _progressTimer?.cancel();
    _progressTimer = Timer.periodic(tick, (t) {
      if (!mounted) { t.cancel(); return; }

      if (_faceStatus == _FaceStatus.aligned) {
        setState(() {
          _stepProgress = (_stepProgress + 1.0 / totalTicks).clamp(0.0, 1.0);
        });
        if (_stepProgress >= 1.0) {
          t.cancel();
          _alignedAtCapture = _faceStatus == _FaceStatus.aligned;
          _captureAndAdvance();
        }
      } else {
        // Slowly decay progress when face not aligned (don't reset instantly)
        if (_stepProgress > 0) {
          setState(() {
            _stepProgress = (_stepProgress - 0.5 / totalTicks).clamp(0.0, 1.0);
          });
        }
      }
    });
  }

  double get _minFaceAreaRatio =>
      Platform.isIOS ? _minFaceAreaRatioIos : _minFaceAreaRatioAndroid;

  Future<void> _captureAndAdvance() async {
    if (_isAdvancing) return;
    _isAdvancing = true;
    if (mounted) {
      setState(() => _faceHint = 'Đang chụp...');
    }
    var outcome = _AdvanceOutcome.retry;
    String? retryReason;
    try {
      final result = await _captureAndAdvanceImpl();
      outcome = result.$1;
      retryReason = result.$2;
    } catch (e, st) {
      debugPrint('📸 Capture advance error: $e\n$st');
      retryReason = 'Chưa chụp được ảnh. Giữ yên máy rồi thử lại.';
    } finally {
      _isAdvancing = false;
    }

    if (!mounted) return;
    switch (outcome) {
      case _AdvanceOutcome.retry:
        _stepRetryCount++;
        setState(() {
          _isCapturing = true;
          _stepProgress = 0.0;
          _faceStatus = _FaceStatus.noFace;
          _faceHint = retryReason ?? 'Ảnh không hợp lệ, vui lòng chụp lại';
        });
        _startStep();
        break;
      case _AdvanceOutcome.nextStep:
        _startStep();
        break;
      case _AdvanceOutcome.allDone:
        break;
    }
  }

  Future<(_AdvanceOutcome, String?)> _captureAndAdvanceImpl() async {
    _progressTimer?.cancel();

    // Stop image stream temporarily for clean capture.
    try {
      await _cameraController?.stopImageStream();
    } catch (_) {}

    if (Platform.isIOS) {
      await Future.delayed(_iosCameraSettleDelay);
    }

    // Let any in-flight ML Kit frame finish before we reuse the detector on JPEG.
    await _waitForFrameProcessing();

    if (Platform.isIOS) {
      await Future.delayed(_iosPreCaptureDelay);
    }

    final stepDirection = _steps[_currentStep].direction;
    String? rejectReason;
    String base64Image = '';
    Uint8List? rawBytes;

    final xFile = await _takePhotoWithRetry();
    if (xFile != null) {
      try {
        rawBytes = await File(xFile.path).readAsBytes();
        rejectReason = await _validateCapturedPhoto(
          xFile.path,
          requiredDirection: stepDirection,
          rawBytes: rawBytes,
        );
        if (rejectReason == null) {
          base64Image = base64Encode(rawBytes);
        } else if (_alignedAtCapture &&
            _shouldTrustLiveAlignment(rejectReason)) {
          // Live stream held pose ~2s; still photo pose checks are often wrong.
          debugPrint(
            '📸 Trust live alignment step=${_currentStep + 1} '
            'after retries ($_stepRetryCount): $rejectReason',
          );
          rejectReason = null;
          base64Image = base64Encode(rawBytes);
        }
      } catch (e) {
        debugPrint('📸 Validate error: $e');
        if (_alignedAtCapture && rawBytes != null) {
          rejectReason = null;
          base64Image = base64Encode(rawBytes);
        } else {
          rejectReason = 'Không thể xử lý ảnh, vui lòng chụp lại';
        }
      } finally {
        try {
          await File(xFile.path).delete();
        } catch (_) {}
      }
    } else if (_alignedAtCapture) {
      rejectReason = 'Không chụp được ảnh — giữ máy ổn định và thử lại';
    } else {
      rejectReason = 'Không chụp được ảnh, vui lòng thử lại';
    }

    if (!_allDone && mounted) {
      if (Platform.isIOS) {
        await Future.delayed(_iosCameraSettleDelay);
      }
      final streamOk = await _restartImageStream();
      if (!streamOk && mounted) {
        setState(() {
          _faceHint = 'Đang khởi động lại camera...';
        });
        await _recoverImageStream();
      }
    }

    if (!mounted) return (_AdvanceOutcome.retry, 'Đã hủy');

    if (rejectReason != null || base64Image.isEmpty) {
      return (_AdvanceOutcome.retry, rejectReason);
    }

    _stepRetryCount = 0;
    _capturedImages.add(base64Image);
    if (Platform.isIOS) {
      HapticFeedback.mediumImpact();
    }
    _segmentController.forward(from: 0);

    await Future.delayed(const Duration(milliseconds: 300));
    if (!mounted) return (_AdvanceOutcome.retry, 'Đã hủy');

    if (_currentStep < _steps.length - 1) {
      setState(() => _currentStep++);
      return (_AdvanceOutcome.nextStep, null);
    }
    _onAllDone();
    return (_AdvanceOutcome.allDone, null);
  }

  static const int _maxStepRetriesAndroid = 2;

  bool _shouldTrustLiveAlignment(String? rejectReason) {
    if (!_alignedAtCapture || rejectReason == null) return false;
    if (Platform.isIOS) {
      // Stream gate is authoritative on iOS; JPEG pose checks are unreliable.
      return true;
    }
    if (_stepRetryCount < _maxStepRetriesAndroid) return false;

    const trusted = {
      'Ảnh chưa nhìn thẳng — giữ mặt vuông với camera',
      'Ảnh chưa quay trái đủ — thử lại bước này',
      'Ảnh chưa quay phải đủ — thử lại bước này',
      'Ảnh chưa ngẩng lên đủ — thử lại bước này',
      'Ảnh chưa cúi xuống đủ — thử lại bước này',
      'Tư thế chưa đúng — thử lại bước này',
      'Ảnh bị mờ — tăng ánh sáng, giữ máy ổn định và thử lại',
    };
    return trusted.contains(rejectReason);
  }

  Future<void> _waitForFrameProcessing() async {
    for (var i = 0; i < 60 && _isProcessingFrame; i++) {
      await Future.delayed(const Duration(milliseconds: 10));
    }
  }

  Future<XFile?> _takePhotoWithRetry() async {
    final controller = _cameraController;
    if (controller == null || !controller.value.isInitialized) return null;

    final attempts = Platform.isIOS ? 3 : 2;
    for (var i = 0; i < attempts; i++) {
      try {
        return await controller
            .takePicture()
            .timeout(const Duration(seconds: 8));
      } catch (e) {
        debugPrint('📸 Capture error (attempt ${i + 1}/$attempts): $e');
        if (i < attempts - 1) {
          await Future.delayed(
            Platform.isIOS
                ? _iosPreCaptureDelay
                : const Duration(milliseconds: 250),
          );
        }
      }
    }
    return null;
  }

  Future<void> _ensureStreamRunning() async {
    final controller = _cameraController;
    if (controller == null || !controller.value.isInitialized) return;
    if (controller.value.isStreamingImages) return;
    final ok = await _restartImageStream();
    if (!ok && mounted) {
      await _recoverImageStream();
    }
  }

  Future<bool> _restartImageStream() async {
    final controller = _cameraController;
    if (controller == null || !controller.value.isInitialized) return false;

    try {
      if (controller.value.isStreamingImages) {
        await controller.stopImageStream();
      }
    } catch (e) {
      debugPrint('📸 Stream stop before restart: $e');
    }

    if (Platform.isIOS) {
      await Future.delayed(_iosCameraSettleDelay);
    }

    for (var i = 0; i < 3; i++) {
      try {
        await controller.startImageStream(_onCameraFrame);
        return true;
      } catch (e) {
        debugPrint('📸 Stream restart error (attempt ${i + 1}/3): $e');
        if (Platform.isIOS) {
          await Future.delayed(_iosCameraSettleDelay);
        }
      }
    }
    return false;
  }

  Future<void> _recoverImageStream() async {
    for (var attempt = 0; attempt < 4 && mounted; attempt++) {
      await Future.delayed(
        Duration(milliseconds: _iosCameraSettleDelay.inMilliseconds * (attempt + 1)),
      );
      if (await _restartImageStream()) {
        if (mounted && _faceHint.startsWith('Đang khởi động lại camera')) {
          setState(() => _faceHint = '');
        }
        return;
      }
    }
    if (!mounted) return;
    setState(() {
      _faceHint = 'Camera chưa sẵn sàng — nhấn Huỷ và thử lại';
    });
  }

  /// Reject blurry frames or photos without a clear single face at the required pose.
  Future<String?> _validateCapturedPhoto(
    String filePath, {
    required String requiredDirection,
    Uint8List? rawBytes,
  }) async {
    // iOS: live stream already enforced pose for ~2s — JPEG re-checks are flaky
    // (EXIF orientation, ML Kit angle mismatch, soft front-camera JPEG).
    if (Platform.isIOS) {
      if (!_alignedAtCapture) {
        return 'Giữ đúng tư thế và ổn định trước khi chụp';
      }
      return _validateCapturedPhotoIos(filePath, rawBytes: rawBytes);
    }

    final inputImage = InputImage.fromFilePath(filePath);
    final faces = await _faceDetector.processImage(inputImage);
    if (faces.isEmpty) {
      return 'Không nhận diện được khuôn mặt — đưa mặt vào khung tròn';
    }
    if (faces.length > 1) {
      return 'Chỉ được có một khuôn mặt trong ảnh';
    }

    final face = faces.first;
    final photoYaw = _normalizeYaw(face.headEulerAngleY ?? 0.0);
    final photoPitch = face.headEulerAngleX ?? 0.0;
    if (!_checkDirection(requiredDirection, photoYaw, photoPitch)) {
      return _directionMismatchMessage(requiredDirection);
    }

    final meta = inputImage.metadata;
    if (meta != null) {
      final imgArea = meta.size.width * meta.size.height;
      if (imgArea > 0) {
        final box = face.boundingBox;
        final faceRatio = (box.width * box.height) / imgArea;
        if (faceRatio < _minFaceAreaRatio) {
          return 'Khuôn mặt quá nhỏ — đưa camera gần hơn';
        }
      }
    }

    final bytes = rawBytes ?? await File(filePath).readAsBytes();
    final sharpness = await _estimateSharpness(bytes);
    if (sharpness < _minSharpnessScoreAndroid) {
      return 'Ảnh bị mờ — tăng ánh sáng, giữ máy ổn định và thử lại';
    }

    return null;
  }

  /// Lightweight JPEG checks on iOS — never re-validate head pose on file.
  Future<String?> _validateCapturedPhotoIos(
    String filePath, {
    Uint8List? rawBytes,
  }) async {
    final bytes = rawBytes ?? await File(filePath).readAsBytes();
    if (bytes.isEmpty) {
      return 'Không chụp được ảnh, vui lòng thử lại';
    }

    try {
      final inputImage = InputImage.fromFilePath(filePath);
      final faces = await _faceDetector.processImage(inputImage);
      if (faces.isEmpty) {
        // Common on iOS: stream sees the face, takePicture JPEG does not.
        debugPrint('📸 iOS JPEG face miss — trusting live alignment gate');
        return null;
      }
      if (faces.length > 1) {
        return 'Chỉ được có một khuôn mặt trong ảnh';
      }

      final meta = inputImage.metadata;
      if (meta != null) {
        final imgArea = meta.size.width * meta.size.height;
        if (imgArea > 0) {
          final box = faces.first.boundingBox;
          final faceRatio = (box.width * box.height) / imgArea;
          if (faceRatio < _minFaceAreaRatio) {
            debugPrint(
              '📸 iOS small face ratio ${faceRatio.toStringAsFixed(3)} — '
              'trusting live alignment gate',
            );
          }
        }
      }
    } catch (e) {
      debugPrint('📸 iOS validate soft-fail: $e');
    }

    return null;
  }

  Future<double> _estimateSharpness(Uint8List jpegBytes) async {
    ui.Image? image;
    try {
      final codec = await ui.instantiateImageCodec(jpegBytes, targetWidth: 240);
      final frame = await codec.getNextFrame();
      image = frame.image;
      final w = image.width;
      final h = image.height;
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null || w < 3 || h < 3) return 0;

      double sum = 0;
      int count = 0;
      double grayAt(int x, int y) {
        final i = (y * w + x) * 4;
        return 0.299 * data.getUint8(i) +
            0.587 * data.getUint8(i + 1) +
            0.114 * data.getUint8(i + 2);
      }

      for (int y = 1; y < h - 1; y += 2) {
        for (int x = 1; x < w - 1; x += 2) {
          final c = grayAt(x, y);
          final lap = (4 * c -
                  grayAt(x - 1, y) -
                  grayAt(x + 1, y) -
                  grayAt(x, y - 1) -
                  grayAt(x, y + 1))
              .abs();
          sum += lap * lap;
          count++;
        }
      }
      return count > 0 ? sum / count : 0;
    } catch (e) {
      debugPrint('📸 Sharpness error: $e');
      return 0;
    } finally {
      image?.dispose();
    }
  }

  void _onAllDone() {
    setState(() {
      _allDone = true;
      _isCapturing = false;
    });
    _progressTimer?.cancel();
    _pulseController.stop();
    _successController.forward();
    unawaited(_stopStreamQuietly());
    Future.delayed(const Duration(milliseconds: 1500), () {
      if (mounted) widget.onComplete?.call(_capturedImages);
    });
  }

  Future<void> _stopStreamQuietly() async {
    final controller = _cameraController;
    if (controller == null || !controller.value.isStreamingImages) return;
    try {
      await controller.stopImageStream();
    } catch (_) {}
  }

  Widget _buildCameraPreview(BoxConstraints constraints) {
    final controller = _cameraController!;
    final double cameraAR = controller.value.aspectRatio;
    final double portraitCameraAR = 1.0 / cameraAR;

    double scaleX = constraints.maxWidth / (constraints.maxHeight * portraitCameraAR);
    double scaleY = 1.0;
    if (scaleX < 1.0) {
      scaleY = 1.0 / scaleX;
      scaleX = 1.0;
    }
    final scale = math.max(scaleX, scaleY);

    return ClipRect(
      child: OverflowBox(
        maxWidth: double.infinity,
        maxHeight: double.infinity,
        child: Transform.scale(
          scale: scale,
          child: Center(
            child: SizedBox(
              width: constraints.maxWidth,
              height: constraints.maxWidth / portraitCameraAR,
              child: CameraPreview(controller),
            ),
          ),
        ),
      ),
    );
  }

  /// Color of circle border based on face status.
  Color get _statusColor {
    switch (_faceStatus) {
      case _FaceStatus.noFace: return SboxColors.danger; // red
      case _FaceStatus.wrongDirection: return const Color(0xFFFBBF24); // yellow
      case _FaceStatus.aligned: return SboxColors.success; // green
    }
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final size = mq.size;
    final circleSize = size.width * 0.72;
    final circleTop = size.height * 0.35;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: kPlayOverlayOnDarkBg,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          fit: StackFit.expand,
          children: [
            // 1. Camera preview
            if (_isCameraReady && _cameraController != null)
              Positioned.fill(
                child: LayoutBuilder(
                  builder: (ctx, constraints) => _buildCameraPreview(constraints),
                ),
              ),

            // 2. Dark overlay with circular hole
            if (_isCameraReady)
              Positioned.fill(
                child: CustomPaint(
                  painter: _CircleCutoutPainter(
                    circleSize: circleSize,
                    centerY: circleTop,
                  ),
                ),
              ),

            // 3. Segmented circle border with pulse + status color
            if (_isCameraReady)
              Positioned(
                left: (size.width - circleSize) / 2,
                top: circleTop - circleSize / 2,
                child: AnimatedBuilder(
                  animation: _pulseAnim,
                  builder: (ctx, child) {
                    return Transform.scale(
                      scale: _allDone ? 1.0 : _pulseAnim.value,
                      child: SizedBox(
                        width: circleSize,
                        height: circleSize,
                        child: CustomPaint(
                          painter: _SegmentedCirclePainter(
                            totalSteps: _steps.length,
                            completedSteps: _capturedImages.length,
                            currentProgress: _isCapturing ? _stepProgress : 0,
                            isComplete: _allDone,
                            activeColor: _statusColor,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),

            // 4. Green checkmark on complete
            if (_allDone)
              Positioned(
                left: 0,
                right: 0,
                top: circleTop - 40,
                child: ScaleTransition(
                  scale: CurvedAnimation(
                    parent: _successController,
                    curve: Curves.elasticOut,
                  ),
                  child: const Center(
                    child: CircleAvatar(
                      radius: 40,
                      backgroundColor: SboxColors.success,
                      child: Icon(Icons.check, color: Colors.white, size: 44),
                    ),
                  ),
                ),
              ),

            // 5. Face status hint (below circle)
            if (_isCameraReady && !_allDone && (_isCapturing || _isAdvancing))
              Positioned(
                left: 24,
                right: 24,
                top: circleTop + circleSize / 2 + 16,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 200),
                  child: Container(
                    key: ValueKey('$_faceHint|$_isAdvancing'),
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                    decoration: BoxDecoration(
                      color: _statusColor.withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(24),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          _isAdvancing
                              ? Icons.camera_alt
                              : _faceStatus == _FaceStatus.noFace
                                  ? Icons.face_retouching_off
                                  : _faceStatus == _FaceStatus.wrongDirection
                                      ? Icons.warning_amber_rounded
                                      : Icons.check_circle,
                          color: Colors.white,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            tr(_faceHint.isEmpty ? '...' : _faceHint),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

            // 6. Bottom instruction panel
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: _buildBottomPanel(mq.padding.bottom),
            ),

            // 7. Close button
            Positioned(
              top: mq.padding.top + 8,
              left: 8,
              child: IconButton(
                onPressed: widget.onCancel,
                icon: Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: SboxColors.textMuted,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: const Icon(Icons.close, color: Colors.white, size: 24),
                ),
              ),
            ),

            // 8. Camera error
            if (_cameraError != null)
              Center(
                child: Container(
                  margin: const EdgeInsets.all(32),
                  padding: const EdgeInsets.all(24),
                  decoration: BoxDecoration(
                    color: SboxColors.text,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.camera_alt_outlined,
                          color: Colors.white54, size: 48),
                      const SizedBox(height: 16),
                      Text(
                        tr(_cameraError!),
                        style: const TextStyle(color: Colors.white, fontSize: 16),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 20),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          ElevatedButton(
                            onPressed: _initCamera,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.white24,
                              foregroundColor: Colors.white,
                            ),
                            child: Text(tr('Thử lại')),
                          ),
                          const SizedBox(width: 12),
                          ElevatedButton(
                            onPressed: () => openAppSettings(),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.white24,
                              foregroundColor: Colors.white,
                            ),
                            child: Text(tr('Mở Cài đặt')),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),

            // 9. Loading indicator
            if (!_isCameraReady && _cameraError == null)
              Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(color: Colors.white),
                    SizedBox(height: 16),
                    Text(tr('Đang mở camera...'),
                      style: TextStyle(color: Colors.white70, fontSize: 16),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildBottomPanel(double bottomPadding) {
    final step = _currentStep < _steps.length ? _steps[_currentStep] : null;

    return Container(
      padding: EdgeInsets.fromLTRB(24, 28, 24, bottomPadding + 24),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.transparent, SboxColors.textMuted, SboxColors.textSecondary],
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Step dots
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: List.generate(_steps.length, (i) {
              final done = i < _capturedImages.length;
              final current = i == _currentStep && !_allDone;
              return AnimatedContainer(
                duration: const Duration(milliseconds: 300),
                width: current ? 28 : 10,
                height: 10,
                margin: const EdgeInsets.symmetric(horizontal: 4),
                decoration: BoxDecoration(
                  color: done
                      ? SboxColors.success
                      : current
                          ? Colors.white
                          : Colors.white24,
                  borderRadius: BorderRadius.circular(6),
                ),
              );
            }),
          ),
          const SizedBox(height: 20),

          if (_allDone)
            Text(tr('Đăng ký khuôn mặt hoàn tất!'),
              style: TextStyle(
                color: SboxColors.success,
                fontSize: 22,
                fontWeight: FontWeight.bold,
              ),
            )
          else if (step != null) ...[
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(step.icon, color: Colors.white, size: 28),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    tr(step.instruction),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(tr('Bước ${_currentStep + 1} / ${_steps.length}'),
              style: const TextStyle(color: Colors.white54, fontSize: 14),
            ),
          ],

          const SizedBox(height: 20),
          if (!_allDone)
            TextButton(
              onPressed: widget.onCancel,
              child: Text(tr('Huỷ bỏ'),
                style: TextStyle(color: Colors.white54, fontSize: 16),
              ),
            ),
        ],
      ),
    );
  }
}

class _FaceStep {
  final String instruction;
  final IconData icon;
  final String direction;
  const _FaceStep(this.instruction, this.icon, this.direction);
}

class _CircleCutoutPainter extends CustomPainter {
  final double circleSize;
  final double centerY;
  _CircleCutoutPainter({required this.circleSize, required this.centerY});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, centerY);
    final radius = circleSize / 2;
    final path = Path()
      ..addRect(Rect.fromLTWH(0, 0, size.width, size.height))
      ..addOval(Rect.fromCircle(center: center, radius: radius))
      ..fillType = PathFillType.evenOdd;
    canvas.drawPath(path, Paint()..color = Colors.black.withValues(alpha: 0.4));
  }

  @override
  bool shouldRepaint(covariant _CircleCutoutPainter old) =>
      old.circleSize != circleSize || old.centerY != centerY;
}

class _SegmentedCirclePainter extends CustomPainter {
  final int totalSteps;
  final int completedSteps;
  final double currentProgress;
  final bool isComplete;
  final Color activeColor;

  _SegmentedCirclePainter({
    required this.totalSteps,
    required this.completedSteps,
    required this.currentProgress,
    required this.isComplete,
    this.activeColor = Colors.white,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2 - 4;
    const strokeWidth = 5.0;
    const gapDegrees = 6.0;
    final segmentDegrees = (360 - gapDegrees * totalSteps) / totalSteps;

    for (int i = 0; i < totalSteps; i++) {
      final startAngle =
          (-90 + i * (segmentDegrees + gapDegrees)) * math.pi / 180;

      Color color;
      double sweepFraction = 1.0;

      if (isComplete) {
        color = SboxColors.success;
      } else if (i < completedSteps) {
        color = SboxColors.success;
      } else if (i == completedSteps) {
        color = activeColor;
        sweepFraction = currentProgress;
      } else {
        color = Colors.white24;
      }

      final sweepAngle = segmentDegrees * sweepFraction * math.pi / 180;

      if (i == completedSteps && !isComplete) {
        canvas.drawArc(
          Rect.fromCircle(center: center, radius: radius),
          startAngle,
          segmentDegrees * math.pi / 180,
          false,
          Paint()
            ..color = Colors.white24
            ..style = PaintingStyle.stroke
            ..strokeWidth = strokeWidth
            ..strokeCap = StrokeCap.round,
        );
      }

      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        startAngle,
        sweepAngle,
        false,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = strokeWidth
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _SegmentedCirclePainter old) =>
      old.completedSteps != completedSteps ||
      old.currentProgress != currentProgress ||
      old.isComplete != isComplete ||
      old.activeColor != activeColor;
}
