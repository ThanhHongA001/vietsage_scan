import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_barcode_scanning/google_mlkit_barcode_scanning.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:permission_handler/permission_handler.dart';

import '../models/auth_session.dart';
import '../models/scan_record.dart';
import '../parsers/cccd_qr_parser.dart';
import '../parsers/mrz_parser.dart';
import '../parsers/vneid_ocr_parser.dart';
import '../services/camera_input_converter.dart';
import '../services/database_service.dart';
import '../services/document_analyzer.dart';
import '../services/vietsage_api_service.dart';
import '../widgets/account_settings_sheet.dart';
import 'recent_scans_screen.dart';
import 'scan_result_screen.dart';

class ScannerScreen extends StatefulWidget {
  const ScannerScreen({
    super.key,
    required this.isActive,
    required this.onRecordSaved,
  });

  final bool isActive;
  final VoidCallback onRecordSaved;

  @override
  State<ScannerScreen> createState() => _ScannerScreenState();
}

class _ScannerScreenState extends State<ScannerScreen>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  CameraController? _cameraController;
  CameraDescription? _cameraDescription;

  late final BarcodeScanner _barcodeScanner;
  late final TextRecognizer _textRecognizer;
  late final AnimationController _laserController;

  static const int _autoCaptureTimeoutSeconds = 15;
  static const MethodChannel _nativeChannel =
      MethodChannel('com.vietsage.vietsage_scan/updater');

  bool _isInitializing = true;
  bool _isCameraInitInProgress = false;
  bool _isRequestingPermission = false;
  bool _permissionDenied = false;
  bool _torchOn = false;
  bool _isProcessingFrame = false;
  bool _isResultScreenOpen = false;
  bool _isPickingImage = false;
  bool _isCapturingPhoto = false;
  int _scanIdleSeconds = 0;
  String? _errorMessage;
  String? _liveNotice;
  Timer? _noticeTimer;
  Timer? _autoCaptureTicker;

  DateTime _lastFrameAnalyzedAt = DateTime.fromMillisecondsSinceEpoch(0);
  String? _lastScannedKey;
  DateTime _lastScannedAt = DateTime.fromMillisecondsSinceEpoch(0);

  // 2-frame consistency buffers for live MRZ & VNeID OCR so a single blurry
  // frame cannot misread an unprotected name line (e.g. TA<< -> TAK<).
  String? _pendingMrzSignature;
  String? _pendingMrzDocNumber;
  int _pendingMrzSameDocCount = 0;
  String? _pendingOcrSignature;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Always scan ALL formats: QR codes, 1D/2D barcodes, CCCD/VNeID, Passport MRZ
    _barcodeScanner = BarcodeScanner(formats: [BarcodeFormat.all]);
    _textRecognizer = TextRecognizer(script: TextRecognitionScript.latin);
    _laserController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    )..repeat(reverse: true);

    if (widget.isActive) {
      _initCamera();
    }
  }

  @override
  void didUpdateWidget(covariant ScannerScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !oldWidget.isActive) {
      _initCamera();
    } else if (!widget.isActive && oldWidget.isActive) {
      _disposeCamera();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!widget.isActive || _isRequestingPermission) return;
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      _disposeCamera();
    } else if (state == AppLifecycleState.resumed) {
      _initCamera();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _noticeTimer?.cancel();
    _stopAutoCaptureTimer();
    _laserController.dispose();
    _disposeCamera();
    _barcodeScanner.close();
    _textRecognizer.close();
    super.dispose();
  }

  void _startAutoCaptureTimer() {
    _autoCaptureTicker?.cancel();
    _scanIdleSeconds = 0;
    _autoCaptureTicker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted ||
          !widget.isActive ||
          _isResultScreenOpen ||
          _isPickingImage ||
          _isCapturingPhoto ||
          _cameraController == null ||
          !_cameraController!.value.isInitialized) {
        return;
      }

      _scanIdleSeconds++;
      if (_scanIdleSeconds >= _autoCaptureTimeoutSeconds) {
        _scanIdleSeconds = 0;
        _captureAndAnalyzeStillPhoto(isAutomatic: true);
      } else if (_scanIdleSeconds >= _autoCaptureTimeoutSeconds - 5) {
        setState(() {});
      }
    });
  }

  void _stopAutoCaptureTimer() {
    _autoCaptureTicker?.cancel();
    _autoCaptureTicker = null;
    _scanIdleSeconds = 0;
  }

  void _resetAutoCaptureCountdown() {
    if (_scanIdleSeconds != 0) {
      _scanIdleSeconds = 0;
      if (mounted) setState(() {});
    }
  }

  Future<void> _initCamera() async {
    if (_isCameraInitInProgress) return;
    if (_cameraController != null && _cameraController!.value.isInitialized) {
      return;
    }

    _isCameraInitInProgress = true;
    try {
      if (mounted) {
        setState(() {
          _isInitializing = true;
          _errorMessage = null;
          _permissionDenied = false;
        });
      }

      _isRequestingPermission = true;
      PermissionStatus status;
      try {
        status = await Permission.camera.status;
        if (!status.isGranted) {
          status = await Permission.camera.request();
        }
      } finally {
        _isRequestingPermission = false;
      }

      if (!mounted || !widget.isActive) return;

      if (!status.isGranted) {
        setState(() {
          _isInitializing = false;
          _permissionDenied = true;
        });
        return;
      }

      await _disposeCamera();

      final cameras = await availableCameras();
      if (!mounted || !widget.isActive) return;

      if (cameras.isEmpty) {
        setState(() {
          _isInitializing = false;
          _errorMessage = 'Không tìm thấy camera trên thiết bị này.';
        });
        return;
      }

      final backCamera = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );

      final controller = CameraController(
        backCamera,
        ResolutionPreset.high,
        enableAudio: false,
        imageFormatGroup: Platform.isAndroid
            ? ImageFormatGroup.nv21
            : ImageFormatGroup.bgra8888,
      );

      await controller.initialize();
      if (!mounted || !widget.isActive) {
        await controller.dispose();
        return;
      }

      try {
        await controller.setFocusMode(FocusMode.auto);
      } catch (_) {}

      _cameraDescription = backCamera;
      _cameraController = controller;

      await controller.startImageStream(_onCameraFrame);
      _startAutoCaptureTimer();

      if (mounted) {
        setState(() {
          _isInitializing = false;
          _torchOn = false;
          _scanIdleSeconds = 0;
        });
      }
    } catch (e) {
      await _disposeCamera();
      if (mounted) {
        setState(() {
          _isInitializing = false;
          _errorMessage = 'Không thể khởi động camera: $e';
        });
      }
    } finally {
      _isCameraInitInProgress = false;
    }
  }

  Future<void> _disposeCamera() async {
    _stopAutoCaptureTimer();
    final ctrl = _cameraController;
    _cameraController = null;
    if (ctrl != null) {
      try {
        if (ctrl.value.isStreamingImages) {
          await ctrl.stopImageStream();
        }
      } catch (_) {}
      try {
        await ctrl.dispose();
      } catch (_) {}
    }
  }

  void _showLiveNotice(String message) {
    if (!mounted) return;
    setState(() => _liveNotice = message);
    _noticeTimer?.cancel();
    _noticeTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _liveNotice = null);
    });
  }

  Future<void> _onCameraFrame(CameraImage image) async {
    if (!widget.isActive ||
        _isResultScreenOpen ||
        _isProcessingFrame ||
        _isPickingImage ||
        _isCapturingPhoto ||
        _cameraController == null ||
        _cameraDescription == null) {
      return;
    }

    final now = DateTime.now();
    if (now.difference(_lastFrameAnalyzedAt).inMilliseconds < 220) {
      return;
    }
    _lastFrameAnalyzedAt = now;
    _isProcessingFrame = true;

    try {
      final inputImage = CameraInputConverter.fromCameraImage(
        image: image,
        camera: _cameraDescription!,
        deviceOrientation: _cameraController!.value.deviceOrientation,
      );
      if (inputImage == null) return;

      final record = await _analyzeInputImage(inputImage, isLiveStream: true);
      if (record != null && mounted && !_isResultScreenOpen) {
        final dedupeKey = '${record.documentType.code}:${record.documentNumber}';
        if (_lastScannedKey == dedupeKey &&
            DateTime.now().difference(_lastScannedAt).inSeconds < 3) {
          return;
        }
        _lastScannedKey = dedupeKey;
        _lastScannedAt = DateTime.now();
        _pendingMrzSignature = null;
        _pendingMrzDocNumber = null;
        _pendingMrzSameDocCount = 0;
        _pendingOcrSignature = null;

        await _handleScanDetected(record);
      }
    } catch (e) {
      debugPrint('VietSageScan frame error: $e');
    } finally {
      _isProcessingFrame = false;
    }
  }

  /// Unified all-in-one analyzer:
  /// 1. CCCD / VNeID QR (and gentle warning for encrypted VNeID home QR)
  /// 2. ICAO 9303 MRZ (Passport TD3 2-line + CCCD back TD1 3-line)
  /// 3. VNeID / CCCD Live OCR fallback
  /// 4. Any 1D / 2D Barcode or generic QR code
  Future<ScanRecord?> _analyzeInputImage(
    InputImage inputImage, {
    required bool isLiveStream,
    bool fromGallery = false,
  }) async {
    Barcode? fallbackBarcode;

    // 1. Scan ALL QR codes & 1D/2D Barcodes first
    final barcodes = await _barcodeScanner.processImage(inputImage);
    for (final barcode in barcodes) {
      final raw = DocumentAnalyzer.decodeBarcodeText(barcode).trim();
      if (raw.isEmpty) continue;

      final result = CccdQrParser.parse(raw);
      if (result.status == CccdQrStatus.success && result.record != null) {
        return fromGallery
            ? result.record!.copyWith(scanSource: ScanSource.gallery)
            : result.record;
      } else if (result.status == CccdQrStatus.vneidEncryptedQr &&
          result.message != null) {
        _showLiveNotice(result.message!);
        continue;
      }

      fallbackBarcode ??= barcode;
    }

    // 2. Run ML Kit Text Recognition for Passport MRZ, CCCD back MRZ, & VNeID OCR
    final recognized = await _textRecognizer.processImage(inputImage);
    final stitchedText = DocumentAnalyzer.extractStitchedOcrText(recognized);
    if (stitchedText.trim().isNotEmpty) {
      final mrzRecord = MrzParser.parseFromOcrText(
        stitchedText,
        allowPassport: true,
        allowIdCard: true,
      );
      if (mrzRecord != null) {
        if (!isLiveStream) {
          return fromGallery
              ? mrzRecord.copyWith(scanSource: ScanSource.gallery)
              : mrzRecord;
        }
        final sig = '${mrzRecord.documentNumber}|${mrzRecord.fullName}';
        if (_pendingMrzSignature == sig) {
          _pendingMrzSignature = null;
          _pendingMrzDocNumber = null;
          _pendingMrzSameDocCount = 0;
          return mrzRecord;
        }
        if (_pendingMrzDocNumber == mrzRecord.documentNumber) {
          _pendingMrzSameDocCount++;
          if (_pendingMrzSameDocCount >= 4) {
            _pendingMrzSignature = null;
            _pendingMrzDocNumber = null;
            _pendingMrzSameDocCount = 0;
            return mrzRecord;
          }
        } else {
          _pendingMrzDocNumber = mrzRecord.documentNumber;
          _pendingMrzSameDocCount = 1;
        }
        _pendingMrzSignature = sig;
        return null;
      }

      final ocrRecord = VneidOcrParser.parseFromOcrText(recognized.text);
      if (ocrRecord != null) {
        if (!isLiveStream) {
          return fromGallery
              ? ocrRecord.copyWith(scanSource: ScanSource.gallery)
              : ocrRecord;
        }
        final sig = '${ocrRecord.documentNumber}|${ocrRecord.fullName}';
        if (_pendingOcrSignature == sig) {
          _pendingOcrSignature = null;
          return ocrRecord;
        } else {
          _pendingOcrSignature = sig;
        }
      }
    }

    // 3. Fallback: Any 1D Barcode (Passport barcode, Code 128, EAN...) or other QR code
    if (fallbackBarcode != null) {
      final raw = DocumentAnalyzer.decodeBarcodeText(fallbackBarcode).trim();
      if (raw.isNotEmpty) {
        return DocumentAnalyzer.buildGenericBarcodeRecord(
          raw: raw,
          format: fallbackBarcode.format,
          isLiveStream: !fromGallery,
        );
      }
    }

    return null;
  }

  /// Auto-captures a high-resolution still photo when live scanning hasn't
  /// decoded a document within 15 seconds (or when triggered manually), then
  /// runs full QR + MRZ + VNeID OCR on the sharp captured image.
  ///
  /// Storage policy:
  /// - Scanned successfully -> SKIP saving photo.
  /// - No code / no document in frame -> SKIP saving photo.
  /// - Has code / ID / Passport in frame BUT failed to decode -> SAVE photo to
  ///   device Gallery (`Pictures/VietSageScan`).
  Future<void> _captureAndAnalyzeStillPhoto({required bool isAutomatic}) async {
    final ctrl = _cameraController;
    if (_isCapturingPhoto ||
        _isResultScreenOpen ||
        _isPickingImage ||
        ctrl == null ||
        !ctrl.value.isInitialized) {
      return;
    }

    setState(() {
      _isCapturingPhoto = true;
      _scanIdleSeconds = 0;
    });

    File? tempFile;
    ScanRecord? detectedRecord;
    bool hasUnreadableCodeOrDoc = false;
    String? savedGalleryPath;

    try {
      if (ctrl.value.isStreamingImages) {
        await ctrl.stopImageStream();
      }
      int waitCycles = 0;
      while (_isProcessingFrame && waitCycles < 15) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        waitCycles++;
      }

      if (!mounted || !widget.isActive || _cameraController != ctrl) return;

      await HapticFeedback.lightImpact();
      final xfile = await ctrl.takePicture();
      tempFile = File(xfile.path);

      final inputImage = InputImage.fromFilePath(xfile.path);
      final inspection = await _analyzeStillCapture(inputImage);
      detectedRecord = inspection.record;
      hasUnreadableCodeOrDoc = inspection.hasUnreadableCodeOrDoc;

      // Save ONLY when a code/document is detected in the photo but unreadable.
      if (detectedRecord == null && hasUnreadableCodeOrDoc) {
        savedGalleryPath = await _savePhotoToDeviceGallery(xfile.path);
      }
    } catch (e) {
      debugPrint('VietSageScan still photo capture error: $e');
      if (mounted) {
        _showLiveNotice('Không thể chụp ảnh hỗ trợ lúc này, đang tiếp tục quét...');
      }
    } finally {
      if (tempFile != null) {
        try {
          if (await tempFile.exists()) {
            await tempFile.delete();
          }
        } catch (_) {}
      }

      if (mounted &&
          widget.isActive &&
          _cameraController == ctrl &&
          ctrl.value.isInitialized &&
          !ctrl.value.isStreamingImages) {
        try {
          await ctrl.startImageStream(_onCameraFrame);
        } catch (e) {
          debugPrint('VietSageScan restart image stream error: $e');
        }
      }

      if (mounted) {
        setState(() {
          _isCapturingPhoto = false;
          _scanIdleSeconds = 0;
        });
      }
    }

    if (!mounted || !widget.isActive) return;

    if (detectedRecord != null) {
      await _handleScanDetected(detectedRecord);
    } else if (hasUnreadableCodeOrDoc) {
      _showLiveNotice(
        savedGalleryPath != null
            ? 'Có mã nhưng chưa đọc được • Đã lưu ảnh vào Thư viện (Pictures/VietSageScan)'
            : 'Có mã nhưng chưa đọc được. Hãy đưa rõ giấy tờ vào khung!',
      );
    } else if (!isAutomatic) {
      _showLiveNotice('Không phát hiện mã hay giấy tờ trong khung hình.');
    }
  }

  /// Runs QR + MRZ + OCR on a high-res still photo and reports whether an
  /// unreadable code/document was present when full parsing returns `null`.
  Future<({ScanRecord? record, bool hasUnreadableCodeOrDoc})>
      _analyzeStillCapture(InputImage inputImage) async {
    Barcode? fallbackBarcode;
    bool hasVneidEncryptedQr = false;

    final barcodes = await _barcodeScanner.processImage(inputImage);
    for (final barcode in barcodes) {
      final raw = DocumentAnalyzer.decodeBarcodeText(barcode).trim();
      if (raw.isEmpty) continue;

      final result = CccdQrParser.parse(raw);
      if (result.status == CccdQrStatus.success && result.record != null) {
        return (record: result.record, hasUnreadableCodeOrDoc: false);
      } else if (result.status == CccdQrStatus.vneidEncryptedQr) {
        hasVneidEncryptedQr = true;
        continue;
      }
      fallbackBarcode ??= barcode;
    }

    final recognized = await _textRecognizer.processImage(inputImage);
    final stitchedText = DocumentAnalyzer.extractStitchedOcrText(recognized);
    if (stitchedText.trim().isNotEmpty) {
      final mrzRecord = MrzParser.parseFromOcrText(
        stitchedText,
        allowPassport: true,
        allowIdCard: true,
      );
      if (mrzRecord != null) {
        return (record: mrzRecord, hasUnreadableCodeOrDoc: false);
      }

      final ocrRecord = VneidOcrParser.parseFromOcrText(recognized.text);
      if (ocrRecord != null) {
        return (record: ocrRecord, hasUnreadableCodeOrDoc: false);
      }
    }

    if (fallbackBarcode != null) {
      final raw = DocumentAnalyzer.decodeBarcodeText(fallbackBarcode).trim();
      if (raw.isNotEmpty) {
        return (
          record: DocumentAnalyzer.buildGenericBarcodeRecord(
            raw: raw,
            format: fallbackBarcode.format,
            isLiveStream: true,
          ),
          hasUnreadableCodeOrDoc: false,
        );
      }
    }

    final looksLikeDoc = DocumentAnalyzer.looksLikeDocumentOrCode(
      ocrText: '$stitchedText\n${recognized.text}',
      barcodeCount: barcodes.length,
      hasVneidEncryptedQr: hasVneidEncryptedQr,
    );
    return (record: null, hasUnreadableCodeOrDoc: looksLikeDoc);
  }

  Future<String?> _savePhotoToDeviceGallery(String tempImagePath) async {
    if (!Platform.isAndroid) return null;
    try {
      final stamp = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
      final fileName = 'VietSageScan_$stamp.jpg';
      final saved = await _nativeChannel.invokeMethod<String>(
        'saveImageToGallery',
        {
          'path': tempImagePath,
          'fileName': fileName,
        },
      );
      return saved;
    } catch (e) {
      debugPrint('VietSageScan saveImageToGallery error: $e');
      return null;
    }
  }

  /// Auto-saves every new scan straight into SQLite history (at most once per
  /// document per calendar day), then opens the detail screen.
  Future<void> _handleScanDetected(ScanRecord record) async {
    _isResultScreenOpen = true;
    _resetAutoCaptureCountdown();
    await HapticFeedback.heavyImpact();
    SystemSound.play(SystemSoundType.click);

    ScanRecord savedRecord = record;
    bool wasAutoSaved = false;
    bool isDuplicateToday = false;
    try {
      final insertResult =
          await DatabaseService.instance.insertIfNotDuplicateToday(record);
      savedRecord = insertResult.record;
      isDuplicateToday = insertResult.isDuplicateToday;
      wasAutoSaved = !isDuplicateToday && savedRecord.id != null;
      if (wasAutoSaved) {
        widget.onRecordSaved();
      }
    } catch (e) {
      debugPrint('VietSageScan auto-save error: $e');
    }

    if (!mounted) {
      _isResultScreenOpen = false;
      return;
    }

    if (!wasAutoSaved && !isDuplicateToday) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Không thể tự động lưu lịch sử. Vui lòng thử quét lại.',
          ),
          backgroundColor: Colors.deepOrange,
        ),
      );
    }

    final updated = await ScanResultScreen.open(
      context,
      record: savedRecord,
      isEditingExisting: wasAutoSaved || isDuplicateToday,
      autoSaved: wasAutoSaved,
      isDuplicateToday: isDuplicateToday,
      autoPushToPc: true,
    );
    _lastScannedAt = DateTime.now();
    _isResultScreenOpen = false;
    _resetAutoCaptureCountdown();

    if (updated != null) {
      widget.onRecordSaved();
      if (mounted) {
        final label = updated.fullName.isNotEmpty
            ? '${updated.fullName} (${updated.documentNumber})'
            : updated.documentNumber;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              wasAutoSaved ? 'Đã cập nhật: $label' : 'Đã lưu: $label',
            ),
            backgroundColor: const Color(0xFF0F766E),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    }
  }

  Future<void> _toggleTorch() async {
    final ctrl = _cameraController;
    if (ctrl == null || !ctrl.value.isInitialized) return;
    try {
      final next = !_torchOn;
      await ctrl.setFlashMode(next ? FlashMode.torch : FlashMode.off);
      if (mounted) setState(() => _torchOn = next);
    } catch (_) {}
  }

  Future<void> _scanFromGallery() async {
    if (_isPickingImage || _isResultScreenOpen) return;
    setState(() => _isPickingImage = true);

    try {
      final picker = ImagePicker();
      final picked = await picker.pickImage(source: ImageSource.gallery);
      if (picked == null) return;

      final inputImage = InputImage.fromFilePath(picked.path);
      final record = await _analyzeInputImage(
        inputImage,
        isLiveStream: false,
        fromGallery: true,
      );
      if (record != null) {
        await _handleScanDetected(record);
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Không đọc được QR, Mã vạch, CCCD/VNeID hay Hộ chiếu trong ảnh này. Hãy chọn ảnh rõ nét hơn.',
            ),
            backgroundColor: Colors.deepOrange,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isPickingImage = false;
          _scanIdleSeconds = 0;
        });
      }
    }
  }

  Future<void> _openRecentScans() async {
    if (_isResultScreenOpen) return;
    _isResultScreenOpen = true;
    _resetAutoCaptureCountdown();
    final changed = await RecentScansScreen.open(context);
    _isResultScreenOpen = false;
    _resetAutoCaptureCountdown();
    if (changed == true) {
      widget.onRecordSaved();
    }
  }

  @override
  Widget build(BuildContext context) {
    final isCameraReady =
        _cameraController != null && _cameraController!.value.isInitialized;

    return Scaffold(
      backgroundColor: const Color(0xFF0B1320),
      body: Stack(
        fit: StackFit.expand,
        children: [
          _buildCameraLayer(),
          if (isCameraReady) _buildScannerOverlay(),
          _buildTopHud(),
          _buildBottomControls(isCameraReady: isCameraReady),
        ],
      ),
    );
  }

  Widget _buildCameraLayer() {
    if (_permissionDenied) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.videocam_off_rounded,
                size: 64,
                color: Colors.white54,
              ),
              const SizedBox(height: 16),
              const Text(
                'VietSage Scan cần quyền Camera',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              const Text(
                'Cấp quyền camera để quét tự động QR, Mã vạch, CCCD, VNeID và Hộ chiếu.',
                style: TextStyle(color: Colors.white70),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: () async {
                  await openAppSettings();
                },
                icon: const Icon(Icons.settings_rounded),
                label: const Text('Mở cài đặt quyền'),
              ),
              const SizedBox(height: 10),
              TextButton(
                onPressed: _initCamera,
                child: const Text('Thử lại'),
              ),
            ],
          ),
        ),
      );
    }

    if (_errorMessage != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.error_outline_rounded,
                size: 56,
                color: Colors.amber,
              ),
              const SizedBox(height: 14),
              Text(
                _errorMessage!,
                style: const TextStyle(color: Colors.white70, fontSize: 13),
                textAlign: TextAlign.center,
                maxLines: 5,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _initCamera,
                child: const Text('Khởi động lại camera'),
              ),
            ],
          ),
        ),
      );
    }

    if (_isInitializing ||
        _cameraController == null ||
        !_cameraController!.value.isInitialized) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: Color(0xFF2DD4BF)),
            SizedBox(height: 14),
            Text(
              'Đang mở camera quét trực tiếp...',
              style: TextStyle(color: Colors.white70),
            ),
          ],
        ),
      );
    }

    final size = MediaQuery.of(context).size;
    final previewSize = _cameraController!.value.previewSize;
    if (previewSize == null) {
      return CameraPreview(_cameraController!);
    }

    final previewRatio = previewSize.height / previewSize.width;
    final screenRatio = size.width / size.height;
    var scale = previewRatio / screenRatio;
    if (scale < 1) scale = 1 / scale;

    return ClipRect(
      child: Transform.scale(
        scale: scale,
        child: Center(child: CameraPreview(_cameraController!)),
      ),
    );
  }

  /// Large, spacious viewfinder frame making it effortless to frame CCCD,
  /// VNeID screens, QR codes, and wide 2-line Passport MRZ.
  Widget _buildScannerOverlay() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final boxWidth = constraints.maxWidth * 0.92;
        final boxHeight = (constraints.maxHeight * 0.54).clamp(
          boxWidth * 0.92,
          boxWidth * 1.18,
        );
        final left = (constraints.maxWidth - boxWidth) / 2;
        final top = ((constraints.maxHeight - boxHeight) / 2 - 14).clamp(
          92.0,
          constraints.maxHeight - boxHeight - 110,
        );
        final scanRect = Rect.fromLTWH(left, top, boxWidth, boxHeight);

        return IgnorePointer(
          child: Stack(
            children: [
              CustomPaint(
                size: Size(constraints.maxWidth, constraints.maxHeight),
                painter: _ScannerOverlayPainter(scanRect: scanRect),
              ),
              AnimatedBuilder(
                animation: _laserController,
                builder: (context, _) {
                  final y = scanRect.top +
                      14 +
                      (scanRect.height - 28) * _laserController.value;
                  return Positioned(
                    left: scanRect.left + 12,
                    top: y,
                    width: scanRect.width - 24,
                    child: Container(
                      height: 2.5,
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          colors: [
                            Colors.transparent,
                            Color(0xFF2DD4BF),
                            Color(0xFF5EEAD4),
                            Color(0xFF2DD4BF),
                            Colors.transparent,
                          ],
                        ),
                        boxShadow: [
                          BoxShadow(
                            color:
                                const Color(0xFF2DD4BF).withValues(alpha: 0.7),
                            blurRadius: 10,
                            spreadRadius: 1,
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _openAccountSheet() async {
    if (_isResultScreenOpen) return;
    _isResultScreenOpen = true;
    await AccountSettingsSheet.open(context);
    _isResultScreenOpen = false;
  }

  /// Top header: clean centered VietSage Scan & active hotel pill (tappable to
  /// switch hotel, toggle desk scope, check PC status, or log out).
  Widget _buildTopHud() {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ValueListenableBuilder<AuthSession?>(
              valueListenable: VietSageApiService.instance.sessionNotifier,
              builder: (context, session, _) {
                final hotelName = session?.selectedHotel?.name ?? '';
                return Center(
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(28),
                      onTap: _openAccountSheet,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.62),
                          borderRadius: BorderRadius.circular(28),
                          border: Border.all(
                            color:
                                const Color(0xFF2DD4BF).withValues(alpha: 0.45),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            ClipOval(
                              child: Container(
                                width: 26,
                                height: 26,
                                color: Colors.white,
                                padding: const EdgeInsets.all(2),
                                child: Image.asset(
                                  'assets/images/vietsage_logo.png',
                                  fit: BoxFit.contain,
                                ),
                              ),
                            ),
                            const SizedBox(width: 9),
                            Flexible(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    'VietSage Scan',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 15,
                                      letterSpacing: 0.2,
                                      height: 1.1,
                                    ),
                                  ),
                                  if (hotelName.isNotEmpty)
                                    Text(
                                      session!.isHotelDeskScope
                                          ? '$hotelName • Quầy chung'
                                          : hotelName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: const Color(0xFF99F6E4)
                                            .withValues(alpha: 0.95),
                                        fontSize: 11,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Icon(
                              Icons.tune_rounded,
                              size: 18,
                              color: Colors.white.withValues(alpha: 0.85),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
            if (_liveNotice != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: Colors.amber.shade800.withValues(alpha: 0.94),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.info_outline_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _liveNotice!,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Bottom action dock: Gallery, High-Res Capture, Flash, and Recent QR, plus
  /// live auto-capture status pill after 10s of scanning without a match.
  Widget _buildBottomControls({required bool isCameraReady}) {
    final remaining = (_autoCaptureTimeoutSeconds - _scanIdleSeconds).clamp(
      1,
      _autoCaptureTimeoutSeconds,
    );
    final showCountdown =
        isCameraReady && !_isCapturingPhoto && _scanIdleSeconds >= 10;

    return Positioned(
      left: 16,
      right: 16,
      bottom: 20,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_isCapturingPhoto || showCountdown) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: const Color(0xFF2DD4BF).withValues(alpha: 0.55),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_isCapturingPhoto)
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Color(0xFF2DD4BF),
                      ),
                    )
                  else
                    const Icon(
                      Icons.camera_alt_rounded,
                      size: 15,
                      color: Color(0xFF2DD4BF),
                    ),
                  const SizedBox(width: 8),
                  Text(
                    _isCapturingPhoto
                        ? 'Đang chụp ảnh nét cao để nhận diện...'
                        : 'Chưa nhận được mã • Tự chụp ảnh sau ${remaining}s',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
          ],
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.64),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.16),
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                Expanded(
                  child: _BottomActionItem(
                    icon: Icons.photo_library_rounded,
                    label: 'Thư viện',
                    onTap: _scanFromGallery,
                  ),
                ),
                Expanded(
                  child: _BottomActionItem(
                    icon: Icons.camera_alt_rounded,
                    label: _isCapturingPhoto ? 'Đang chụp' : 'Chụp ảnh',
                    active: _isCapturingPhoto,
                    onTap: (isCameraReady && !_isCapturingPhoto)
                        ? () => _captureAndAnalyzeStillPhoto(isAutomatic: false)
                        : null,
                  ),
                ),
                Expanded(
                  child: _BottomActionItem(
                    icon: _torchOn
                        ? Icons.flash_on_rounded
                        : Icons.flash_off_rounded,
                    label: _torchOn ? 'Tắt flash' : 'Đèn flash',
                    active: _torchOn,
                    onTap: isCameraReady ? _toggleTorch : null,
                  ),
                ),
                Expanded(
                  child: _BottomActionItem(
                    icon: Icons.qr_code_2_rounded,
                    label: 'QR gần đây',
                    onTap: _openRecentScans,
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

class _BottomActionItem extends StatelessWidget {
  const _BottomActionItem({
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final fg = active
        ? const Color(0xFF5EEAD4)
        : (enabled ? Colors.white : Colors.white38);

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: active
                    ? const Color(0xFF0F766E)
                    : Colors.white.withValues(alpha: 0.12),
                shape: BoxShape.circle,
                border: Border.all(
                  color: active
                      ? const Color(0xFF5EEAD4)
                      : Colors.white.withValues(alpha: 0.2),
                ),
              ),
              child: Icon(icon, color: fg, size: 22),
            ),
            const SizedBox(height: 6),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: fg,
                fontSize: 12,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ScannerOverlayPainter extends CustomPainter {
  _ScannerOverlayPainter({required this.scanRect});
  final Rect scanRect;

  @override
  void paint(Canvas canvas, Size size) {
    final fullRect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(scanRect, const Radius.circular(20));

    final overlayPaint = Paint()..color = Colors.black.withValues(alpha: 0.50);
    final cutoutPath = Path()
      ..addRect(fullRect)
      ..addRRect(rrect)
      ..fillType = PathFillType.evenOdd;
    canvas.drawPath(cutoutPath, overlayPaint);

    final borderPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.32)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    canvas.drawRRect(rrect, borderPaint);

    final cornerPaint = Paint()
      ..color = const Color(0xFF2DD4BF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4.5
      ..strokeCap = StrokeCap.round;

    const cornerLen = 32.0;
    const r = 20.0;
    final l = scanRect.left;
    final t = scanRect.top;
    final ri = scanRect.right;
    final b = scanRect.bottom;

    // Top-left
    canvas.drawPath(
      Path()
        ..moveTo(l, t + cornerLen)
        ..lineTo(l, t + r)
        ..quadraticBezierTo(l, t, l + r, t)
        ..lineTo(l + cornerLen, t),
      cornerPaint,
    );
    // Top-right
    canvas.drawPath(
      Path()
        ..moveTo(ri - cornerLen, t)
        ..lineTo(ri - r, t)
        ..quadraticBezierTo(ri, t, ri, t + r)
        ..lineTo(ri, t + cornerLen),
      cornerPaint,
    );
    // Bottom-left
    canvas.drawPath(
      Path()
        ..moveTo(l, b - cornerLen)
        ..lineTo(l, b - r)
        ..quadraticBezierTo(l, b, l + r, b)
        ..lineTo(l + cornerLen, b),
      cornerPaint,
    );
    // Bottom-right
    canvas.drawPath(
      Path()
        ..moveTo(ri - cornerLen, b)
        ..lineTo(ri - r, b)
        ..quadraticBezierTo(ri, b, ri, b - r)
        ..lineTo(ri, b - cornerLen),
      cornerPaint,
    );
  }

  @override
  bool shouldRepaint(covariant _ScannerOverlayPainter oldDelegate) {
    return oldDelegate.scanRect != scanRect;
  }
}
