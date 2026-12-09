import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:excel/excel.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../models/scan_record.dart';

class ExportService {
  ExportService._();
  static final ExportService instance = ExportService._();

  static const List<String> headers = [
    'STT',
    'Trạng thái',
    'Loại giấy tờ',
    'Nguồn quét',
    'Số CCCD / Hộ chiếu',
    'Số CMND cũ / Định danh',
    'Họ và tên',
    'Ngày sinh',
    'Giới tính',
    'Quốc tịch',
    'Ngày cấp',
    'Có giá trị đến',
    'Ghi chú / Chi tiết',
    'Thời gian quét',
  ];

  static final DateFormat _dateTimeFmt = DateFormat('dd/MM/yyyy HH:mm:ss');
  static final DateFormat _fileStampFmt = DateFormat('yyyyMMdd_HHmmss');

  static List<String> _rowValues(int index, ScanRecord r) {
    final noteOrDetail = [
      if (r.note.trim().isNotEmpty) r.note.trim(),
      if (r.statusMessage.trim().isNotEmpty) r.statusMessage.trim(),
    ].join(' | ');
    return [
      '${index + 1}',
      r.scanStatus.label,
      r.isFailed ? 'Quét lỗi' : r.documentType.label,
      r.scanSource.label,
      r.documentNumber,
      r.oldIdNumber,
      r.fullName,
      r.dateOfBirth,
      r.gender,
      r.nationality,
      r.issueDate,
      r.expiryDate,
      noteOrDetail,
      _dateTimeFmt.format(r.scannedAt),
    ];
  }

  /// Generates RFC-4180 CSV content with UTF-8 BOM so Microsoft Excel on Windows
  /// opens Vietnamese diacritics cleanly without font issues.
  static String buildCsvContent(List<ScanRecord> records) {
    final buffer = StringBuffer('\uFEFF');
    buffer.writeln(headers.map(_escapeCsv).join(','));
    for (int i = 0; i < records.length; i++) {
      buffer.writeln(_rowValues(i, records[i]).map(_escapeCsv).join(','));
    }
    return buffer.toString();
  }

  static String _escapeCsv(String value) {
    final needsQuote = value.contains(',') ||
        value.contains('"') ||
        value.contains('\n') ||
        value.contains('\r');
    if (!needsQuote) return value;
    return '"${value.replaceAll('"', '""')}"';
  }

  /// Generates an .xlsx binary workbook with styled header row.
  static Uint8List buildExcelBytes(List<ScanRecord> records) {
    final excel = Excel.createExcel();
    const sheetName = 'VietSage_Scan';
    final defaultSheet = excel.getDefaultSheet();
    if (defaultSheet != null && defaultSheet != sheetName) {
      excel.rename(defaultSheet, sheetName);
    }
    final sheet = excel[sheetName];

    final headerStyle = CellStyle(
      bold: true,
      fontColorHex: ExcelColor.white,
      backgroundColorHex: ExcelColor.fromHexString('#0F766E'),
      horizontalAlign: HorizontalAlign.Center,
      verticalAlign: VerticalAlign.Center,
    );

    for (int col = 0; col < headers.length; col++) {
      final cell = sheet.cell(
        CellIndex.indexByColumnRow(columnIndex: col, rowIndex: 0),
      );
      cell.value = TextCellValue(headers[col]);
      cell.cellStyle = headerStyle;
    }

    for (int i = 0; i < records.length; i++) {
      final values = _rowValues(i, records[i]);
      for (int col = 0; col < values.length; col++) {
        final cell = sheet.cell(
          CellIndex.indexByColumnRow(columnIndex: col, rowIndex: i + 1),
        );
        cell.value = TextCellValue(values[col]);
      }
    }

    // Set readable column widths
    const colWidths = <double>[
      6, 14, 18, 22, 20, 18, 26, 14, 11, 16, 14, 14, 28, 20,
    ];
    for (int col = 0; col < colWidths.length; col++) {
      sheet.setColumnWidth(col, colWidths[col]);
    }

    final encoded = excel.encode();
    if (encoded == null) {
      throw StateError('Không thể tạo file Excel.');
    }
    return Uint8List.fromList(encoded);
  }

  Future<File> saveExcelFile(List<ScanRecord> records) async {
    final dir = await getTemporaryDirectory();
    final filename = 'VietSage_Scan_${_fileStampFmt.format(DateTime.now())}.xlsx';
    final file = File(p.join(dir.path, filename));
    final bytes = buildExcelBytes(records);
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  Future<File> saveCsvFile(List<ScanRecord> records) async {
    final dir = await getTemporaryDirectory();
    final filename = 'VietSage_Scan_${_fileStampFmt.format(DateTime.now())}.csv';
    final file = File(p.join(dir.path, filename));
    final csv = buildCsvContent(records);
    await file.writeAsBytes(utf8.encode(csv), flush: true);
    return file;
  }

  Future<File> exportAndShareExcel(List<ScanRecord> records) async {
    final file = await saveExcelFile(records);
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path)],
        subject: 'Danh sách quét VietSage Scan (${records.length} bản ghi)',
        text: 'File Excel xuất từ ứng dụng VietSage Scan.',
      ),
    );
    return file;
  }

  Future<File> exportAndShareCsv(List<ScanRecord> records) async {
    final file = await saveCsvFile(records);
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path)],
        subject: 'Danh sách quét VietSage Scan (${records.length} bản ghi)',
        text: 'File CSV (UTF-8) xuất từ ứng dụng VietSage Scan.',
      ),
    );
    return file;
  }
}
