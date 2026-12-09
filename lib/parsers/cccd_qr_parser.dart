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
/// Standard format:
/// `CCCD_12_DIGITS|OLD_CMND|FULL_NAME|DDMMYYYY|GENDER|ADDRESS|ISSUE_DDMMYYYY`
class CccdQrParser {
  static final RegExp _cccd12Regex = RegExp(r'^\d{12}$');
  static final RegExp _date8Regex = RegExp(r'^\d{8}$');

  static CccdQrParseResult parse(
    String rawValue, {
    DateTime? scannedAt,
  }) {
    final cleaned = rawValue.trim();
    if (cleaned.isEmpty) {
      return const CccdQrParseResult(status: CccdQrStatus.invalid);
    }

    if (cleaned.contains('|')) {
      final parts = cleaned.split('|').map((e) => e.trim()).toList();
      if (parts.length >= 6 && _cccd12Regex.hasMatch(parts[0])) {
        final cccd = parts[0];
        final oldId = parts[1];
        final fullName = parts[2];
        final dob = _formatDate8(parts[3]);
        final gender = _normalizeGender(parts[4]);
        final address = parts[5];
        final issueDate = parts.length >= 7 ? _formatDate8(parts[6]) : '';

        if (fullName.isEmpty) {
          return const CccdQrParseResult(status: CccdQrStatus.invalid);
        }

        return CccdQrParseResult(
          status: CccdQrStatus.success,
          record: ScanRecord(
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
            rawData: cleaned,
            scannedAt: scannedAt ?? DateTime.now(),
          ),
        );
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

  static String _formatDate8(String input) {
    final digits = input.replaceAll(RegExp(r'\D'), '');
    if (!_date8Regex.hasMatch(digits)) return input;
    final dd = digits.substring(0, 2);
    final mm = digits.substring(2, 4);
    final yyyy = digits.substring(4, 8);
    return '$dd/$mm/$yyyy';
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
