import 'dart:convert';

import 'package:google_mlkit_barcode_scanning/google_mlkit_barcode_scanning.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

import '../models/scan_record.dart';
import '../parsers/cccd_qr_parser.dart';
import '../parsers/mrz_parser.dart';
import '../parsers/vneid_ocr_parser.dart';

/// Result returned when scanning a single static image (may contain 1 or more
/// QR codes / barcodes, or fall back to MRZ / VNeID OCR).
class ImageAnalysisResult {
  const ImageAnalysisResult({
    this.records = const [],
    this.warningMessage,
  });

  final List<ScanRecord> records;
  final String? warningMessage;

  bool get hasRecords => records.isNotEmpty;
}

/// Shared decoding helpers for QR codes, 1D/2D barcodes, ICAO MRZ and VNeID OCR.
class DocumentAnalyzer {
  /// Analyzes a single image file and returns **all** decoded records found
  /// (supports multiple QR/barcodes in one image, with automatic fallback to
  /// Passport/CCCD MRZ and VNeID OCR when no QR/barcode is decoded).
  static Future<ImageAnalysisResult> analyzeFile({
    required String filePath,
    required BarcodeScanner barcodeScanner,
    required TextRecognizer textRecognizer,
    bool includeOcrFallback = true,
  }) async {
    final inputImage = InputImage.fromFilePath(filePath);
    final records = <ScanRecord>[];
    final seenRaw = <String>{};
    String? warningMessage;

    final barcodes = await barcodeScanner.processImage(inputImage);
    final genericBarcodes = <Barcode>[];

    for (final barcode in barcodes) {
      final raw = decodeBarcodeText(barcode).trim();
      if (raw.isEmpty || !seenRaw.add(raw)) continue;

      final cccdResult = CccdQrParser.parse(raw);
      if (cccdResult.status == CccdQrStatus.success &&
          cccdResult.record != null) {
        records.add(
          cccdResult.record!.copyWith(scanSource: ScanSource.gallery),
        );
      } else if (cccdResult.status == CccdQrStatus.vneidEncryptedQr &&
          cccdResult.message != null) {
        warningMessage ??= cccdResult.message;
      } else {
        genericBarcodes.add(barcode);
      }
    }

    // If no CCCD QR was decoded, check OCR (Passport MRZ, CCCD back MRZ, VNeID)
    if (records.isEmpty && includeOcrFallback) {
      final recognized = await textRecognizer.processImage(inputImage);
      final stitchedText = extractStitchedOcrText(recognized);
      if (stitchedText.trim().isNotEmpty) {
        final mrzRecord = MrzParser.parseFromOcrText(
          stitchedText,
          allowPassport: true,
          allowIdCard: true,
        );
        if (mrzRecord != null) {
          records.add(mrzRecord.copyWith(scanSource: ScanSource.gallery));
        } else {
          final ocrRecord = VneidOcrParser.parseFromOcrText(recognized.text);
          if (ocrRecord != null) {
            records.add(ocrRecord.copyWith(scanSource: ScanSource.gallery));
          }
        }
      }
    }

    // Append all generic QR / 1D / 2D barcodes found in the image
    for (final barcode in genericBarcodes) {
      final raw = decodeBarcodeText(barcode).trim();
      if (raw.isEmpty) continue;
      records.add(
        buildGenericBarcodeRecord(
          raw: raw,
          format: barcode.format,
          isLiveStream: false,
        ),
      );
    }

    return ImageAnalysisResult(
      records: records,
      warningMessage: records.isEmpty ? warningMessage : null,
    );
  }

  /// Returns `true` when an image clearly contains a QR/barcode, MRZ zone, or
  /// CCCD/Passport/VNeID text even though full decoding failed. Used to save
  /// ONLY unreadable document/code captures while skipping empty/unrelated shots.
  static bool looksLikeDocumentOrCode({
    required String ocrText,
    required int barcodeCount,
    bool hasVneidEncryptedQr = false,
  }) {
    if (hasVneidEncryptedQr || barcodeCount > 0) return true;

    final trimmed = ocrText.trim();
    if (trimmed.isEmpty) return false;

    final upper = trimmed.toUpperCase();
    // MRZ chevrons / machine-readable zone artifacts
    if (upper.contains('<<') ||
        upper.contains('«') ||
        upper.contains('‹') ||
        RegExp(r'<{2,}').hasMatch(upper) ||
        RegExp(r'\b(?:IDVNM|P<[A-Z]{2,3}|PM[A-Z]{2,3})\b').hasMatch(upper)) {
      return true;
    }

    // 8-to-12-digit ID / CCCD number, passport number (e.g. C7781258, EG3688804),
    // or calendar date (dd/mm/yyyy) typical on ID cards & passports.
    if (RegExp(r'\b\d{8,12}\b').hasMatch(upper) ||
        RegExp(r'\b[A-Z]{1,2}\d{7,8}\b').hasMatch(upper) ||
        RegExp(r'\b[0-3]\d[/.\-][0-1]\d[/.\-](?:19|20)\d{2}\b').hasMatch(upper)) {
      return true;
    }

    final lower = trimmed.toLowerCase();
    const keywords = [
      'passport',
      'passp0rt',
      'hộ chiếu',
      'ho chieu',
      'căn cước',
      'can cuoc',
      'cmnd',
      'chứng minh',
      'chung minh',
      'citizen',
      'identity',
      'họ và tên',
      'ho va ten',
      'full name',
      'surname',
      'given name',
      'ngày sinh',
      'ngay sinh',
      'date of birth',
      'giới tính',
      'gioi tinh',
      'quốc tịch',
      'quoc tich',
      'nationality',
      'nơi thường trú',
      'noi thuong tru',
      'quê quán',
      'que quan',
      'place of residence',
      'place of origin',
      'có giá trị',
      'co gia tri',
      'date of expiry',
      'ngày cấp',
      'ngay cap',
      'date of issue',
      'cộng hòa',
      'cong hoa',
      'độc lập',
      'doc lap',
      'việt nam',
      'viet nam',
      'vietnam',
      'socialist',
      'republic',
      'vneid',
    ];
    for (final kw in keywords) {
      if (lower.contains(kw)) return true;
    }
    return false;
  }

  static String decodeBarcodeText(Barcode barcode) {
    final bytes = barcode.rawBytes;
    if (bytes != null && bytes.isNotEmpty) {
      try {
        final decoded = _cleanBarcodeText(
          utf8.decode(bytes, allowMalformed: false),
        );
        if (decoded.trim().isNotEmpty) return decoded;
      } catch (_) {}
    }
    return _cleanBarcodeText(barcode.rawValue ?? barcode.displayValue ?? '');
  }

  static String _cleanBarcodeText(String input) {
    return input.replaceAll(RegExp(r'[\uFEFF\u200B-\u200D\x00]'), '');
  }

  static String extractStitchedOcrText(RecognizedText recognized) {
    final lines = <TextLine>[];
    for (final block in recognized.blocks) {
      lines.addAll(block.lines);
    }
    if (lines.isEmpty) return recognized.text;

    lines.sort(
      (a, b) => a.boundingBox.center.dy.compareTo(b.boundingBox.center.dy),
    );
    final rows = <List<TextLine>>[];
    for (final line in lines) {
      final cy = line.boundingBox.center.dy;
      final h = line.boundingBox.height.clamp(8.0, 200.0);
      List<TextLine>? matchedRow;
      for (final row in rows) {
        final rcy = row.first.boundingBox.center.dy;
        final rh = row.first.boundingBox.height.clamp(8.0, 200.0);
        if ((cy - rcy).abs() <= ((h + rh) / 2) * 0.6) {
          matchedRow = row;
          break;
        }
      }
      if (matchedRow != null) {
        matchedRow.add(line);
      } else {
        rows.add([line]);
      }
    }

    final stitched = rows
        .map((row) {
          row.sort((a, b) => a.boundingBox.left.compareTo(b.boundingBox.left));
          return row.map((l) => l.text.trim()).join(' ').trim();
        })
        .where((s) => s.isNotEmpty)
        .join('\n');

    if (stitched.isEmpty) return recognized.text;
    return '$stitched\n${recognized.text}';
  }

  static ScanRecord buildGenericBarcodeRecord({
    required String raw,
    required BarcodeFormat format,
    required bool isLiveStream,
  }) {
    final formatLabel = formatBarcodeName(format);
    final isLikelyPassportBarcode = format != BarcodeFormat.qrCode &&
        RegExp(r'^[A-Z]\d{7,8}$').hasMatch(raw.toUpperCase());

    if (isLikelyPassportBarcode) {
      return ScanRecord(
        documentType: DocumentType.passport,
        scanSource: isLiveStream ? ScanSource.barcode : ScanSource.gallery,
        documentNumber: raw.toUpperCase(),
        fullName: '',
        nationality: '',
        issuingCountry: '',
        note:
            'Quét từ mã vạch ($formatLabel). Để lấy đủ Họ tên & Ngày sinh, lia cam vào 2 dòng <<< cuối trang hộ chiếu.',
        rawData: raw,
        scannedAt: DateTime.now(),
      );
    }

    return ScanRecord(
      documentType: DocumentType.barcode,
      scanSource: isLiveStream ? ScanSource.barcode : ScanSource.gallery,
      documentNumber: raw,
      fullName: formatLabel,
      nationality: '',
      issuingCountry: '',
      rawData: raw,
      scannedAt: DateTime.now(),
    );
  }

  static String formatBarcodeName(BarcodeFormat format) {
    switch (format) {
      case BarcodeFormat.qrCode:
        return 'QR Code';
      case BarcodeFormat.code128:
        return 'Mã vạch Code 128';
      case BarcodeFormat.code39:
        return 'Mã vạch Code 39';
      case BarcodeFormat.code93:
        return 'Mã vạch Code 93';
      case BarcodeFormat.codabar:
        return 'Mã vạch Codabar';
      case BarcodeFormat.ean13:
        return 'Mã vạch EAN-13';
      case BarcodeFormat.ean8:
        return 'Mã vạch EAN-8';
      case BarcodeFormat.upca:
        return 'Mã vạch UPC-A';
      case BarcodeFormat.upce:
        return 'Mã vạch UPC-E';
      case BarcodeFormat.itf:
        return 'Mã vạch ITF';
      case BarcodeFormat.pdf417:
        return 'Mã PDF417';
      case BarcodeFormat.aztec:
        return 'Mã Aztec';
      case BarcodeFormat.dataMatrix:
        return 'Mã DataMatrix';
      default:
        return 'Mã vạch / QR';
    }
  }
}
