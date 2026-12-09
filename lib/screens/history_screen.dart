import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../models/scan_record.dart';
import '../services/database_service.dart';
import '../services/export_service.dart';
import '../widgets/account_settings_sheet.dart';
import 'scan_result_screen.dart';

enum _HistoryFilter {
  all('Tất cả loại'),
  cccd('CCCD / VNeID'),
  passport('Hộ chiếu'),
  barcode('Mã vạch / QR');

  const _HistoryFilter(this.label);
  final String label;
}

enum _HistoryStatusFilter {
  all('Tất cả'),
  success('Thành công'),
  duplicate('Trùng'),
  failed('Thất bại');

  const _HistoryStatusFilter(this.label);
  final String label;
}

enum HistoryDateMode { all, day, month, year }

/// Immutable date filter supporting All / specific Day / specific Month / Year.
class HistoryDateFilter {
  const HistoryDateFilter.all()
      : mode = HistoryDateMode.all,
        year = 0,
        month = 1,
        day = 1;

  const HistoryDateFilter.day(this.year, this.month, this.day)
      : mode = HistoryDateMode.day;

  const HistoryDateFilter.month(this.year, this.month)
      : mode = HistoryDateMode.month,
        day = 1;

  const HistoryDateFilter.year(this.year)
      : mode = HistoryDateMode.year,
        month = 1,
        day = 1;

  final HistoryDateMode mode;
  final int year;
  final int month;
  final int day;

  bool get isFiltered => mode != HistoryDateMode.all;

  /// Returns `[fromDate, toDateExclusive)` bounds for SQLite range filtering.
  (DateTime?, DateTime?) resolveBounds() {
    switch (mode) {
      case HistoryDateMode.all:
        return (null, null);
      case HistoryDateMode.day:
        final start = DateTime(year, month, day);
        return (start, start.add(const Duration(days: 1)));
      case HistoryDateMode.month:
        final start = DateTime(year, month, 1);
        final end = DateTime(year, month + 1, 1);
        return (start, end);
      case HistoryDateMode.year:
        final start = DateTime(year, 1, 1);
        final end = DateTime(year + 1, 1, 1);
        return (start, end);
    }
  }

  String get buttonLabel {
    switch (mode) {
      case HistoryDateMode.all:
        return 'Ngày / Tháng / Năm';
      case HistoryDateMode.day:
        final dd = day.toString().padLeft(2, '0');
        final mm = month.toString().padLeft(2, '0');
        return '$dd/$mm/$year';
      case HistoryDateMode.month:
        final mm = month.toString().padLeft(2, '0');
        return 'Tháng $mm/$year';
      case HistoryDateMode.year:
        return 'Năm $year';
    }
  }

  String get periodDescription {
    switch (mode) {
      case HistoryDateMode.all:
        return 'tất cả thời gian';
      case HistoryDateMode.day:
        return 'ngày $buttonLabel';
      case HistoryDateMode.month:
        return 'tháng ${month.toString().padLeft(2, '0')}/$year';
      case HistoryDateMode.year:
        return 'năm $year';
    }
  }

  static int daysInMonth(int year, int month) {
    return DateTime(year, month + 1, 0).day;
  }
}

class HistoryScreen extends StatefulWidget {
  const HistoryScreen({
    super.key,
    required this.refreshTick,
    required this.onCountChanged,
  });

  final int refreshTick;
  final ValueChanged<int> onCountChanged;

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  final TextEditingController _searchCtrl = TextEditingController();
  final DateFormat _timeFmt = DateFormat('HH:mm');
  final DateFormat _dateFmt = DateFormat('dd/MM/yyyy');

  List<ScanRecord> _baseRecords = [];
  _HistoryFilter _filter = _HistoryFilter.all;
  _HistoryStatusFilter _statusFilter = _HistoryStatusFilter.all;
  HistoryDateFilter _dateFilter = const HistoryDateFilter.all();
  bool _isLoading = true;
  bool _isExporting = false;
  int _loadGeneration = 0;

  List<ScanRecord> get _records {
    switch (_statusFilter) {
      case _HistoryStatusFilter.all:
        return _baseRecords;
      case _HistoryStatusFilter.success:
        return _baseRecords
            .where((r) => r.scanStatus == ScanStatus.success)
            .toList();
      case _HistoryStatusFilter.duplicate:
        return _baseRecords
            .where((r) => r.scanStatus == ScanStatus.duplicate)
            .toList();
      case _HistoryStatusFilter.failed:
        return _baseRecords
            .where((r) => r.scanStatus == ScanStatus.failed)
            .toList();
    }
  }

  int _countForStatus(_HistoryStatusFilter filter) {
    switch (filter) {
      case _HistoryStatusFilter.all:
        return _baseRecords.length;
      case _HistoryStatusFilter.success:
        return _baseRecords
            .where((r) => r.scanStatus == ScanStatus.success)
            .length;
      case _HistoryStatusFilter.duplicate:
        return _baseRecords
            .where((r) => r.scanStatus == ScanStatus.duplicate)
            .length;
      case _HistoryStatusFilter.failed:
        return _baseRecords
            .where((r) => r.scanStatus == ScanStatus.failed)
            .length;
    }
  }

  @override
  void initState() {
    super.initState();
    _loadRecords();
  }

  @override
  void didUpdateWidget(covariant HistoryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.refreshTick != oldWidget.refreshTick) {
      _loadRecords();
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _openDateFilterPicker() async {
    final picked = await showModalBottomSheet<HistoryDateFilter>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _HistoryDatePickerSheet(initialFilter: _dateFilter),
    );
    if (picked != null && mounted) {
      setState(() => _dateFilter = picked);
      await _loadRecords();
    }
  }

  Future<void> _clearDateFilter() async {
    setState(() => _dateFilter = const HistoryDateFilter.all());
    await _loadRecords();
  }

  Future<void> _loadRecords() async {
    final generation = ++_loadGeneration;
    if (mounted) {
      setState(() => _isLoading = true);
    }

    DocumentType? docType;
    if (_filter == _HistoryFilter.cccd) docType = DocumentType.cccd;
    if (_filter == _HistoryFilter.passport) docType = DocumentType.passport;
    if (_filter == _HistoryFilter.barcode) docType = DocumentType.barcode;

    final (fromDate, toDateExclusive) = _dateFilter.resolveBounds();

    final list = await DatabaseService.instance.getAll(
      query: _searchCtrl.text,
      documentType: docType,
      fromDate: fromDate,
      toDateExclusive: toDateExclusive,
    );
    final allList = await DatabaseService.instance.getAll();

    if (mounted && generation == _loadGeneration) {
      setState(() {
        _baseRecords = list;
        _isLoading = false;
      });
      widget.onCountChanged(allList.length);
    }
  }

  Future<void> _exportExcel() async {
    if (_records.isEmpty || _isExporting) return;
    setState(() => _isExporting = true);
    try {
      await ExportService.instance.exportAndShareExcel(_records);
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
    if (_records.isEmpty || _isExporting) return;
    setState(() => _isExporting = true);
    try {
      await ExportService.instance.exportAndShareCsv(_records);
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

  Future<void> _openDetail(ScanRecord record) async {
    if (record.isFailed) {
      await _showFailedRecordDialog(record);
      return;
    }
    final updated = await ScanResultScreen.open(
      context,
      record: record,
      isEditingExisting: true,
      isDuplicateToday: record.isDuplicateStatus,
    );
    if (updated != null) {
      await _loadRecords();
    }
  }

  Future<void> _showFailedRecordDialog(ScanRecord record) async {
    final localFile = record.imagePath.isNotEmpty && File(record.imagePath).existsSync()
        ? File(record.imagePath)
        : null;

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            Icon(Icons.error_outline_rounded, color: Colors.red.shade700),
            const SizedBox(width: 8),
            const Expanded(
              child: Text(
                'Chi tiết quét thất bại',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (localFile != null) ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Image.file(
                    localFile,
                    height: 180,
                    width: double.infinity,
                    fit: BoxFit.cover,
                  ),
                ),
                const SizedBox(height: 12),
              ],
              Text(
                record.fullName.isNotEmpty
                    ? record.fullName
                    : 'Không đọc được giấy tờ',
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 15,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Nguồn: ${record.scanSource.label}',
                style: TextStyle(fontSize: 13, color: Colors.blueGrey.shade700),
              ),
              const SizedBox(height: 4),
              Text(
                'Thời gian: ${_timeFmt.format(record.scannedAt)} • ${_dateFmt.format(record.scannedAt)}',
                style: TextStyle(fontSize: 13, color: Colors.blueGrey.shade700),
              ),
              if (record.statusMessage.isNotEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.red.shade50,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.red.shade200),
                  ),
                  child: Text(
                    record.statusMessage,
                    style: TextStyle(
                      fontSize: 13,
                      color: Colors.red.shade900,
                    ),
                  ),
                ),
              ],
              if (record.imagePath.isNotEmpty && localFile == null) ...[
                const SizedBox(height: 8),
                Text(
                  'Ảnh đã lưu: ${record.imagePath}',
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.blueGrey.shade600,
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              _deleteRecord(record);
            },
            style: TextButton.styleFrom(foregroundColor: Colors.red.shade700),
            child: const Text('Xóa bản ghi'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Đóng'),
          ),
        ],
      ),
    );
  }

  Future<void> _deleteRecord(ScanRecord record) async {
    if (record.id == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Xóa bản ghi?'),
        content: Text(
          'Bạn có chắc muốn xóa "${record.fullName.isNotEmpty ? record.fullName : record.documentNumber}" không?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Hủy'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Xóa'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await DatabaseService.instance.delete(record.id!);
      await _loadRecords();
    }
  }

  String _dateGroupTitle(DateTime dt) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(dt.year, dt.month, dt.day);
    final dateStr = _dateFmt.format(dt);
    if (day == today) return 'Hôm nay • $dateStr';
    if (day == today.subtract(const Duration(days: 1))) {
      return 'Hôm qua • $dateStr';
    }
    return 'Ngày $dateStr';
  }

  List<({String title, List<ScanRecord> items})> _groupByDate(
    List<ScanRecord> records,
  ) {
    final groups = <String, List<ScanRecord>>{};
    for (final r in records) {
      final key = _dateGroupTitle(r.scannedAt);
      groups.putIfAbsent(key, () => []).add(r);
    }
    return groups.entries
        .map((e) => (title: e.key, items: e.value))
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final grouped = _groupByDate(_records);

    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: const Text(
          'Lịch sử quét',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        actions: [
          if (_records.isNotEmpty)
            PopupMenuButton<String>(
              tooltip: 'Xuất file',
              icon: _isExporting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.ios_share_rounded),
              onSelected: (value) {
                if (value == 'excel') _exportExcel();
                if (value == 'csv') _exportCsv();
              },
              itemBuilder: (_) => const [
                PopupMenuItem(
                  value: 'excel',
                  child: ListTile(
                    leading: Icon(
                      Icons.table_chart_outlined,
                      color: Color(0xFF0F766E),
                    ),
                    title: Text('Xuất file Excel (.xlsx)'),
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
                PopupMenuItem(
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
              ],
            ),
          IconButton(
            tooltip: 'Tài khoản & Khách sạn',
            onPressed: () => AccountSettingsSheet.open(context),
            icon: const Icon(Icons.account_circle_outlined),
          ),
        ],
      ),
      body: Column(
        children: [
          // Search & unified single-row Type dropdown + Date/Month/Year picker
          Container(
            color: Colors.white,
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: _searchCtrl,
                  onChanged: (_) => _loadRecords(),
                  decoration: InputDecoration(
                    hintText: 'Tìm theo tên, số CCCD, hộ chiếu, ghi chú...',
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: _searchCtrl.text.isNotEmpty
                        ? IconButton(
                            onPressed: () {
                              _searchCtrl.clear();
                              _loadRecords();
                            },
                            icon: const Icon(Icons.clear_rounded),
                          )
                        : null,
                    filled: true,
                    fillColor: const Color(0xFFF1F5F9),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide.none,
                    ),
                    contentPadding: const EdgeInsets.symmetric(vertical: 10),
                  ),
                ),
                const SizedBox(height: 10),
                _buildUnifiedFilterRow(),
                const SizedBox(height: 8),
                _buildStatusFilterBar(),
                if (_records.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.tonalIcon(
                          onPressed: _isExporting ? null : _exportExcel,
                          icon: const Icon(Icons.table_view_rounded, size: 18),
                          label: Text('Xuất Excel (${_records.length})'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _isExporting ? null : _exportCsv,
                          icon: const Icon(
                            Icons.file_download_outlined,
                            size: 18,
                          ),
                          label: const Text('Xuất CSV'),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _records.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(32),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.folder_open_rounded,
                                size: 64,
                                color: Colors.blueGrey.shade200,
                              ),
                              const SizedBox(height: 12),
                              Text(
                                !_dateFilter.isFiltered
                                    ? 'Chưa có bản ghi nào'
                                    : 'Không có lịch sử trong ${_dateFilter.periodDescription}',
                                textAlign: TextAlign.center,
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                  color: Colors.blueGrey.shade700,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                !_dateFilter.isFiltered
                                    ? 'Chuyển sang tab "Quét ngay" hoặc "Quét hàng loạt" để lưu lịch sử.'
                                    : 'Hãy chọn ngày / tháng / năm khác hoặc xem lại toàn bộ lịch sử.',
                                textAlign: TextAlign.center,
                                style:
                                    TextStyle(color: Colors.blueGrey.shade400),
                              ),
                              if (_dateFilter.isFiltered) ...[
                                const SizedBox(height: 12),
                                TextButton.icon(
                                  onPressed: _clearDateFilter,
                                  icon: const Icon(Icons.restart_alt_rounded),
                                  label: const Text('Xem tất cả thời gian'),
                                ),
                              ],
                            ],
                          ),
                        ),
                      )
                    : RefreshIndicator(
                        onRefresh: _loadRecords,
                        child: ListView.builder(
                          padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
                          itemCount: grouped.length,
                          itemBuilder: (context, groupIndex) {
                            final group = grouped[groupIndex];
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Padding(
                                  padding: EdgeInsets.fromLTRB(
                                    4,
                                    groupIndex == 0 ? 2 : 14,
                                    4,
                                    8,
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(
                                        Icons.event_note_rounded,
                                        size: 16,
                                        color: Colors.blueGrey.shade600,
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        group.title,
                                        style: TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 13.5,
                                          color: Colors.blueGrey.shade700,
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 7,
                                          vertical: 1.5,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Colors.blueGrey.shade100,
                                          borderRadius:
                                              BorderRadius.circular(10),
                                        ),
                                        child: Text(
                                          '${group.items.length}',
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w700,
                                            color: Colors.blueGrey.shade700,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                ...group.items.map(
                                  (r) => Padding(
                                    padding: const EdgeInsets.only(bottom: 10),
                                    child: _buildRecordCard(r),
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                      ),
          ),
        ],
      ),
    );
  }

  Widget _buildUnifiedFilterRow() {
    const brandTeal = Color(0xFF0F766E);
    final isTypeFiltered = _filter != _HistoryFilter.all;
    final isDateFiltered = _dateFilter.isFiltered;

    return Row(
      children: [
        // Left: Dropdown menu for document type
        Expanded(
          flex: 10,
          child: Container(
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: isTypeFiltered
                  ? const Color(0xFFCCFBF1).withValues(alpha: 0.65)
                  : const Color(0xFFF1F5F9),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: isTypeFiltered
                    ? brandTeal.withValues(alpha: 0.45)
                    : Colors.transparent,
              ),
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<_HistoryFilter>(
                value: _filter,
                isExpanded: true,
                borderRadius: BorderRadius.circular(14),
                icon: Icon(
                  Icons.keyboard_arrow_down_rounded,
                  size: 20,
                  color:
                      isTypeFiltered ? brandTeal : Colors.blueGrey.shade600,
                ),
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight:
                      isTypeFiltered ? FontWeight.w700 : FontWeight.w600,
                  color: isTypeFiltered
                      ? brandTeal
                      : const Color(0xFF1E293B),
                ),
                items: _HistoryFilter.values.map((item) {
                  return DropdownMenuItem<_HistoryFilter>(
                    value: item,
                    child: Text(
                      item.label,
                      overflow: TextOverflow.ellipsis,
                    ),
                  );
                }).toList(),
                onChanged: (value) {
                  if (value == null || value == _filter) return;
                  setState(() => _filter = value);
                  _loadRecords();
                },
              ),
            ),
          ),
        ),
        const SizedBox(width: 10),
        // Right: Date / Month / Year button
        Expanded(
          flex: 11,
          child: Material(
            color: isDateFiltered
                ? const Color(0xFFCCFBF1).withValues(alpha: 0.65)
                : const Color(0xFFF1F5F9),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(
                color: isDateFiltered
                    ? brandTeal.withValues(alpha: 0.45)
                    : Colors.transparent,
              ),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: _openDateFilterPicker,
              child: Container(
                height: 44,
                padding: EdgeInsets.only(
                  left: 11,
                  right: isDateFiltered ? 4 : 10,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.calendar_month_rounded,
                      size: 18,
                      color: isDateFiltered
                          ? brandTeal
                          : Colors.blueGrey.shade600,
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        _dateFilter.buttonLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: isDateFiltered
                              ? FontWeight.w700
                              : FontWeight.w600,
                          color: isDateFiltered
                              ? brandTeal
                              : const Color(0xFF1E293B),
                        ),
                      ),
                    ),
                    if (isDateFiltered)
                      InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: _clearDateFilter,
                        child: const Padding(
                          padding: EdgeInsets.all(6),
                          child: Icon(
                            Icons.close_rounded,
                            size: 16,
                            color: brandTeal,
                          ),
                        ),
                      )
                    else
                      Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: 20,
                        color: Colors.blueGrey.shade600,
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildStatusFilterBar() {
    return SizedBox(
      height: 36,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: _HistoryStatusFilter.values.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final item = _HistoryStatusFilter.values[index];
          final selected = _statusFilter == item;
          final count = _countForStatus(item);
          final Color chipColor = switch (item) {
            _HistoryStatusFilter.all => const Color(0xFF0F766E),
            _HistoryStatusFilter.success => const Color(0xFF15803D),
            _HistoryStatusFilter.duplicate => const Color(0xFFD97706),
            _HistoryStatusFilter.failed => const Color(0xFFDC2626),
          };

          return ChoiceChip(
            label: Text('${item.label} ($count)'),
            selected: selected,
            showCheckmark: false,
            visualDensity: VisualDensity.compact,
            labelStyle: TextStyle(
              fontSize: 12.5,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
              color: selected ? chipColor : const Color(0xFF475569),
            ),
            selectedColor: chipColor.withValues(alpha: 0.14),
            backgroundColor: const Color(0xFFF1F5F9),
            side: BorderSide(
              color: selected
                  ? chipColor.withValues(alpha: 0.45)
                  : Colors.transparent,
            ),
            onSelected: (_) {
              if (_statusFilter == item) return;
              setState(() => _statusFilter = item);
            },
          );
        },
      ),
    );
  }

  Widget _buildStatusBadge(ScanStatus status) {
    final (Color fg, Color bg, IconData icon) = switch (status) {
      ScanStatus.success => (
          const Color(0xFF15803D),
          const Color(0xFFDCFCE7),
          Icons.check_circle_rounded,
        ),
      ScanStatus.duplicate => (
          const Color(0xFFB45309),
          const Color(0xFFFEF3C7),
          Icons.content_copy_rounded,
        ),
      ScanStatus.failed => (
          const Color(0xFFB91C1C),
          const Color(0xFFFEE2E2),
          Icons.error_rounded,
        ),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12.5, color: fg),
          const SizedBox(width: 4),
          Text(
            status.label,
            style: TextStyle(
              color: fg,
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRecordCard(ScanRecord r) {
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
    final borderColor = isFailed
        ? Colors.red.shade200
        : (isDuplicate ? Colors.amber.shade300 : Colors.grey.shade200);

    return Card(
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: borderColor),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => _openDetail(r),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        _buildStatusBadge(r.scanStatus),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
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
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${_timeFmt.format(r.scannedAt)} • ${_dateFmt.format(r.scannedAt)}',
                    style: TextStyle(
                      color: Colors.grey.shade500,
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                r.fullName.isNotEmpty
                    ? r.fullName
                    : (r.documentNumber.isNotEmpty
                        ? r.documentNumber
                        : 'Không đọc được giấy tờ'),
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF0F172A),
                ),
              ),
              if (!isFailed && r.documentNumber.isNotEmpty) ...[
                const SizedBox(height: 4),
                Row(
                  children: [
                    Icon(
                      Icons.numbers_rounded,
                      size: 15,
                      color: Colors.blueGrey.shade500,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        r.documentNumber,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: accent,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              if (!isFailed &&
                  (r.dateOfBirth.isNotEmpty ||
                      r.gender.isNotEmpty ||
                      (!isBarcode && r.nationality.isNotEmpty))) ...[
                const SizedBox(height: 4),
                Text(
                  [
                    if (r.dateOfBirth.isNotEmpty) r.dateOfBirth,
                    if (r.gender.isNotEmpty) r.gender,
                    if (!isBarcode && r.nationality.isNotEmpty) r.nationality,
                  ].join(' • '),
                  style: TextStyle(
                    fontSize: 12.5,
                    color: Colors.grey.shade700,
                  ),
                ),
              ],
              if (r.statusMessage.isNotEmpty) ...[
                const SizedBox(height: 6),
                Container(
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                  decoration: BoxDecoration(
                    color: isFailed
                        ? Colors.red.shade50
                        : Colors.amber.shade50,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    r.statusMessage,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: isFailed
                          ? Colors.red.shade800
                          : Colors.amber.shade900,
                    ),
                  ),
                ),
              ],
              if (r.note.isNotEmpty) ...[
                const SizedBox(height: 5),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.amber.shade50,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    'Ghi chú: ${r.note}',
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.amber.shade900,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton.icon(
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: r.toCopyableText()));
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Đã copy thông tin!'),
                          duration: Duration(milliseconds: 1400),
                        ),
                      );
                    },
                    icon: const Icon(Icons.copy_rounded, size: 16),
                    label: const Text('Copy'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Xóa',
                    onPressed: () => _deleteRecord(r),
                    icon: Icon(
                      Icons.delete_outline_rounded,
                      size: 19,
                      color: Colors.red.shade400,
                    ),
                    visualDensity: VisualDensity.compact,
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

/// Interactive bottom sheet allowing the user to pick a specific Day, Month, or Year
/// to filter scan history.
class _HistoryDatePickerSheet extends StatefulWidget {
  const _HistoryDatePickerSheet({required this.initialFilter});

  final HistoryDateFilter initialFilter;

  @override
  State<_HistoryDatePickerSheet> createState() =>
      _HistoryDatePickerSheetState();
}

class _HistoryDatePickerSheetState extends State<_HistoryDatePickerSheet> {
  static const int _minYear = 2020;

  late final int _maxYear;
  late HistoryDateMode _mode;
  late int _selectedYear;
  late int _selectedMonth;
  late int _selectedDay;

  late FixedExtentScrollController _dayCtrl;
  late FixedExtentScrollController _monthCtrl;
  late FixedExtentScrollController _yearCtrl;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _maxYear = now.year + 1;

    final init = widget.initialFilter;
    if (init.isFiltered) {
      _mode = init.mode;
      _selectedYear = init.year.clamp(_minYear, _maxYear);
      _selectedMonth = init.month.clamp(1, 12);
      final maxDay =
          HistoryDateFilter.daysInMonth(_selectedYear, _selectedMonth);
      _selectedDay = init.day.clamp(1, maxDay);
    } else {
      _mode = HistoryDateMode.day;
      _selectedYear = now.year.clamp(_minYear, _maxYear);
      _selectedMonth = now.month;
      _selectedDay = now.day;
    }

    _dayCtrl = FixedExtentScrollController(initialItem: _selectedDay - 1);
    _monthCtrl = FixedExtentScrollController(initialItem: _selectedMonth - 1);
    _yearCtrl =
        FixedExtentScrollController(initialItem: _selectedYear - _minYear);
  }

  @override
  void dispose() {
    _dayCtrl.dispose();
    _monthCtrl.dispose();
    _yearCtrl.dispose();
    super.dispose();
  }

  void _disposeLater(FixedExtentScrollController controller) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      controller.dispose();
    });
  }

  void _syncDayControllerForMonthChange() {
    final maxDay =
        HistoryDateFilter.daysInMonth(_selectedYear, _selectedMonth);
    if (_selectedDay > maxDay) {
      _selectedDay = maxDay;
    }
    final oldDay = _dayCtrl;
    _dayCtrl = FixedExtentScrollController(initialItem: _selectedDay - 1);
    _disposeLater(oldDay);
  }

  void _rebuildAllControllers() {
    final oldDay = _dayCtrl;
    final oldMonth = _monthCtrl;
    final oldYear = _yearCtrl;
    _dayCtrl = FixedExtentScrollController(initialItem: _selectedDay - 1);
    _monthCtrl = FixedExtentScrollController(initialItem: _selectedMonth - 1);
    _yearCtrl =
        FixedExtentScrollController(initialItem: _selectedYear - _minYear);
    _disposeLater(oldDay);
    _disposeLater(oldMonth);
    _disposeLater(oldYear);
  }

  void _jumpToToday() {
    final now = DateTime.now();
    setState(() {
      _mode = HistoryDateMode.day;
      _selectedYear = now.year.clamp(_minYear, _maxYear);
      _selectedMonth = now.month;
      _selectedDay = now.day;
      _rebuildAllControllers();
    });
  }

  HistoryDateFilter _buildSelectedFilter() {
    switch (_mode) {
      case HistoryDateMode.day:
        return HistoryDateFilter.day(
          _selectedYear,
          _selectedMonth,
          _selectedDay,
        );
      case HistoryDateMode.month:
        return HistoryDateFilter.month(_selectedYear, _selectedMonth);
      case HistoryDateMode.year:
        return HistoryDateFilter.year(_selectedYear);
      case HistoryDateMode.all:
        return const HistoryDateFilter.all();
    }
  }

  @override
  Widget build(BuildContext context) {
    final daysInCurrentMonth =
        HistoryDateFilter.daysInMonth(_selectedYear, _selectedMonth);
    final yearCount = _maxYear - _minYear + 1;
    final preview = _buildSelectedFilter();

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.grey.shade300,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                const Icon(
                  Icons.calendar_month_rounded,
                  color: Color(0xFF0F766E),
                ),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Chọn thời gian xem lịch sử',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF0F172A),
                    ),
                  ),
                ),
                TextButton(
                  onPressed: _jumpToToday,
                  child: const Text('Hôm nay'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            // Mode selector: Day / Month / Year
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<HistoryDateMode>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                    value: HistoryDateMode.day,
                    label: Text('Theo ngày'),
                  ),
                  ButtonSegment(
                    value: HistoryDateMode.month,
                    label: Text('Theo tháng'),
                  ),
                  ButtonSegment(
                    value: HistoryDateMode.year,
                    label: Text('Theo năm'),
                  ),
                ],
                selected: {_mode},
                onSelectionChanged: (selection) {
                  setState(() {
                    _mode = selection.first;
                    _rebuildAllControllers();
                  });
                },
              ),
            ),
            const SizedBox(height: 14),
            // Wheel pickers
            Container(
              height: 185,
              decoration: BoxDecoration(
                color: const Color(0xFFF8FAFC),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: Colors.grey.shade200),
              ),
              child: Row(
                children: [
                  if (_mode == HistoryDateMode.day)
                    Expanded(
                      child: CupertinoPicker(
                        key: ValueKey(
                          'day_${_mode.name}_$_selectedYear-$_selectedMonth-${_dayCtrl.hashCode}',
                        ),
                        scrollController: _dayCtrl,
                        itemExtent: 38,
                        onSelectedItemChanged: (index) {
                          setState(() => _selectedDay = index + 1);
                        },
                        children: List.generate(
                          daysInCurrentMonth,
                          (i) => Center(
                            child: Text(
                              'Ngày ${(i + 1).toString().padLeft(2, '0')}',
                              style: const TextStyle(fontSize: 16),
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (_mode == HistoryDateMode.day ||
                      _mode == HistoryDateMode.month)
                    Expanded(
                      child: CupertinoPicker(
                        key: ValueKey('month_${_mode.name}_${_monthCtrl.hashCode}'),
                        scrollController: _monthCtrl,
                        itemExtent: 38,
                        onSelectedItemChanged: (index) {
                          setState(() {
                            _selectedMonth = index + 1;
                            _syncDayControllerForMonthChange();
                          });
                        },
                        children: List.generate(
                          12,
                          (i) => Center(
                            child: Text(
                              'Tháng ${(i + 1).toString().padLeft(2, '0')}',
                              style: const TextStyle(fontSize: 16),
                            ),
                          ),
                        ),
                      ),
                    ),
                  Expanded(
                    child: CupertinoPicker(
                      key: ValueKey('year_${_mode.name}_${_yearCtrl.hashCode}'),
                      scrollController: _yearCtrl,
                      itemExtent: 38,
                      onSelectedItemChanged: (index) {
                        setState(() {
                          _selectedYear = _minYear + index;
                          _syncDayControllerForMonthChange();
                        });
                      },
                      children: List.generate(
                        yearCount,
                        (i) => Center(
                          child: Text(
                            'Năm ${_minYear + i}',
                            style: const TextStyle(fontSize: 16),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Text(
              'Đang chọn: ${preview.buttonLabel}',
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: Color(0xFF0F766E),
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () {
                      Navigator.of(context).pop(const HistoryDateFilter.all());
                    },
                    child: const Text('Tất cả ngày'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 2,
                  child: FilledButton(
                    onPressed: () {
                      Navigator.of(context).pop(_buildSelectedFilter());
                    },
                    child: const Text('Xem lịch sử'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
