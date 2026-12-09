import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_barcode_scanning/google_mlkit_barcode_scanning.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;

import '../models/auth_session.dart';
import '../models/scan_record.dart';
import '../services/database_service.dart';
import '../services/document_analyzer.dart';
import '../services/export_service.dart';
import '../services/vietsage_api_service.dart';
import 'scan_result_screen.dart';

enum _BatchResultFilter { all, success, duplicate, failed }

enum BatchItemStatus { success, failed }

/// One decoded result (or failure) produced from an uploaded image in a batch.
class BatchScanItem {
  BatchScanItem({
    required this.imagePath,
    required this.fileName,
    required this.status,
    this.record,
    this.errorMessage,
    this.isDuplicate = false,
    this.isDuplicateInHistoryToday = false,
    this.isSavedToHistory = false,
  });

  final String imagePath;
  final String fileName;
  final BatchItemStatus status;
  ScanRecord? record;
  final String? errorMessage;
  bool isDuplicate;
  bool isDuplicateInHistoryToday;
  bool isSavedToHistory;

  String get dedupeKey {
    final r = record;
    if (r == null) return '';
    return '${r.documentType.code}:${r.documentNumber.trim().toUpperCase()}';
  }
}

class BatchScanScreen extends StatefulWidget {
  const BatchScanScreen({
    super.key,
    this.isActive = true,
    required this.onRecordsSaved,
    this.pickImages,
    this.analyzeFile,
    this.insertRecord,
    this.insertRecordResult,
    this.insertStatusLog,
    this.apiService,
  });

  final bool isActive;
  final VoidCallback onRecordsSaved;
  final Future<List<XFile>> Function()? pickImages;
  final Future<ImageAnalysisResult> Function(String filePath)? analyzeFile;
  final Future<ScanRecord> Function(ScanRecord record)? insertRecord;
  final Future<InsertScanResult> Function(ScanRecord record)? insertRecordResult;
  final Future<void> Function(ScanRecord record)? insertStatusLog;
  final VietSageApiService? apiService;

  @override
  State<BatchScanScreen> createState() => _BatchScanScreenState();
}

class _BatchScanScreenState extends State<BatchScanScreen> {
  final ImagePicker _picker = ImagePicker();
  BarcodeScanner? _barcodeScanner;
  TextRecognizer? _textRecognizer;

  final List<BatchScanItem> _items = [];
  final Set<String> _processedImagePaths = {};

  bool _isScanning = false;
  bool _cancelRequested = false;
  bool _isSaving = false;
  bool _isExporting = false;
  bool _isPushingBatch = false;
  bool _skipDuplicates = true;
  bool _hasCompletedFlow = false;
  bool _clearWhenIdle = false;

  MobilePushResult? _lastPushResult;
  int _lastPushedGuestCount = 0;

  int _totalImagesQueued = 0;
  int _processedImagesCount = 0;
  _BatchResultFilter _filter = _BatchResultFilter.all;

  VietSageApiService get _api =>
      widget.apiService ?? VietSageApiService.instance;

  @override
  void initState() {
    super.initState();
    if (widget.analyzeFile == null) {
      _barcodeScanner = BarcodeScanner(formats: [BarcodeFormat.all]);
      _textRecognizer = TextRecognizer(script: TextRecognitionScript.latin);
    }
  }

  @override
  void didUpdateWidget(covariant BatchScanScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isActive && !widget.isActive) {
      if (!_isScanning &&
          !_isPushingBatch &&
          _hasCompletedFlow &&
          _items.isNotEmpty) {
        _resetBatchFields();
      } else if (_isScanning || _isPushingBatch) {
        _clearWhenIdle = true;
      }
    } else if (!oldWidget.isActive && widget.isActive) {
      _clearWhenIdle = false;
    }
  }

  @override
  void dispose() {
    _cancelRequested = true;
    _barcodeScanner?.close();
    _textRecognizer?.close();
    super.dispose();
  }

  void _maybeClearAfterFlowEnds() {
    if (mounted &&
        _clearWhenIdle &&
        !widget.isActive &&
        !_isScanning &&
        !_isPushingBatch) {
      _clearWhenIdle = false;
      _clearBatch();
    }
  }

  Future<InsertScanResult> _persistRecord(ScanRecord record) async {
    final resultInserter = widget.insertRecordResult;
    if (resultInserter != null) {
      return resultInserter(record);
    }
    final inserter = widget.insertRecord;
    if (inserter != null) {
      final saved = await inserter(record);
      return InsertScanResult(record: saved, isDuplicateToday: false);
    }
    return DatabaseService.instance.insertIfNotDuplicateToday(record);
  }

  Future<void> _persistStatusLog(ScanRecord record) async {
    final statusLogger = widget.insertStatusLog;
    if (statusLogger != null) {
      await statusLogger(record);
      return;
    }
    if (widget.insertRecord != null || widget.insertRecordResult != null) {
      return;
    }
    try {
      await DatabaseService.instance.insertStatusLog(record);
    } catch (e) {
      debugPrint('VietSageScan batch status log error: $e');
    }
  }

  Future<ImageAnalysisResult> _runAnalyzeFile(String filePath) {
    final analyzer = widget.analyzeFile;
    if (analyzer != null) return analyzer(filePath);
    return DocumentAnalyzer.analyzeFile(
      filePath: filePath,
      barcodeScanner: _barcodeScanner!,
      textRecognizer: _textRecognizer!,
      includeOcrFallback: true,
    );
  }

  void _recomputeDuplicates() {
    final seenKeys = <String>{};
    for (final item in _items) {
      if (item.status == BatchItemStatus.success && item.record != null) {
        final key = item.dedupeKey;
        if (item.isDuplicateInHistoryToday) {
          item.isDuplicate = true;
        } else if (key.isNotEmpty && !seenKeys.add(key)) {
          item.isDuplicate = true;
        } else {
          item.isDuplicate = false;
        }
      } else {
        item.isDuplicate = false;
      }
    }
  }

  List<BatchScanItem> get _successItems =>
      _items.where((e) => e.status == BatchItemStatus.success).toList();

  List<BatchScanItem> get _duplicateItems => _items
      .where((e) => e.status == BatchItemStatus.success && e.isDuplicate)
      .toList();

  List<BatchScanItem> get _failedItems =>
      _items.where((e) => e.status == BatchItemStatus.failed).toList();

  List<BatchScanItem> get _exportableItems => _items.where((e) {
        if (e.status != BatchItemStatus.success || e.record == null) {
          return false;
        }
        if (_skipDuplicates && e.isDuplicate) return false;
        return true;
      }).toList();

  /// Unique identity documents (`cccd` / `passport`) to push to PC Check-in Box.
  /// Deduplicates within the batch itself, while still including guests that
  /// were already saved in local SQLite history earlier today.
  List<ScanRecord> _collectUniquePushableRecords(
    Iterable<BatchScanItem> items, {
    Set<String>? excludeKeys,
  }) {
    final seen = <String>{...?excludeKeys};
    final records = <ScanRecord>[];
    for (final item in items) {
      final rec = item.record;
      if (item.status != BatchItemStatus.success || rec == null) continue;
      if (rec.documentType == DocumentType.barcode) continue;
      final key = item.dedupeKey;
      if (rec.documentNumber.trim().isNotEmpty && !seen.add(key)) continue;
      records.add(rec);
    }
    return records;
  }

  List<ScanRecord> get _pushableRecords =>
      _collectUniquePushableRecords(_items);

  List<BatchScanItem> get _filteredItems {
    switch (_filter) {
      case _BatchResultFilter.all:
        return _items;
      case _BatchResultFilter.success:
        return _successItems;
      case _BatchResultFilter.duplicate:
        return _duplicateItems;
      case _BatchResultFilter.failed:
        return _failedItems;
    }
  }

  Future<void> _pickAndScanImages({required bool append}) async {
    if (_isScanning) return;

    List<XFile> picked;
    try {
      picked = await (widget.pickImages?.call() ?? _picker.pickMultiImage());
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Không thể mở thư viện ảnh: $e')),
        );
      }
      return;
    }

    if (picked.isEmpty || !mounted) return;

    final seenKeys = <String>{
      if (append)
        for (final item in _items)
          if (item.status == BatchItemStatus.success && item.dedupeKey.isNotEmpty)
            item.dedupeKey,
    };
    final existingPushKeys = <String>{
      if (append)
        for (final item in _items)
          if (item.status == BatchItemStatus.success &&
              item.record != null &&
              item.record!.documentType != DocumentType.barcode &&
              item.record!.documentNumber.trim().isNotEmpty)
            item.dedupeKey,
    };

    setState(() {
      if (!append) {
        _items.clear();
        _processedImagePaths.clear();
        _filter = _BatchResultFilter.all;
        _lastPushResult = null;
        _lastPushedGuestCount = 0;
      }
      _isScanning = true;
      _hasCompletedFlow = false;
      _cancelRequested = false;
      _totalImagesQueued = picked.length;
      _processedImagesCount = 0;
    });

    int autoSavedCount = 0;
    int statusLoggedCount = 0;
    final newItemsThisRun = <BatchScanItem>[];

    for (final xfile in picked) {
      if (_cancelRequested || !mounted) break;

      final filePath = xfile.path;
      final fileName = p.basename(filePath);
      _processedImagePaths.add(filePath);

      try {
        final result = await _runAnalyzeFile(filePath);
        if (!mounted) break;

        if (result.hasRecords) {
          final newItems = <BatchScanItem>[];
          bool imageChangedHistory = false;

          for (final rec in result.records) {
            final key =
                '${rec.documentType.code}:${rec.documentNumber.trim().toUpperCase()}';
            var isDuplicate = key.isNotEmpty && !seenKeys.add(key);
            bool isDuplicateInHistoryToday = false;

            ScanRecord finalRecord = rec;
            bool savedToHistory = false;
            if (!_skipDuplicates || !isDuplicate) {
              try {
                final insertResult = await _persistRecord(
                  rec.copyWith(imagePath: filePath),
                );
                finalRecord = insertResult.record;
                if (insertResult.isDuplicateToday) {
                  isDuplicateInHistoryToday = true;
                  isDuplicate = true;
                  savedToHistory = false;
                  await _persistStatusLog(
                    rec.copyWith(
                      id: null,
                      scanStatus: ScanStatus.duplicate,
                      statusMessage: 'Đã quét trùng trong ngày ($fileName)',
                      imagePath: filePath,
                      scannedAt: DateTime.now(),
                    ),
                  );
                  statusLoggedCount++;
                  imageChangedHistory = true;
                } else {
                  savedToHistory = finalRecord.id != null;
                  if (savedToHistory) {
                    autoSavedCount++;
                    imageChangedHistory = true;
                  }
                }
              } catch (e) {
                debugPrint('VietSageScan batch auto-save error: $e');
              }
            } else {
              await _persistStatusLog(
                rec.copyWith(
                  id: null,
                  scanStatus: ScanStatus.duplicate,
                  statusMessage: 'Trùng trong lô ảnh ($fileName)',
                  imagePath: filePath,
                  scannedAt: DateTime.now(),
                ),
              );
              statusLoggedCount++;
              imageChangedHistory = true;
            }

            newItems.add(
              BatchScanItem(
                imagePath: filePath,
                fileName: fileName,
                status: BatchItemStatus.success,
                record: finalRecord,
                isDuplicate: isDuplicate,
                isDuplicateInHistoryToday: isDuplicateInHistoryToday,
                isSavedToHistory: savedToHistory,
              ),
            );
          }

          newItemsThisRun.addAll(newItems);
          if (!mounted) break;
          setState(() {
            _items.addAll(newItems);
            _processedImagesCount++;
            _recomputeDuplicates();
          });
          if (imageChangedHistory) {
            widget.onRecordsSaved();
          }
        } else {
          final errMsg = result.warningMessage ??
              'Không tìm thấy mã QR / mã vạch / giấy tờ trong ảnh này.';
          await _persistStatusLog(
            ScanRecord(
              documentType: DocumentType.cccd,
              scanSource: ScanSource.gallery,
              documentNumber: '',
              fullName: fileName,
              scanStatus: ScanStatus.failed,
              statusMessage: errMsg,
              imagePath: filePath,
              scannedAt: DateTime.now(),
            ),
          );
          statusLoggedCount++;
          if (!mounted) break;
          setState(() {
            _items.add(
              BatchScanItem(
                imagePath: filePath,
                fileName: fileName,
                status: BatchItemStatus.failed,
                errorMessage: errMsg,
              ),
            );
            _processedImagesCount++;
            _recomputeDuplicates();
          });
          widget.onRecordsSaved();
        }
      } catch (e) {
        if (!mounted) break;
        final errMsg = 'Lỗi xử lý ảnh: $e';
        await _persistStatusLog(
          ScanRecord(
            documentType: DocumentType.cccd,
            scanSource: ScanSource.gallery,
            documentNumber: '',
            fullName: fileName,
            scanStatus: ScanStatus.failed,
            statusMessage: errMsg,
            imagePath: filePath,
            scannedAt: DateTime.now(),
          ),
        );
        statusLoggedCount++;
        if (!mounted) break;
        setState(() {
          _items.add(
            BatchScanItem(
              imagePath: filePath,
              fileName: fileName,
              status: BatchItemStatus.failed,
              errorMessage: errMsg,
            ),
          );
          _processedImagesCount++;
        });
        widget.onRecordsSaved();
      }
    }

    if (mounted) {
      setState(() {
        _isScanning = false;
        _cancelRequested = false;
      });
      if (autoSavedCount > 0 || statusLoggedCount > 0) {
        widget.onRecordsSaved();
      }

      final recordsToAutoPush = _api.isLoggedIn
          ? _collectUniquePushableRecords(
              append ? newItemsThisRun : _items,
              excludeKeys: append ? existingPushKeys : null,
            )
          : const <ScanRecord>[];

      if (recordsToAutoPush.isNotEmpty) {
        await _pushBatchToPc(
          recordsOverride: recordsToAutoPush,
          isAuto: true,
        );
      } else if (autoSavedCount > 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Đã tự động lưu $autoSavedCount kết quả vào Lịch sử!',
            ),
            backgroundColor: const Color(0xFF0F766E),
          ),
        );
        HapticFeedback.mediumImpact();
      }

      if (mounted) {
        _hasCompletedFlow = _items.isNotEmpty;
        _maybeClearAfterFlowEnds();
      }
    }
  }

  Future<void> _saveAllToHistory() async {
    final candidates =
        _exportableItems.where((e) => !e.isSavedToHistory).toList();
    if (candidates.isEmpty || _isSaving) {
      if (mounted && _exportableItems.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Tất cả kết quả hợp lệ đã được lưu vào Lịch sử.'),
          ),
        );
      }
      return;
    }

    setState(() => _isSaving = true);
    int savedCount = 0;
    try {
      for (final item in candidates) {
        final rec = item.record;
        if (rec == null) continue;
        final insertResult = await _persistRecord(rec);
        item.record = insertResult.record;
        if (insertResult.isDuplicateToday) {
          item.isDuplicateInHistoryToday = true;
          item.isDuplicate = true;
          item.isSavedToHistory = false;
        } else {
          item.isSavedToHistory = insertResult.record.id != null;
          if (item.isSavedToHistory) {
            savedCount++;
          }
        }
      }
      if (savedCount > 0) {
        widget.onRecordsSaved();
      }
      await HapticFeedback.mediumImpact();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Đã lưu $savedCount bản ghi vào Lịch sử quét!'),
            backgroundColor: const Color(0xFF0F766E),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Lỗi khi lưu lịch sử: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _pushBatchToPc({
    List<ScanRecord>? recordsOverride,
    bool isAuto = false,
  }) async {
    final records = recordsOverride ?? _pushableRecords;
    if (records.isEmpty || _isPushingBatch || !_api.isLoggedIn) return;
    setState(() {
      _isPushingBatch = true;
      _lastPushedGuestCount = records.length;
    });
    try {
      final res = await _api.pushBatchRecords(records);
      if (!mounted) return;
      setState(() {
        _isPushingBatch = false;
        _lastPushResult = res;
      });
      if (res.delivered) {
        await HapticFeedback.mediumImpact();
        if (!mounted) return;
        final pushedCount =
            res.guestCount > 0 ? res.guestCount : records.length;
        final target = (res.targetLabel != null && res.targetLabel!.isNotEmpty)
            ? res.targetLabel!
            : 'Box Check-in PC';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Đã đẩy $pushedCount khách vào $target!',
            ),
            backgroundColor: const Color(0xFF0F766E),
          ),
        );
      } else if (!isAuto) {
        if (res.isNoActiveCheckInBox) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Máy tính chưa mở hộp Check-in. Hãy mở phòng trên PC rồi bấm Gửi lại.',
              ),
              backgroundColor: Color(0xFFD97706),
            ),
          );
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(res.errorMessage ?? 'Không thể đẩy dữ liệu lên PC.'),
              backgroundColor: Colors.red.shade700,
            ),
          );
        }
      }
    } finally {
      if (mounted && _isPushingBatch) {
        setState(() => _isPushingBatch = false);
      }
      _maybeClearAfterFlowEnds();
    }
  }

  static String _bcaFieldLabel(String field) {
    switch (field) {
      case 'displayName':
        return 'Họ và tên';
      case 'identityNumber':
        return 'Số giấy tờ';
      case 'dateOfBirth':
        return 'Ngày sinh';
      case 'gender':
        return 'Giới tính';
      case 'nationality':
        return 'Quốc tịch';
      case 'residencePlace':
        return 'Nơi cư trú';
      default:
        return field;
    }
  }

  Future<void> _exportExcel() async {
    final records = _exportableItems.map((e) => e.record!).toList();
    if (records.isEmpty || _isExporting) return;
    setState(() => _isExporting = true);
    try {
      await ExportService.instance.exportAndShareExcel(records);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Lỗi xuất Excel: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<void> _exportCsv() async {
    final records = _exportableItems.map((e) => e.record!).toList();
    if (records.isEmpty || _isExporting) return;
    setState(() => _isExporting = true);
    try {
      await ExportService.instance.exportAndShareCsv(records);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Lỗi xuất CSV: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  void _copyAllResults() {
    final records = _exportableItems.map((e) => e.record!).toList();
    if (records.isEmpty) return;
    final buffer = StringBuffer();
    for (int i = 0; i < records.length; i++) {
      if (i > 0) buffer.writeln('\n--------------------\n');
      buffer.writeln('#${i + 1}');
      buffer.write(records[i].toCopyableText());
    }
    Clipboard.setData(ClipboardData(text: buffer.toString()));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Đã copy toàn bộ ${records.length} kết quả!'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _openItemDetail(BatchScanItem item) async {
    final record = item.record;
    if (record == null) return;
    final updated = await ScanResultScreen.open(
      context,
      record: record,
      isEditingExisting: item.isSavedToHistory && record.id != null,
    );
    if (updated != null && mounted) {
      setState(() {
        item.record = updated;
        item.isSavedToHistory = updated.id != null;
        _recomputeDuplicates();
      });
      widget.onRecordsSaved();
    }
  }

  void _removeItem(BatchScanItem item) {
    setState(() {
      _items.remove(item);
      _recomputeDuplicates();
      if (_pushableRecords.isEmpty) {
        _lastPushResult = null;
        _lastPushedGuestCount = 0;
      }
    });
  }

  void _resetBatchFields() {
    _items.clear();
    _processedImagePaths.clear();
    _totalImagesQueued = 0;
    _processedImagesCount = 0;
    _filter = _BatchResultFilter.all;
    _lastPushResult = null;
    _lastPushedGuestCount = 0;
    _hasCompletedFlow = false;
    _clearWhenIdle = false;
  }

  void _clearBatch() {
    setState(_resetBatchFields);
  }

  @override
  Widget build(BuildContext context) {
    final hasItems = _items.isNotEmpty;
    final exportableCount = _exportableItems.length;
    final pushableCount = _pushableRecords.length;
    final unsavedCount =
        _exportableItems.where((e) => !e.isSavedToHistory).length;
    final showPushBanner = !_isScanning &&
        _api.isLoggedIn &&
        (_isPushingBatch || _lastPushResult != null || pushableCount > 0);

    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: const Text(
          'Quét hàng loạt',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        actions: [
          if (hasItems && !_isScanning) ...[
            if (_api.isLoggedIn && pushableCount > 0)
              IconButton(
                tooltip: 'Đẩy cả đoàn lên Box Check-in PC',
                onPressed: _isPushingBatch ? null : _pushBatchToPc,
                icon: _isPushingBatch
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(
                        Icons.send_to_mobile_rounded,
                        color: Color(0xFF0F766E),
                      ),
              ),
            IconButton(
              tooltip: 'Thêm ảnh vào danh sách',
              onPressed: () => _pickAndScanImages(append: true),
              icon: const Icon(Icons.add_photo_alternate_outlined),
            ),
            IconButton(
              tooltip: 'Xóa danh sách hiện tại',
              onPressed: _clearBatch,
              icon: const Icon(Icons.delete_sweep_outlined),
            ),
          ],
        ],
      ),
      body: Column(
        children: [
          if (_isScanning) _buildProgressBanner(),
          if (hasItems) _buildSummaryHeader(),
          if (showPushBanner) _buildPcPushStatusBanner(pushableCount),
          Expanded(
            child: !hasItems && !_isScanning
                ? _buildEmptyState()
                : _buildResultsList(),
          ),
          if (exportableCount > 0 && !_isScanning)
            _buildBottomActionBar(
              exportableCount: exportableCount,
              unsavedCount: unsavedCount,
            ),
        ],
      ),
    );
  }

  Widget _buildPcPushStatusBanner(int pushableCount) {
    const brandTeal = Color(0xFF0F766E);
    final count = pushableCount > 0 ? pushableCount : _lastPushedGuestCount;

    Widget card;
    if (_isPushingBatch) {
      card = Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.grey.shade200),
        ),
        child: Row(
          children: [
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                color: brandTeal,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Đang tự đẩy $_lastPushedGuestCount khách lên Box Check-in PC...',
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF334155),
                ),
              ),
            ),
          ],
        ),
      );
    } else {
      final res = _lastPushResult;
      if (res == null) {
        card = Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.grey.shade200),
          ),
          child: Row(
            children: [
              const Icon(
                Icons.send_to_mobile_rounded,
                size: 20,
                color: brandTeal,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Đẩy $count khách lên Box Check-in PC',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF334155),
                  ),
                ),
              ),
              FilledButton.tonal(
                onPressed: _pushBatchToPc,
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                child: const Text('Đẩy lên PC'),
              ),
            ],
          ),
        );
      } else if (res.delivered) {
        final target = (res.targetLabel != null && res.targetLabel!.isNotEmpty)
            ? res.targetLabel!
            : 'Box Check-in PC';
        final pushedCount = res.guestCount > 0
            ? res.guestCount
            : (_lastPushedGuestCount > 0 ? _lastPushedGuestCount : count);
        final missingLabels =
            res.missingBcaFields.map(_bcaFieldLabel).toList();
        card = Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0xFFF0FDF4),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0xFF86EFAC)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.only(top: 1),
                child: Icon(
                  Icons.check_circle_rounded,
                  size: 20,
                  color: Color(0xFF15803D),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Đã đẩy $pushedCount khách vào $target',
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF14532D),
                      ),
                    ),
                    if (missingLabels.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        'Trên PC cần bổ sung: ${missingLabels.join(', ')}',
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.amber.shade900,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (pushableCount > 0)
                TextButton(
                  onPressed: _pushBatchToPc,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: const Color(0xFF15803D),
                  ),
                  child: const Text('Gửi lại'),
                ),
            ],
          ),
        );
      } else if (res.isNoActiveCheckInBox) {
        card = Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0xFFFFFBEB),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0xFFFCD34D)),
          ),
          child: Row(
            children: [
              const Icon(
                Icons.desktop_access_disabled_rounded,
                size: 20,
                color: Color(0xFFB45309),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Máy tính chưa mở hộp Check-in',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF92400E),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Mở phòng trên PC rồi bấm Gửi lại ($count khách).',
                      style: const TextStyle(
                        fontSize: 12,
                        color: Color(0xFFB45309),
                      ),
                    ),
                  ],
                ),
              ),
              if (pushableCount > 0) ...[
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _pushBatchToPc,
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFFD97706),
                    visualDensity: VisualDensity.compact,
                  ),
                  child: const Text('Gửi lại'),
                ),
              ],
            ],
          ),
        );
      } else {
        card = Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: Colors.red.shade50,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.red.shade200),
          ),
          child: Row(
            children: [
              Icon(
                Icons.warning_amber_rounded,
                size: 20,
                color: Colors.red.shade700,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  res.errorMessage ?? 'Chưa đẩy được dữ liệu lên máy tính.',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: Colors.red.shade800,
                  ),
                ),
              ),
              if (pushableCount > 0) ...[
                const SizedBox(width: 6),
                TextButton(
                  onPressed: _pushBatchToPc,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: Colors.red.shade700,
                  ),
                  child: const Text('Thử gửi lại'),
                ),
              ],
            ],
          ),
        );
      }
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
      child: card,
    );
  }

  Widget _buildEmptyState() {
    const brandTeal = Color(0xFF0F766E);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 420),
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: Colors.grey.shade200),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 76,
                height: 76,
                decoration: BoxDecoration(
                  color: const Color(0xFFCCFBF1),
                  borderRadius: BorderRadius.circular(22),
                ),
                child: const Icon(
                  Icons.burst_mode_rounded,
                  size: 40,
                  color: brandTeal,
                ),
              ),
              const SizedBox(height: 18),
              const Text(
                'Quét QR hàng loạt từ ảnh',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF0F172A),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'Chọn nhiều ảnh cùng lúc từ thư viện. Hệ thống sẽ tự động quét CCCD / VNeID, Hộ chiếu & mã QR, tự động lưu vào Lịch sử và đẩy thẳng lên Box Check-in PC.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.45,
                  color: Colors.blueGrey.shade600,
                ),
              ),
              const SizedBox(height: 18),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: const [
                  _CapabilityChip(
                    icon: Icons.qr_code_2_rounded,
                    label: 'Đa QR / ảnh',
                  ),
                  _CapabilityChip(
                    icon: Icons.badge_outlined,
                    label: 'CCCD / VNeID',
                  ),
                  _CapabilityChip(
                    icon: Icons.table_view_rounded,
                    label: 'Xuất Excel / CSV',
                  ),
                ],
              ),
              const SizedBox(height: 24),
              SizedBox(
                width: double.infinity,
                height: 50,
                child: FilledButton.icon(
                  onPressed: () => _pickAndScanImages(append: false),
                  icon: const Icon(Icons.photo_library_rounded),
                  label: const Text(
                    'Chọn danh sách ảnh để quét',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildProgressBanner() {
    final progress = _totalImagesQueued > 0
        ? (_processedImagesCount / _totalImagesQueued).clamp(0.0, 1.0)
        : null;
    return Container(
      color: const Color(0xFFF0FDFA),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2.4,
                  color: Color(0xFF0F766E),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Đang quét ảnh $_processedImagesCount / $_totalImagesQueued...',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF0F766E),
                  ),
                ),
              ),
              TextButton(
                onPressed: () => setState(() => _cancelRequested = true),
                style: TextButton.styleFrom(
                  foregroundColor: Colors.red.shade600,
                  visualDensity: VisualDensity.compact,
                ),
                child: const Text('Dừng'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 6,
              backgroundColor: const Color(0xFFCCFBF1),
              color: const Color(0xFF0F766E),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSummaryHeader() {
    final totalImages = _processedImagePaths.length;
    final successCount = _successItems.length;
    final duplicateCount = _duplicateItems.length;
    final failedCount = _failedItems.length;

    return Container(
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: Column(
        children: [
          Row(
            children: [
              _StatBox(
                label: 'Ảnh đã quét',
                value: '$totalImages',
                color: const Color(0xFF334155),
              ),
              const SizedBox(width: 8),
              _StatBox(
                label: 'Đọc được',
                value: '$successCount',
                color: const Color(0xFF0F766E),
              ),
              const SizedBox(width: 8),
              _StatBox(
                label: 'Trùng mã',
                value: '$duplicateCount',
                color: const Color(0xFFD97706),
              ),
              const SizedBox(width: 8),
              _StatBox(
                label: 'Không đọc được',
                value: '$failedCount',
                color: const Color(0xFFDC2626),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _resultFilterChip(
                        'Tất cả (${_items.length})',
                        _BatchResultFilter.all,
                      ),
                      const SizedBox(width: 6),
                      _resultFilterChip(
                        'Thành công ($successCount)',
                        _BatchResultFilter.success,
                      ),
                      if (duplicateCount > 0) ...[
                        const SizedBox(width: 6),
                        _resultFilterChip(
                          'Trùng ($duplicateCount)',
                          _BatchResultFilter.duplicate,
                        ),
                      ],
                      if (failedCount > 0) ...[
                        const SizedBox(width: 6),
                        _resultFilterChip(
                          'Lỗi ($failedCount)',
                          _BatchResultFilter.failed,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (duplicateCount > 0) ...[
            const SizedBox(height: 4),
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => setState(() => _skipDuplicates = !_skipDuplicates),
              child: Row(
                children: [
                  SizedBox(
                    height: 30,
                    width: 30,
                    child: Checkbox(
                      value: _skipDuplicates,
                      onChanged: (v) =>
                          setState(() => _skipDuplicates = v ?? true),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Tự động bỏ qua mã trùng khi lưu lịch sử & xuất file',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Colors.blueGrey.shade700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _resultFilterChip(String label, _BatchResultFilter value) {
    final selected = _filter == value;
    return ChoiceChip(
      label: Text(label, style: const TextStyle(fontSize: 12.5)),
      selected: selected,
      visualDensity: VisualDensity.compact,
      onSelected: (_) => setState(() => _filter = value),
    );
  }

  Widget _buildResultsList() {
    final visible = _filteredItems;
    if (visible.isEmpty) {
      return Center(
        child: Text(
          'Không có mục nào trong bộ lọc này.',
          style: TextStyle(color: Colors.blueGrey.shade500),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
      itemCount: visible.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, index) => _buildBatchItemCard(visible[index]),
    );
  }

  Widget _buildBatchItemCard(BatchScanItem item) {
    final isSuccess = item.status == BatchItemStatus.success &&
        item.record != null;
    final r = item.record;

    Color accent = const Color(0xFFDC2626);
    if (isSuccess && r != null) {
      accent = r.documentType == DocumentType.passport
          ? const Color(0xFF0369A1)
          : (r.documentType == DocumentType.barcode
              ? const Color(0xFF7C3AED)
              : const Color(0xFF0F766E));
    }

    return Card(
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: item.isDuplicate
              ? Colors.amber.shade300
              : (isSuccess ? Colors.grey.shade200 : Colors.red.shade100),
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: isSuccess ? () => _openItemDetail(item) : null,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Source image thumbnail
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: 56,
                  height: 56,
                  child: Image.file(
                    File(item.imagePath),
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => Container(
                      color: const Color(0xFFF1F5F9),
                      child: Icon(
                        Icons.image_outlined,
                        color: Colors.blueGrey.shade400,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              // Decoded info
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        _SmallTag(
                          text: isSuccess
                              ? r!.documentType.label
                              : 'Không đọc được',
                          color: accent,
                        ),
                        if (item.isDuplicate)
                          _SmallTag(
                            text: item.isDuplicateInHistoryToday
                                ? 'Trùng hôm nay'
                                : 'Trùng mã',
                            color: const Color(0xFFD97706),
                          ),
                        if (item.isSavedToHistory)
                          const _SmallTag(
                            text: 'Đã lưu',
                            color: Color(0xFF16A34A),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    if (isSuccess && r != null) ...[
                      Text(
                        r.fullName.isNotEmpty ? r.fullName : r.documentNumber,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF0F172A),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        r.documentNumber,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: accent,
                        ),
                      ),
                      if (r.dateOfBirth.isNotEmpty ||
                          r.gender.isNotEmpty ||
                          (r.documentType != DocumentType.barcode &&
                              r.nationality.isNotEmpty)) ...[
                        const SizedBox(height: 2),
                        Text(
                          [
                            if (r.dateOfBirth.isNotEmpty) r.dateOfBirth,
                            if (r.gender.isNotEmpty) r.gender,
                            if (r.documentType != DocumentType.barcode &&
                                r.nationality.isNotEmpty)
                              r.nationality,
                          ].join(' • '),
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey.shade600,
                          ),
                        ),
                      ],
                      if (r.note.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          'Ghi chú: ${r.note}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.amber.shade900,
                          ),
                        ),
                      ],
                    ] else ...[
                      Text(
                        item.errorMessage ?? 'Không đọc được ảnh này.',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: Colors.red.shade700,
                        ),
                      ),
                    ],
                    const SizedBox(height: 4),
                    Text(
                      item.fileName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Colors.grey.shade500,
                      ),
                    ),
                  ],
                ),
              ),
              // Quick item actions
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isSuccess && r != null)
                    IconButton(
                      tooltip: 'Copy',
                      visualDensity: VisualDensity.compact,
                      onPressed: () {
                        Clipboard.setData(
                          ClipboardData(text: r.toCopyableText()),
                        );
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Đã copy kết quả!'),
                            duration: Duration(milliseconds: 1200),
                          ),
                        );
                      },
                      icon: Icon(
                        Icons.copy_rounded,
                        size: 18,
                        color: Colors.blueGrey.shade600,
                      ),
                    ),
                  IconButton(
                    tooltip: 'Bỏ khỏi danh sách',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _removeItem(item),
                    icon: Icon(
                      Icons.close_rounded,
                      size: 18,
                      color: Colors.grey.shade500,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBottomActionBar({
    required int exportableCount,
    required int unsavedCount,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: Colors.grey.shade200)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 8,
            offset: const Offset(0, -2),
          ),
        ],
      ),
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      child: Row(
        children: [
          Expanded(
            flex: 5,
            child: FilledButton.icon(
              onPressed: _isSaving ? null : _saveAllToHistory,
              icon: _isSaving
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : Icon(
                      unsavedCount == 0
                          ? Icons.check_circle_rounded
                          : Icons.save_alt_rounded,
                      size: 18,
                    ),
              label: Text(
                unsavedCount == 0
                    ? 'Đã lưu ($exportableCount)'
                    : 'Lưu lịch sử ($unsavedCount)',
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 4,
            child: FilledButton.tonalIcon(
              onPressed: _isExporting ? null : _exportExcel,
              icon: const Icon(Icons.table_view_rounded, size: 18),
              label: Text(
                'Excel ($exportableCount)',
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          const SizedBox(width: 4),
          PopupMenuButton<String>(
            tooltip: 'Tùy chọn xuất khác',
            icon: const Icon(Icons.more_vert_rounded),
            onSelected: (value) {
              if (value == 'push_pc') _pushBatchToPc();
              if (value == 'csv') _exportCsv();
              if (value == 'copy') _copyAllResults();
              if (value == 'pick_new') _pickAndScanImages(append: false);
            },
            itemBuilder: (_) => [
              if (_api.isLoggedIn && _pushableRecords.isNotEmpty)
                const PopupMenuItem(
                  value: 'push_pc',
                  child: ListTile(
                    leading: Icon(
                      Icons.send_to_mobile_rounded,
                      color: Color(0xFF0F766E),
                    ),
                    title: Text('Đẩy cả đoàn lên Box Check-in PC'),
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
              const PopupMenuItem(
                value: 'csv',
                child: ListTile(
                  leading: Icon(
                    Icons.description_outlined,
                    color: Color(0xFF0369A1),
                  ),
                  title: Text('Xuất file CSV (UTF-8)'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              PopupMenuItem(
                value: 'copy',
                child: ListTile(
                  leading: Icon(
                    Icons.copy_all_rounded,
                    color: Color(0xFF0F766E),
                  ),
                  title: Text('Copy toàn bộ danh sách'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              PopupMenuItem(
                value: 'pick_new',
                child: ListTile(
                  leading: Icon(
                    Icons.photo_library_outlined,
                    color: Color(0xFF475569),
                  ),
                  title: Text('Chọn lô ảnh mới'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _StatBox extends StatelessWidget {
  const _StatBox({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.07),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          children: [
            Text(
              value,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: color,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
                color: Colors.blueGrey.shade700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SmallTag extends StatelessWidget {
  const _SmallTag({required this.text, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _CapabilityChip extends StatelessWidget {
  const _CapabilityChip({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFFF1F5F9),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: const Color(0xFF0F766E)),
          const SizedBox(width: 5),
          Text(
            label,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: Color(0xFF334155),
            ),
          ),
        ],
      ),
    );
  }
}
