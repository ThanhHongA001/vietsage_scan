import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../models/auth_session.dart';
import '../models/scan_record.dart';
import '../services/database_service.dart';
import '../services/vietsage_api_service.dart';

/// Dedicated full-screen page shown immediately after a successful scan
/// (CCCD / VNeID / Passport / Barcode / QR) or when opening a history record.
///
/// Document fields extracted from the scan are strictly read-only (1 field per
/// full-width row so no content is clipped). Only the hotel note field can be
/// edited by the user.
class ScanResultScreen extends StatefulWidget {
  const ScanResultScreen({
    super.key,
    required this.initialRecord,
    this.isEditingExisting = false,
    this.autoSaved = false,
    this.isDuplicateToday = false,
    this.autoPushToPc = false,
    this.apiService,
  });

  final ScanRecord initialRecord;
  final bool isEditingExisting;
  final bool autoSaved;
  final bool isDuplicateToday;
  final bool autoPushToPc;
  final VietSageApiService? apiService;

  static Future<ScanRecord?> open(
    BuildContext context, {
    required ScanRecord record,
    bool isEditingExisting = false,
    bool autoSaved = false,
    bool isDuplicateToday = false,
    bool autoPushToPc = false,
  }) {
    return Navigator.of(context).push<ScanRecord>(
      MaterialPageRoute(
        builder: (_) => ScanResultScreen(
          initialRecord: record,
          isEditingExisting: isEditingExisting,
          autoSaved: autoSaved,
          isDuplicateToday: isDuplicateToday,
          autoPushToPc: autoPushToPc,
        ),
      ),
    );
  }

  @override
  State<ScanResultScreen> createState() => _ScanResultScreenState();
}

class _ScanResultScreenState extends State<ScanResultScreen> {
  late final TextEditingController _noteCtrl;
  late String _lastSavedNote;
  Timer? _noteSaveDebounce;

  bool _isClosing = false;
  bool _noteAutoSavedBadge = false;
  bool _showRawData = false;
  bool _isPushingToPc = false;
  MobilePushResult? _pushResult;

  VietSageApiService get _api =>
      widget.apiService ?? VietSageApiService.instance;

  bool get _canPushToPc =>
      _api.isLoggedIn &&
      widget.initialRecord.documentType != DocumentType.barcode;

  @override
  void initState() {
    super.initState();
    final r = widget.initialRecord;
    _noteCtrl = TextEditingController(text: r.note);
    _lastSavedNote = r.note.trim();
    _showRawData = r.documentType == DocumentType.barcode;

    if (widget.autoPushToPc && _canPushToPc) {
      _pushToPc();
    }
  }

  Future<void> _pushToPc() async {
    if (_isPushingToPc || !_canPushToPc) return;
    setState(() => _isPushingToPc = true);

    final result = await _api.pushScanRecord(widget.initialRecord);
    if (!mounted) return;

    setState(() {
      _isPushingToPc = false;
      _pushResult = result;
    });

    if (result.delivered) {
      await HapticFeedback.mediumImpact();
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

  @override
  void dispose() {
    _noteSaveDebounce?.cancel();
    _noteCtrl.dispose();
    super.dispose();
  }

  ScanRecord _buildUpdatedRecord() {
    return widget.initialRecord.copyWith(
      note: _noteCtrl.text.trim(),
    );
  }

  void _onNoteChanged(String _) {
    if (_noteAutoSavedBadge) {
      setState(() => _noteAutoSavedBadge = false);
    }
    _noteSaveDebounce?.cancel();
    if (widget.initialRecord.id == null) return;
    _noteSaveDebounce = Timer(const Duration(milliseconds: 450), () {
      _persistNoteIfChanged(showBadge: true);
    });
  }

  Future<ScanRecord?> _persistNoteIfChanged({bool showBadge = false}) async {
    final trimmed = _noteCtrl.text.trim();
    if (trimmed == _lastSavedNote) return null;

    final updated = _buildUpdatedRecord();
    if (updated.id != null) {
      await DatabaseService.instance.update(updated);
      _lastSavedNote = trimmed;
      if (showBadge && mounted) {
        setState(() => _noteAutoSavedBadge = true);
      }
      return updated;
    }
    return updated;
  }

  Future<void> _closeScreen() async {
    if (_isClosing) return;
    _isClosing = true;
    _noteSaveDebounce?.cancel();
    try {
      final saved = await _persistNoteIfChanged();
      final resultRecord = saved ??
          (_noteCtrl.text.trim() != widget.initialRecord.note.trim()
              ? _buildUpdatedRecord()
              : null);
      if (mounted) {
        Navigator.of(context).pop(resultRecord);
      }
    } finally {
      _isClosing = false;
    }
  }

  void _copyAll() {
    final text = _buildUpdatedRecord().toCopyableText();
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Đã copy toàn bộ thông tin!'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  void _copySingle(String label, String value) {
    if (value.trim().isEmpty) return;
    Clipboard.setData(ClipboardData(text: value.trim()));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Đã copy $label'),
        duration: const Duration(milliseconds: 1400),
      ),
    );
  }

  List<_InfoItem> _buildInfoItems(ScanRecord r) {
    final isPassport = r.documentType == DocumentType.passport;
    final isBarcode = r.documentType == DocumentType.barcode;

    if (isBarcode) {
      return [
        _InfoItem(
          label: 'Giá trị mã vạch / QR',
          value: r.documentNumber,
          icon: Icons.numbers_rounded,
          bold: true,
        ),
        if (r.fullName.isNotEmpty)
          _InfoItem(
            label: 'Loại / Định dạng mã',
            value: r.fullName,
            icon: Icons.category_outlined,
          ),
      ];
    }

    return [
      _InfoItem(
        label: isPassport ? 'Số hộ chiếu' : 'Số CCCD / Định danh',
        value: r.documentNumber,
        icon: Icons.numbers_rounded,
        bold: true,
      ),
      _InfoItem(
        label: 'Họ và tên',
        value: r.fullName,
        icon: Icons.person_rounded,
        bold: true,
      ),
      _InfoItem(
        label: 'Ngày sinh',
        value: r.dateOfBirth,
        icon: Icons.cake_outlined,
      ),
      _InfoItem(
        label: 'Giới tính',
        value: r.gender,
        icon: Icons.wc_rounded,
      ),
      _InfoItem(
        label: 'Quốc tịch',
        value: r.nationality,
        icon: Icons.public_rounded,
      ),
      if (r.oldIdNumber.isNotEmpty)
        _InfoItem(
          label: isPassport ? 'Số CCCD / Cá nhân' : 'Số CMND cũ',
          value: r.oldIdNumber,
          icon: Icons.credit_card_outlined,
        ),
      if (r.issueDate.isNotEmpty)
        _InfoItem(
          label: 'Ngày cấp',
          value: r.issueDate,
          icon: Icons.event_available_outlined,
        ),
      if (r.expiryDate.isNotEmpty)
        _InfoItem(
          label: 'Có giá trị đến',
          value: r.expiryDate,
          icon: Icons.event_busy_outlined,
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.initialRecord;
    final isPassport = r.documentType == DocumentType.passport;
    final isBarcode = r.documentType == DocumentType.barcode;

    final Color accent;
    final IconData headerIcon;
    if (isPassport) {
      accent = const Color(0xFF0369A1);
      headerIcon = Icons.menu_book_rounded;
    } else if (isBarcode) {
      accent = const Color(0xFF7C3AED);
      headerIcon = Icons.qr_code_2_rounded;
    } else {
      accent = const Color(0xFF0F766E);
      headerIcon = Icons.badge_rounded;
    }

    final timeStr = DateFormat('dd/MM/yyyy HH:mm:ss').format(r.scannedAt);
    final infoItems = _buildInfoItems(r);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _closeScreen();
        }
      },
      child: Scaffold(
        backgroundColor: const Color(0xFFF8FAFC),
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed: _closeScreen,
          ),
          title: Text(
            widget.isEditingExisting
                ? 'Thông tin chi tiết'
                : 'Kết quả nhận diện',
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          actions: [
            IconButton(
              tooltip: 'Copy toàn bộ',
              onPressed: _copyAll,
              icon: const Icon(Icons.copy_all_rounded),
            ),
          ],
        ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
        children: [
          // Summary Hero Card
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [accent, accent.withValues(alpha: 0.82)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(20),
              boxShadow: [
                BoxShadow(
                  color: accent.withValues(alpha: 0.25),
                  blurRadius: 14,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(headerIcon, color: Colors.white, size: 24),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                widget.isDuplicateToday
                                    ? Icons.info_rounded
                                    : Icons.check_circle_rounded,
                                color: Colors.white,
                                size: 16,
                              ),
                              const SizedBox(width: 5),
                              Expanded(
                                child: Text(
                                  widget.isDuplicateToday
                                      ? 'Đã quét hôm nay • Không tính trùng'
                                      : (widget.autoSaved
                                          ? 'Quét thành công • Đã lưu lịch sử'
                                          : (widget.isEditingExisting
                                              ? r.documentType.label
                                              : 'Nhận diện thành công')),
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w600,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${r.scanSource.label} • $timeStr',
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.85),
                              fontSize: 11.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Text(
                  r.fullName.isNotEmpty ? r.fullName : r.documentNumber,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 0.2,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    _HeroChip(
                      icon: Icons.numbers_rounded,
                      text: r.documentNumber,
                    ),
                    if (r.dateOfBirth.isNotEmpty)
                      _HeroChip(
                        icon: Icons.cake_outlined,
                        text: r.dateOfBirth,
                      ),
                    if (r.gender.isNotEmpty)
                      _HeroChip(
                        icon: Icons.wc_rounded,
                        text: r.gender,
                      ),
                    if (!isBarcode && r.nationality.isNotEmpty)
                      _HeroChip(
                        icon: Icons.public_rounded,
                        text: r.nationality,
                      ),
                  ],
                ),
              ],
            ),
          ),

          if (_canPushToPc) ...[
            const SizedBox(height: 12),
            _buildPcPushCard(accent),
          ],

          const SizedBox(height: 14),

          // Read-only Scanned Details Card (1 info per full-width row)
          Card(
            elevation: 0,
            color: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: BorderSide(color: Colors.grey.shade200),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          isBarcode
                              ? 'Thông tin mã vạch / QR'
                              : 'Thông tin giấy tờ',
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                            color: Color(0xFF0F172A),
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF1F5F9),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.lock_outline_rounded,
                              size: 13,
                              color: Color(0xFF64748B),
                            ),
                            SizedBox(width: 4),
                            Text(
                              'Chỉ đọc',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF64748B),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  for (int i = 0; i < infoItems.length; i++) ...[
                    if (i > 0)
                      const Divider(height: 1, color: Color(0xFFF1F5F9)),
                    _buildInfoRow(
                      item: infoItems[i],
                      accent: accent,
                    ),
                  ],
                ],
              ),
            ),
          ),

          const SizedBox(height: 12),

          // Editable Hotel Note Card
          Card(
            elevation: 0,
            color: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: BorderSide(color: Colors.grey.shade200),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.edit_note_rounded,
                        size: 20,
                        color: accent,
                      ),
                      const SizedBox(width: 6),
                      const Expanded(
                        child: Text(
                          'Ghi chú',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                            color: Color(0xFF0F172A),
                          ),
                        ),
                      ),
                      if (_noteAutoSavedBadge)
                        Text(
                          'Đã tự động lưu',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: accent,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _noteCtrl,
                    onChanged: _onNoteChanged,
                    minLines: 2,
                    maxLines: 5,
                    textInputAction: TextInputAction.newline,
                    style: const TextStyle(
                      fontSize: 15,
                      color: Color(0xFF0F172A),
                    ),
                    decoration: InputDecoration(
                      hintText:
                          'Nhập ghi chú (VD: số phòng, ngày nhận phòng, yêu cầu...)',
                      hintStyle: TextStyle(
                        color: Colors.blueGrey.shade400,
                        fontSize: 14,
                      ),
                      filled: true,
                      fillColor: const Color(0xFFF8FAFC),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: Colors.grey.shade300),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: Colors.grey.shade300),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: accent, width: 1.5),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),

          if (r.rawData.isNotEmpty) ...[
            const SizedBox(height: 12),
            Card(
              elevation: 0,
              color: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(color: Colors.grey.shade200),
              ),
              child: Column(
                children: [
                  ListTile(
                    leading: const Icon(Icons.code_rounded, size: 20),
                    title: const Text(
                      'Dữ liệu gốc trong mã',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                    trailing: Icon(
                      _showRawData
                          ? Icons.keyboard_arrow_up_rounded
                          : Icons.keyboard_arrow_down_rounded,
                    ),
                    onTap: () => setState(() => _showRawData = !_showRawData),
                  ),
                  if (_showRawData)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFF0F172A),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: SelectableText(
                          r.rawData,
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 12,
                            color: Color(0xFF99F6E4),
                            height: 1.4,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
        bottomNavigationBar: SafeArea(
          child: Container(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
            decoration: BoxDecoration(
              color: Colors.white,
              border: Border(top: BorderSide(color: Colors.grey.shade200)),
            ),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _closeScreen,
                icon: const Icon(Icons.qr_code_scanner_rounded, size: 20),
                label: const Text(
                  'Quét tiếp',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                ),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPcPushCard(Color accent) {
    if (_isPushingToPc) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.grey.shade200),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                color: accent,
              ),
            ),
            const SizedBox(width: 12),
            const Expanded(
              child: Text(
                'Đang gửi lên Box Check-in máy tính...',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF334155),
                ),
              ),
            ),
          ],
        ),
      );
    }

    final res = _pushResult;
    if (res == null) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.grey.shade200),
        ),
        child: Row(
          children: [
            Icon(Icons.send_to_mobile_rounded, size: 20, color: accent),
            const SizedBox(width: 10),
            const Expanded(
              child: Text(
                'Đẩy thông tin này lên Box Check-in PC',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF334155),
                ),
              ),
            ),
            FilledButton.tonal(
              onPressed: _pushToPc,
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
              ),
              child: const Text('Gửi lên PC'),
            ),
          ],
        ),
      );
    }

    if (res.delivered) {
      final target = (res.targetLabel != null && res.targetLabel!.isNotEmpty)
          ? res.targetLabel!
          : 'Box Check-in';
      final missingLabels = res.missingBcaFields.map(_bcaFieldLabel).toList();

      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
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
                    'Đã điền vào $target',
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF14532D),
                    ),
                  ),
                  if (missingLabels.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(
                      'Trên PC đã viền đỏ ô cần bổ sung: ${missingLabels.join(', ')}',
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
            TextButton(
              onPressed: _pushToPc,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                foregroundColor: const Color(0xFF15803D),
              ),
              child: const Text('Gửi lại'),
            ),
          ],
        ),
      );
    }

    if (res.isNoActiveCheckInBox) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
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
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Máy tính chưa mở hộp Check-in',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF92400E),
                    ),
                  ),
                  SizedBox(height: 2),
                  Text(
                    'Mở phòng trên PC rồi bấm Gửi lại để tự điền ngay.',
                    style: TextStyle(
                      fontSize: 12,
                      color: Color(0xFFB45309),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: _pushToPc,
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFD97706),
                visualDensity: VisualDensity.compact,
              ),
              child: const Text('Gửi lại'),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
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
              res.errorMessage ?? 'Chưa gửi được lên máy tính.',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: Colors.red.shade800,
              ),
            ),
          ),
          const SizedBox(width: 6),
          TextButton(
            onPressed: _pushToPc,
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              foregroundColor: Colors.red.shade700,
            ),
            child: const Text('Thử gửi lại'),
          ),
        ],
      ),
    );
  }

  Widget _buildInfoRow({
    required _InfoItem item,
    required Color accent,
  }) {
    final hasValue = item.value.trim().isNotEmpty;
    final displayValue = hasValue ? item.value.trim() : '—';

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              item.icon,
              size: 18,
              color: accent,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.label,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: Color(0xFF64748B),
                  ),
                ),
                const SizedBox(height: 2),
                SelectableText(
                  displayValue,
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: item.bold ? FontWeight.w700 : FontWeight.w600,
                    color: hasValue
                        ? const Color(0xFF0F172A)
                        : const Color(0xFF94A3B8),
                    height: 1.3,
                  ),
                ),
              ],
            ),
          ),
          if (hasValue)
            IconButton(
              tooltip: 'Copy ${item.label}',
              visualDensity: VisualDensity.compact,
              onPressed: () => _copySingle(item.label, item.value),
              icon: Icon(
                Icons.content_copy_rounded,
                size: 18,
                color: Colors.blueGrey.shade500,
              ),
            ),
        ],
      ),
    );
  }
}

class _InfoItem {
  const _InfoItem({
    required this.label,
    required this.value,
    required this.icon,
    this.bold = false,
  });

  final String label;
  final String value;
  final IconData icon;
  final bool bold;
}

class _HeroChip extends StatelessWidget {
  const _HeroChip({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: Colors.white),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
