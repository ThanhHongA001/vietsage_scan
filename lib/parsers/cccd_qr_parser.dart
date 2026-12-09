import '../models/scan_record.dart';

enum CccdQrStatus {
  success,
  vneidEncryptedQr,
  invalid,
}

class CccdQrParseResult {
  const CccdQrParseResult({
    required this.status,
    this.record,
    this.message,
  });

  final CccdQrStatus status;
  final ScanRecord? record;
  final String? message;
}

/// Parses Vietnam CCCD (gắn chip / Thẻ Căn cước 2024) and VNeID electronic card QR codes.
/// Supports standard 7-field format:
/// `CCCD_12_DIGITS|OLD_CMND|FULL_NAME|DDMMYYYY|GENDER|ADDRESS|ISSUE_DDMMYYYY`
/// as well as BOM/invisible-char prefixed payloads, 6-field variants without
/// the old CMND column, and 5-field variants without issue date.
class CccdQrParser {
  static final RegExp _cccd12Regex = RegExp(r'^\d{12}$');
  static final RegExp _digitsOnlyRegex = RegExp(r'^\d{8,12}$');
  static final RegExp _date8Regex = RegExp(r'^\d{8}$');

  static CccdQrParseResult parse(
    String rawValue, {
    DateTime? scannedAt,
  }) {
    final cleaned = _sanitizeRaw(rawValue);
    if (cleaned.isEmpty) {
      return const CccdQrParseResult(status: CccdQrStatus.invalid);
    }

    if (cleaned.contains('|')) {
      final parts = cleaned
          .split('|')
          .map((e) => e.replaceAll(RegExp(r'\s+'), ' ').trim())
          .toList();

      if (parts.length >= 4) {
        final cccdDigits = parts[0].replaceAll(RegExp(r'\D'), '');
        if (_cccd12Regex.hasMatch(cccdDigits)) {
          final parsedRecord = _parsePipeParts(
            cccd: cccdDigits,
            parts: parts,
            rawData: cleaned,
            scannedAt: scannedAt,
          );
          if (parsedRecord != null) {
            return CccdQrParseResult(
              status: CccdQrStatus.success,
              record: parsedRecord,
            );
          }
        }
      }
    }

    if (isLikelyVneidDynamicQr(cleaned)) {
      return const CccdQrParseResult(
        status: CccdQrStatus.vneidEncryptedQr,
        message:
            'Đây là mã QR động trang chủ VNeID (đã mã hóa). Hãy mở mục "Thẻ Căn cước" trên VNeID để quét trực tiếp!',
      );
    }

    return const CccdQrParseResult(status: CccdQrStatus.invalid);
  }

  static String _sanitizeRaw(String raw) {
    return raw
        .replaceAll(RegExp(r'[\uFEFF\u200B-\u200D\x00]'), '')
        .replaceAll('｜', '|')
        .replaceAll('¦', '|')
        .trim();
  }

  static ScanRecord? _parsePipeParts({
    required String cccd,
    required List<String> parts,
    required String rawData,
    DateTime? scannedAt,
  }) {
    // Variant A (compact without old CMND column):
    // `CCCD|FULL_NAME|DOB|GENDER|ADDRESS[|ISSUE_DATE]`
    final compactNoOldId = parts.length >= 4 &&
        parts[1].isNotEmpty &&
        !_digitsOnlyRegex.hasMatch(parts[1]) &&
        _looksLikePersonName(parts[1]) &&
        _looksLikeDate(parts[2]);

    if (compactNoOldId) {
      final fullName = parts[1];
      final dob = _formatDateFlexible(parts[2]);
      final gender = parts.length >= 4 ? _normalizeGender(parts[3]) : '';
      final address = parts.length >= 5 ? parts[4] : '';
      final issueDate = parts.length >= 6 ? _formatDateFlexible(parts[5]) : '';
      final expiryDate =
          parts.length >= 7 && _looksLikeDate(parts[6])
              ? _formatDateFlexible(parts[6])
              : '';

      return ScanRecord(
        documentType: DocumentType.cccd,
        scanSource: ScanSource.cccdQr,
        documentNumber: cccd,
        oldIdNumber: '',
        fullName: fullName,
        dateOfBirth: dob,
        gender: gender,
        nationality: 'Việt Nam',
        issuingCountry: 'VNM',
        address: address,
        issueDate: issueDate,
        expiryDate: expiryDate,
        rawData: rawData,
        scannedAt: scannedAt ?? DateTime.now(),
      );
    }

    // Variant B (standard Vietnam CCCD / Thẻ Căn cước 2024):
    // `CCCD|OLD_CMND|FULL_NAME|DOB|GENDER|ADDRESS[|ISSUE_DATE[|EXPIRY_DATE]]`
    if (parts.length >= 5) {
      final oldId = parts[1];
      final fullName = parts[2];
      final dob = _formatDateFlexible(parts[3]);
      final gender = _normalizeGender(parts[4]);
      final address = parts.length >= 6 ? parts[5] : '';
      final issueDate = parts.length >= 7 ? _formatDateFlexible(parts[6]) : '';
      final expiryDate =
          parts.length >= 8 && _looksLikeDate(parts[7])
              ? _formatDateFlexible(parts[7])
              : '';

      if (fullName.isEmpty) return null;

      return ScanRecord(
        documentType: DocumentType.cccd,
        scanSource: ScanSource.cccdQr,
        documentNumber: cccd,
        oldIdNumber: oldId,
        fullName: fullName,
        dateOfBirth: dob,
        gender: gender,
        nationality: 'Việt Nam',
        issuingCountry: 'VNM',
        address: address,
        issueDate: issueDate,
        expiryDate: expiryDate,
        rawData: rawData,
        scannedAt: scannedAt ?? DateTime.now(),
      );
    }

    return null;
  }

  static bool _looksLikePersonName(String value) {
    final trimmed = value.trim();
    if (trimmed.length < 3 || RegExp(r'\d').hasMatch(trimmed)) return false;
    return trimmed.contains(' ');
  }

  static bool _looksLikeDate(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return false;
    if (RegExp(r'^\d{4}[/\-.]\d{1,2}[/\-.]\d{1,2}$').hasMatch(trimmed)) {
      return true;
    }
    if (RegExp(r'^\d{1,2}[/\-.]\d{1,2}[/\-.]\d{4}$').hasMatch(trimmed)) {
      return true;
    }
    final digits = trimmed.replaceAll(RegExp(r'\D'), '');
    if (!_date8Regex.hasMatch(digits)) return false;
    final dd = int.tryParse(digits.substring(0, 2)) ?? 0;
    final mm = int.tryParse(digits.substring(2, 4)) ?? 0;
    final yyyy = int.tryParse(digits.substring(4, 8)) ?? 0;
    if (dd >= 1 && dd <= 31 && mm >= 1 && mm <= 12 && yyyy >= 1900 && yyyy <= 2100) {
      return true;
    }
    final y4 = int.tryParse(digits.substring(0, 4)) ?? 0;
    final m2 = int.tryParse(digits.substring(4, 6)) ?? 0;
    final d2 = int.tryParse(digits.substring(6, 8)) ?? 0;
    return y4 >= 1900 && y4 <= 2100 && m2 >= 1 && m2 <= 12 && d2 >= 1 && d2 <= 31;
  }

  /// Detects VNeID home-screen dynamic QR payloads (encrypted/tokenized/vneid links).
  static bool isLikelyVneidDynamicQr(String raw) {
    final lower = raw.toLowerCase();
    if (lower.contains('vneid') ||
        lower.contains('dancuquocgia') ||
        lower.contains('bocongan')) {
      return true;
    }
    // JWT or long base64/hex encrypted token typically shown on VNeID dynamic QR
    if (raw.startsWith('eyJ') && raw.split('.').length == 3) {
      return true;
    }
    final isLongToken = raw.length >= 64 &&
        !raw.contains(' ') &&
        !raw.contains('|') &&
        !lower.startsWith('http');
    if (isLongToken && RegExp(r'^[A-Za-z0-9+/=_\-.:]+$').hasMatch(raw)) {
      return true;
    }
    return false;
  }

  static String _formatDateFlexible(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) return '';

    final ymdMatch =
        RegExp(r'^(\d{4})[/\-.](\d{1,2})[/\-.](\d{1,2})$').firstMatch(trimmed);
    if (ymdMatch != null) {
      final yyyy = ymdMatch.group(1)!;
      final mm = ymdMatch.group(2)!.padLeft(2, '0');
      final dd = ymdMatch.group(3)!.padLeft(2, '0');
      return '$dd/$mm/$yyyy';
    }

    final dmyMatch =
        RegExp(r'^(\d{1,2})[/\-.](\d{1,2})[/\-.](\d{4})$').firstMatch(trimmed);
    if (dmyMatch != null) {
      final dd = dmyMatch.group(1)!.padLeft(2, '0');
      final mm = dmyMatch.group(2)!.padLeft(2, '0');
      final yyyy = dmyMatch.group(3)!;
      return '$dd/$mm/$yyyy';
    }

    final digits = trimmed.replaceAll(RegExp(r'\D'), '');
    if (!_date8Regex.hasMatch(digits)) return trimmed;

    final first4 = int.tryParse(digits.substring(0, 4)) ?? 0;
    final first2 = int.tryParse(digits.substring(0, 2)) ?? 0;
    final mid2 = int.tryParse(digits.substring(2, 4)) ?? 0;
    final last4 = int.tryParse(digits.substring(4, 8)) ?? 0;

    // Prefer DDMMYYYY (standard Vietnam CCCD format) when valid.
    if (first2 >= 1 &&
        first2 <= 31 &&
        mid2 >= 1 &&
        mid2 <= 12 &&
        last4 >= 1900 &&
        last4 <= 2100) {
      return '${digits.substring(0, 2)}/${digits.substring(2, 4)}/${digits.substring(4, 8)}';
    }

    // Fallback for YYYYMMDD.
    if (first4 >= 1900 && first4 <= 2100) {
      final mm = digits.substring(4, 6);
      final dd = digits.substring(6, 8);
      return '$dd/$mm/$first4';
    }

    return trimmed;
  }

  static String _normalizeGender(String raw) {
    final lower = raw.trim().toLowerCase();
    if (lower == 'nam' || lower == 'm' || lower == 'male') return 'Nam';
    if (lower == 'nữ' || lower == 'nu' || lower == 'f' || lower == 'female') {
      return 'Nữ';
    }
    return raw.trim();
  }
}
