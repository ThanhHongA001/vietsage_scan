import '../models/scan_record.dart';

/// Fallback OCR parser for VNeID electronic CCCD card images ("ảnh VNeID cứng ở căn cước")
/// and physical CCCD front side when QR code is blurred, glared, or cropped out.
class VneidOcrParser {
  static final RegExp _cccd12Regex = RegExp(r'\b(0\d{11})\b');
  static final RegExp _dateRegex =
      RegExp(r'\b([0-3]\d)[/.\-]([0-1]\d)[/.\-]((?:19|20)\d{2})\b');

  static ScanRecord? parseFromOcrText(
    String ocrText, {
    DateTime? scannedAt,
  }) {
    final rawLines = ocrText
        .split(RegExp(r'\r?\n'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();

    if (rawLines.length < 3) return null;

    // 1. Must contain a valid 12-digit Vietnam CCCD number (starts with 0)
    final cccdMatch = _cccd12Regex.firstMatch(ocrText);
    if (cccdMatch == null) return null;
    final cccdNumber = cccdMatch.group(1)!;

    // 2. Extract Full Name (line after "Họ và tên" / "Full name", or uppercase Vietnamese name line)
    final fullName = _extractFullName(rawLines);
    if (fullName.isEmpty) return null;

    // 3. Extract Dates (DOB is earliest valid date; Expiry date if > current year - 5 & != DOB)
    final dates = _extractDates(ocrText);
    if (dates.isEmpty) return null;
    final dob = dates.first;
    final expiryDate = dates.length >= 2 ? dates.last : '';

    // 4. Extract Gender
    final gender = _extractGender(ocrText);

    // 5. Extract Address (Place of residence / Nơi thường trú)
    final address = _extractAddress(rawLines);

    return ScanRecord(
      documentType: DocumentType.cccd,
      scanSource: ScanSource.vneidOcr,
      documentNumber: cccdNumber,
      fullName: fullName,
      dateOfBirth: dob,
      gender: gender,
      nationality: 'Việt Nam',
      issuingCountry: 'VNM',
      address: address,
      expiryDate: expiryDate,
      rawData: ocrText.trim(),
      scannedAt: scannedAt ?? DateTime.now(),
    );
  }

  static String _extractFullName(List<String> lines) {
    for (int i = 0; i < lines.length; i++) {
      final lower = lines[i].toLowerCase();
      if (lower.contains('họ và tên') ||
          lower.contains('ho va ten') ||
          lower.contains('full name') ||
          lower.contains('họ, chữ đệm và tên')) {
        // Check same line after ':'
        final colonIdx = lines[i].indexOf(':');
        if (colonIdx != -1) {
          final after = lines[i].substring(colonIdx + 1).trim();
          if (_looksLikeName(after)) return after;
        }
        // Check next line
        if (i + 1 < lines.length && _looksLikeName(lines[i + 1])) {
          return lines[i + 1].trim();
        }
      }
    }
    return '';
  }

  static bool _looksLikeName(String text) {
    final cleaned = text.trim();
    if (cleaned.length < 5 || cleaned.length > 50) return false;
    if (RegExp(r'\d').hasMatch(cleaned)) return false;
    final words = cleaned.split(RegExp(r'\s+'));
    if (words.length < 2) return false;
    final lower = cleaned.toLowerCase();
    const blocked = [
      'cộng hòa',
      'xã hội',
      'việt nam',
      'độc lập',
      'căn cước',
      'citizen',
      'identity',
      'socialist',
      'republic',
      'date of birth',
      'nationality',
      'place of',
    ];
    for (final b in blocked) {
      if (lower.contains(b)) return false;
    }
    return true;
  }

  static List<String> _extractDates(String text) {
    final matches = _dateRegex.allMatches(text);
    final parsed = <({DateTime dt, String formatted})>[];
    for (final m in matches) {
      final dd = int.tryParse(m.group(1)!) ?? 0;
      final mm = int.tryParse(m.group(2)!) ?? 0;
      final yyyy = int.tryParse(m.group(3)!) ?? 0;
      if (dd >= 1 && dd <= 31 && mm >= 1 && mm <= 12 && yyyy >= 1900 && yyyy <= 2100) {
        parsed.add((
          dt: DateTime(yyyy, mm, dd),
          formatted:
              '${dd.toString().padLeft(2, '0')}/${mm.toString().padLeft(2, '0')}/$yyyy',
        ));
      }
    }
    parsed.sort((a, b) => a.dt.compareTo(b.dt));
    return parsed.map((e) => e.formatted).toSet().toList();
  }

  static String _extractGender(String text) {
    final match = RegExp(
      r'(?:Giới tính|Gioi tinh|Sex)[^a-zA-ZÀ-ỹ]*(Nam|Nữ|Nu|Male|Female)',
      caseSensitive: false,
    ).firstMatch(text);
    if (match != null) {
      final g = match.group(1)!.toLowerCase();
      if (g == 'nam' || g == 'male') return 'Nam';
      if (g == 'nữ' || g == 'nu' || g == 'female') return 'Nữ';
    }
    return '';
  }

  static String _extractAddress(List<String> lines) {
    for (int i = 0; i < lines.length; i++) {
      final lower = lines[i].toLowerCase();
      if (lower.contains('nơi thường trú') ||
          lower.contains('noi thuong tru') ||
          lower.contains('place of residence')) {
        final collected = <String>[];
        final colonIdx = lines[i].indexOf(':');
        if (colonIdx != -1) {
          final after = lines[i].substring(colonIdx + 1).trim();
          if (after.length > 3) collected.add(after);
        }
        for (int j = i + 1; j < lines.length && j <= i + 2; j++) {
          final nextLower = lines[j].toLowerCase();
          if (nextLower.contains('có giá trị') ||
              nextLower.contains('date of expiry') ||
              nextLower.contains('ngày cấp')) {
            break;
          }
          collected.add(lines[j].trim());
        }
        return collected.join(', ').replaceAll(RegExp(r'\s+'), ' ').trim();
      }
    }
    return '';
  }
}
