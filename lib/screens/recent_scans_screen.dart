import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../models/scan_record.dart';
import '../services/database_service.dart';
import 'scan_result_screen.dart';

/// Dedicated screen opened from "QR gần đây" on the live scanner screen.
/// Shows the list of recently scanned QR codes and documents with quick copy
/// and tap-to-inspect details.
class RecentScansScreen extends StatefulWidget {
  const RecentScansScreen({super.key});

  static Future<bool?> open(BuildContext context) {
    return Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const RecentScansScreen()),
    );
  }

  @override
  State<RecentScansScreen> createState() => _RecentScansScreenState();
}

class _RecentScansScreenState extends State<RecentScansScreen> {
  final DateFormat _timeFmt = DateFormat('dd/MM/yyyy HH:mm');
  List<ScanRecord> _items = [];
  bool _isLoading = true;
  bool _onlyQr = false;
  bool _hasChanges = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _isLoading = true);
    final recent = await DatabaseService.instance.getRecent(limit: 50);
    if (!mounted) return;
    setState(() {
      _items = recent;
      _isLoading = false;
    });
  }

  List<ScanRecord> get _visibleItems {
    if (!_onlyQr) return _items;
    return _items.where((r) {
      return r.scanSource == ScanSource.cccdQr ||
          r.scanSource == ScanSource.barcode ||
          r.documentType == DocumentType.barcode;
    }).toList();
  }

  Future<void> _openDetail(ScanRecord record) async {
    if (record.isFailed) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Quét thất bại'),
          content: Text(
            record.statusMessage.isNotEmpty
                ? record.statusMessage
                : 'Không đọc được thông tin giấy tờ.',
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Đóng'),
            ),
          ],
        ),
      );
      return;
    }
    final updated = await ScanResultScreen.open(
      context,
      record: record,
      isEditingExisting: true,
      isDuplicateToday: record.isDuplicateStatus,
    );
    if (updated != null) {
      _hasChanges = true;
      await _load();
    }
  }

  Future<void> _deleteItem(ScanRecord record) async {
    if (record.id == null) return;
    await DatabaseService.instance.delete(record.id!);
    _hasChanges = true;
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visibleItems;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          Navigator.of(context).pop(_hasChanges);
        }
      },
      child: Scaffold(
        backgroundColor: const Color(0xFFF8FAFC),
        appBar: AppBar(
          title: const Text(
            'Đã quét gần đây',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed: () => Navigator.of(context).pop(_hasChanges),
          ),
        ),
        body: Column(
          children: [
            Container(
              width: double.infinity,
              color: Colors.white,
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
              child: Row(
                children: [
                  ChoiceChip(
                    label: Text('Tất cả (${_items.length})'),
                    selected: !_onlyQr,
                    onSelected: (_) => setState(() => _onlyQr = false),
                  ),
                  const SizedBox(width: 8),
                  ChoiceChip(
                    label: const Text('Chỉ mã QR / Mã vạch'),
                    selected: _onlyQr,
                    onSelected: (_) => setState(() => _onlyQr = true),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: _isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : visible.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(32),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.qr_code_2_rounded,
                                  size: 64,
                                  color: Colors.blueGrey.shade200,
                                ),
                                const SizedBox(height: 12),
                                Text(
                                  'Chưa có mã QR nào được quét gần đây',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.blueGrey.shade700,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  'Quay lại màn hình camera để quét CCCD, VNeID, Hộ chiếu hoặc mã QR.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: Colors.blueGrey.shade400,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                      : RefreshIndicator(
                          onRefresh: _load,
                          child: ListView.separated(
                            padding: const EdgeInsets.all(14),
                            itemCount: visible.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: 10),
                            itemBuilder: (context, index) =>
                                _buildCard(visible[index]),
                          ),
                        ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCard(ScanRecord r) {
    final isFailed = r.isFailed;
    final isDuplicate = r.isDuplicateStatus;
    final isPassport = r.documentType == DocumentType.passport;
    final isBarcode = r.documentType == DocumentType.barcode;
    final accent = isFailed
        ? const Color(0xFFDC2626)
        : (isDuplicate
            ? const Color(0xFFD97706)
            : (isPassport
                ? const Color(0xFF0369A1)
                : (isBarcode
                    ? const Color(0xFF7C3AED)
                    : const Color(0xFF0F766E))));
    final icon = isFailed
        ? Icons.error_outline_rounded
        : (isPassport
            ? Icons.menu_book_rounded
            : (isBarcode ? Icons.qr_code_2_rounded : Icons.badge_rounded));
    final (Color statusFg, Color statusBg) = switch (r.scanStatus) {
      ScanStatus.success => (const Color(0xFF15803D), const Color(0xFFDCFCE7)),
      ScanStatus.duplicate => (const Color(0xFFB45309), const Color(0xFFFEF3C7)),
      ScanStatus.failed => (const Color(0xFFB91C1C), const Color(0xFFFEE2E2)),
    };

    return Card(
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: isFailed
              ? Colors.red.shade200
              : (isDuplicate ? Colors.amber.shade300 : Colors.grey.shade200),
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => _openDetail(r),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: accent, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: statusBg,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            r.scanStatus.label,
                            style: TextStyle(
                              color: statusFg,
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: accent.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              isFailed
                                  ? r.scanSource.label
                                  : r.documentType.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: accent,
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          _timeFmt.format(r.scannedAt),
                          style: TextStyle(
                            color: Colors.grey.shade500,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      r.fullName.isNotEmpty
                          ? r.fullName
                          : (r.documentNumber.isNotEmpty
                              ? r.documentNumber
                              : 'Không đọc được giấy tờ'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 15.5,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                    if (!isFailed && r.documentNumber.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        r.documentNumber,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: accent,
                          fontWeight: FontWeight.w600,
                          fontSize: 13.5,
                        ),
                      ),
                    ],
                    if (r.statusMessage.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        r.statusMessage,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: isFailed
                              ? Colors.red.shade700
                              : Colors.amber.shade900,
                        ),
                      ),
                    ],
                    if (r.dateOfBirth.isNotEmpty ||
                        r.gender.isNotEmpty ||
                        (!isBarcode && r.nationality.isNotEmpty)) ...[
                      const SizedBox(height: 3),
                      Text(
                        [
                          if (r.dateOfBirth.isNotEmpty) r.dateOfBirth,
                          if (r.gender.isNotEmpty) r.gender,
                          if (!isBarcode && r.nationality.isNotEmpty)
                            r.nationality,
                        ].join(' • '),
                        style: TextStyle(
                          fontSize: 12.5,
                          color: Colors.grey.shade600,
                        ),
                      ),
                    ],
                    if (r.note.isNotEmpty) ...[
                      const SizedBox(height: 3),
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
                  ],
                ),
              ),
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'Copy',
                    visualDensity: VisualDensity.compact,
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: r.toCopyableText()));
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Đã copy thông tin!'),
                          duration: Duration(milliseconds: 1400),
                        ),
                      );
                    },
                    icon: const Icon(Icons.copy_rounded, size: 18),
                  ),
                  IconButton(
                    tooltip: 'Xóa',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _deleteItem(r),
                    icon: Icon(
                      Icons.delete_outline_rounded,
                      size: 18,
                      color: Colors.red.shade400,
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
}
