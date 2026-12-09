import '../models/scan_record.dart';

/// ICAO 9303 MRZ Parser with strict check-digit validation.
/// Supports:
/// - TD3: Passports worldwide (2 lines x 44 chars)
/// - TD1: Vietnam CCCD / ID Card back side (3 lines x 30 chars)
class MrzParser {
  static const Map<String, String> _countryNames = {
    'VNM': 'Việt Nam',
    'USA': 'Hoa Kỳ',
    'GBR': 'Anh',
    'FRA': 'Pháp',
    'DEU': 'Đức',
    'JPN': 'Nhật Bản',
    'KOR': 'Hàn Quốc',
    'CHN': 'Trung Quốc',
    'TWN': 'Đài Loan',
    'HKG': 'Hồng Kông',
    'SGP': 'Singapore',
    'THA': 'Thái Lan',
    'MYS': 'Malaysia',
    'IDN': 'Indonesia',
    'PHL': 'Philippines',
    'KHM': 'Campuchia',
    'LAO': 'Lào',
    'MMR': 'Myanmar',
    'AUS': 'Úc',
    'NZL': 'New Zealand',
    'CAN': 'Canada',
    'IND': 'Ấn Độ',
    'RUS': 'Nga',
    'ITA': 'Ý',
    'ESP': 'Tây Ban Nha',
    'NLD': 'Hà Lan',
    'CHE': 'Thụy Sĩ',
    'SWE': 'Thụy Điển',
    'NOR': 'Na Uy',
    'DNK': 'Đan Mạch',
    'POL': 'Ba Lan',
    'CZE': 'Séc',
    'BEL': 'Bỉ',
    'AUT': 'Áo',
    'BRA': 'Brazil',
    'MEX': 'Mexico',
    'ZAF': 'Nam Phi',
    'ARE': 'UAE',
    'SAU': 'Ả Rập Xê Út',
    'ISR': 'Israel',
    'TUR': 'Thổ Nhĩ Kỳ',
    'D<<': 'Đức',
  };

  /// Scans full OCR text block and attempts to extract either TD3 (Passport) or TD1 (CCCD back).
  static ScanRecord? parseFromOcrText(
    String ocrText, {
    bool allowPassport = true,
    bool allowIdCard = true,
    DateTime? scannedAt,
  }) {
    final sanitizedLines = ocrText
        .split(RegExp(r'\r?\n'))
        .map(_sanitizeMrzLine)
        .where((line) => line.length >= 6)
        .toList();

    final rawLines = sanitizedLines
        .where(
          (line) =>
              line.length >= 12 &&
              (line.contains('<') || _looksLikeMrzDataLine(line)),
        )
        .toList();

    if (allowPassport && rawLines.length >= 2) {
      final td3 = _tryParseTd3(rawLines, scannedAt: scannedAt);
      if (td3 != null) return td3;
    }

    // Fallback: if OCR split a tilted MRZ line into two consecutive fragments,
    // stitch adjacent fragments and retry TD3 parsing.
    if (allowPassport && sanitizedLines.length >= 3) {
      final mergedLines = _buildMergedFragmentLines(sanitizedLines);
      if (mergedLines.length >= 2) {
        final td3 = _tryParseTd3(mergedLines, scannedAt: scannedAt);
        if (td3 != null) return td3;
      }
    }

    if (allowIdCard && rawLines.length >= 3) {
      final td1 = _tryParseTd1(rawLines, scannedAt: scannedAt);
      if (td1 != null) return td1;
    }

    return null;
  }

  /// Matches MRZ data lines that contain no `<` filler characters (for example
  /// passports whose 14-char optional/personal field is completely filled, such
  /// as South Korean passports: `M838133440KOR8411132M29072401151117V18775666`).
  static bool _looksLikeMrzDataLine(String line) {
    if (line.length < 24 || line.length > 52) return false;
    final digitCount = RegExp(r'\d').allMatches(line).length;
    return digitCount >= 10;
  }

  /// Builds candidate lines by joining adjacent short fragments that ML Kit may
  /// have split across a slightly tilted passport MRZ line.
  static List<String> _buildMergedFragmentLines(List<String> lines) {
    final result = <String>[];
    for (int i = 0; i < lines.length; i++) {
      final current = lines[i];
      if (current.length >= 12 &&
          (current.contains('<') || _looksLikeMrzDataLine(current))) {
        result.add(current);
      }
      if (i + 1 < lines.length) {
        final combined = '$current${lines[i + 1]}';
        if (combined.length >= 36 &&
            combined.length <= 50 &&
            (combined.contains('<<') || _looksLikeMrzDataLine(combined))) {
          result.add(combined);
        }
      }
    }
    return result;
  }

  /// TD3 Passport: 2 lines of 44 characters.
  static ScanRecord? _tryParseTd3(
    List<String> lines, {
    DateTime? scannedAt,
  }) {
    for (int i = 0; i < lines.length - 1; i++) {
      final l1Raw = _fitNameLine(lines[i], 44, mustStartWith: 'P');
      if (l1Raw == null) continue;

      // Line 1 of passport starts with P (e.g. P<, PM, PS, PD, PO...)
      if (!l1Raw.startsWith('P')) continue;

      final maxLookahead = (i + 3 < lines.length) ? i + 3 : lines.length - 1;
      for (int j = i + 1; j <= maxLookahead; j++) {
        final l2Candidates = _fitDataLineCandidates(lines[j], 44);
        for (final l2Raw in l2Candidates) {
          final parsed = _parseTd3Pair(
            l1Raw: l1Raw,
            l2Raw: l2Raw,
            scannedAt: scannedAt,
          );
          if (parsed != null) return parsed;
        }
      }
    }
    return null;
  }

  static ScanRecord? _parseTd3Pair({
    required String l1Raw,
    required String l2Raw,
    DateTime? scannedAt,
  }) {
    // Line 2 layout (44 chars):
    // 0..8   Passport number (9)
    // 9      Check digit (1)
    // 10..12 Nationality (3)
    // 13..18 Date of birth YYMMDD (6)
    // 19     Check digit (1)
    // 20     Sex M/F/< (1)
    // 21..26 Expiry date YYMMDD (6)
    // 27     Check digit (1)
    // 28..41 Optional data / Personal number (14)
    // 42     Optional check digit (1)
    // 43     Composite check digit (1)
    final docNumberRaw = l2Raw.substring(0, 9);
    final docCheck = _fixDigit(l2Raw[9]);
    final nationalityRaw = _fixAlpha(l2Raw.substring(10, 13));
    final dobRaw = _fixDigits(l2Raw.substring(13, 19));
    final dobCheck = _fixDigit(l2Raw[19]);
    final sexChar = l2Raw[20];
    final expiryRaw = _fixDigits(l2Raw.substring(21, 27));
    final expiryCheck = _fixDigit(l2Raw[27]);
    final optionalRaw = l2Raw.substring(28, 42);
    final optionalCheck = l2Raw[42] == '<' ? '<' : _fixDigit(l2Raw[42]);
    final compositeCheck = _fixDigit(l2Raw[43]);

    // Validate DOB and Expiry digits & check digits first (strict!)
    if (!_isValidDate6(dobRaw) || !_isValidDate6(expiryRaw)) return null;
    if (!verifyCheckDigit(dobRaw, dobCheck)) return null;
    if (!verifyCheckDigit(expiryRaw, expiryCheck)) return null;

    // Try raw docNumber first; if check digit fails, try smart OCR fix on numeric suffix
    String? validDocNumber;
    if (verifyCheckDigit(docNumberRaw, docCheck)) {
      validDocNumber = docNumberRaw;
    } else {
      final fixedDoc = _tryFixPassportNumber(docNumberRaw, docCheck);
      if (fixedDoc != null) {
        validDocNumber = fixedDoc;
      }
    }
    if (validDocNumber == null) return null;

    // Verify optional check digit & composite check digit (with smart OCR repair for optional field)
    final validOptional = _resolveValidOptional(
      optionalRaw: optionalRaw,
      optionalCheck: optionalCheck,
      prefixForComposite: '$validDocNumber$docCheck$dobRaw$dobCheck$expiryRaw$expiryCheck',
      compositeCheck: compositeCheck,
    );
    if (validOptional == null) return null;

    final cleanDocNo = validDocNumber.replaceAll('<', '').trim();
    if (cleanDocNo.length < 5) return null;

    final cleanOptional = validOptional.replaceAll('<', '').trim();
    final nationalityCode = nationalityRaw.replaceAll('<', '');

    // Align Line 1 header against Line 2's verified nationality code so a
    // dropped `<` (e.g. `PVNMTA<<...`) or extra `<` (`P<<VNMTA<<...`) never
    // slices off the first letter of the surname (`TA` -> `A`).
    final (:issuingCode, :nameField) = _extractTd3HeaderAndName(
      l1Raw,
      nationalityCode: nationalityCode,
    );
    final fullName = _parseMrzName(
      nameField,
      issuingCountry: issuingCode,
      nationality: nationalityCode,
    );
    if (fullName.isEmpty) return null;

    return ScanRecord(
      documentType: DocumentType.passport,
      scanSource: ScanSource.passportMrz,
      documentNumber: cleanDocNo,
      oldIdNumber: cleanOptional,
      fullName: fullName,
      dateOfBirth: _formatMrzDob(dobRaw),
      gender: _parseMrzSex(sexChar),
      nationality: _countryName(nationalityCode),
      issuingCountry: issuingCode.isEmpty ? nationalityCode : issuingCode,
      expiryDate: _formatMrzExpiry(expiryRaw),
      rawData: '$l1Raw\n$l2Raw',
      scannedAt: scannedAt ?? DateTime.now(),
    );
  }

  /// Extracts `(issuingCode, nameField)` from TD3 Line 1 while tolerating a
  /// missing `<` (`PVNMTA<<...`) or extra `<` (`P<<VNMTA<<...`) in the 5-char
  /// passport header.
  static ({String issuingCode, String nameField}) _extractTd3HeaderAndName(
    String l1Raw, {
    required String nationalityCode,
  }) {
    final at2 = _fixAlpha(l1Raw.substring(2, 5)).replaceAll('<', '');
    final at1 = _fixAlpha(l1Raw.substring(1, 4)).replaceAll('<', '');
    final at3 = l1Raw.length >= 6
        ? _fixAlpha(l1Raw.substring(3, 6)).replaceAll('<', '')
        : '';

    // 1. Standard position (indices 2..4, name starts at 5)
    if ((nationalityCode.isNotEmpty && at2 == nationalityCode) ||
        _countryNames.containsKey(at2)) {
      return (issuingCode: at2, nameField: l1Raw.substring(5));
    }

    // 2. Dropped `<` after `P` (e.g. `PVNMTA<<...`, country at 1..3, name at 4)
    if ((nationalityCode.isNotEmpty && at1 == nationalityCode) ||
        _countryNames.containsKey(at1)) {
      return (issuingCode: at1, nameField: l1Raw.substring(4));
    }

    // 3. Extra `<` in header (e.g. `P<<VNMTA<<...`, country at 3..5, name at 6)
    if (at3.isNotEmpty &&
        ((nationalityCode.isNotEmpty && at3 == nationalityCode) ||
            _countryNames.containsKey(at3))) {
      return (issuingCode: at3, nameField: l1Raw.substring(6));
    }

    return (issuingCode: at2, nameField: l1Raw.substring(5));
  }

  static String? _resolveValidOptional({
    required String optionalRaw,
    required String optionalCheck,
    required String prefixForComposite,
    required String compositeCheck,
  }) {
    final hasOptional = optionalRaw.replaceAll('<', '').isNotEmpty;
    final hasNumericOptCheck = RegExp(r'^\d$').hasMatch(optionalCheck);

    bool matches(String candidate) {
      if (hasOptional && hasNumericOptCheck) {
        if (!verifyCheckDigit(candidate, optionalCheck)) return false;
      }
      return verifyCheckDigit(
        '$prefixForComposite$candidate$optionalCheck',
        compositeCheck,
      );
    }

    if (matches(optionalRaw)) return optionalRaw;

    final digitsFixed = _fixDigitsPreserveAngle(optionalRaw);
    if (digitsFixed != optionalRaw && matches(digitsFixed)) {
      return digitsFixed;
    }

    // Tier 1: Repair OCR letter->digit & similar-shape letter/digit swaps
    // first so we never corrupt valid digits (e.g. '5' -> 'S') before fixing
    // an actual letter confusion (e.g. 'U' -> 'V').
    const primarySwaps = <String, List<String>>{
      'O': ['0'],
      'D': ['0'],
      'Q': ['0'],
      'I': ['1'],
      'L': ['1'],
      'T': ['1'],
      'B': ['8'],
      'S': ['5'],
      'Z': ['2'],
      'G': ['6'],
      'U': ['V', '0'],
      'Y': ['V'],
      'V': ['U', 'Y'],
      '7': ['1'],
      '1': ['7'],
    };

    // Tier 2: Only if Tier 1 fails, try digit->letter swaps for alphanumeric fields.
    const secondarySwaps = <String, List<String>>{
      '0': ['O', 'D', 'Q'],
      '1': ['I', 'L'],
      '8': ['B'],
      '5': ['S'],
      '2': ['Z'],
      '6': ['G'],
    };

    for (final swaps in [primarySwaps, secondarySwaps]) {
      for (final base in {optionalRaw, digitsFixed}) {
        final chars = base.split('');
        for (int i = 0; i < chars.length; i++) {
          final alts = swaps[chars[i]];
          if (alts == null) continue;
          for (final alt in alts) {
            final candidate = List<String>.from(chars);
            candidate[i] = alt;
            final joined = candidate.join();
            if (matches(joined)) return joined;
          }
        }
      }
    }

    return null;
  }

  /// TD1 ID Card (Vietnam CCCD back): 3 consecutive lines of 30 characters.
  static ScanRecord? _tryParseTd1(
    List<String> lines, {
    DateTime? scannedAt,
  }) {
    for (int i = 0; i < lines.length - 2; i++) {
      final l1 = _fitDataLine(lines[i], 30);
      final l2 = _fitDataLine(lines[i + 1], 30);
      final l3 = _fitNameLine(lines[i + 2], 30);
      if (l1 == null || l2 == null || l3 == null) continue;

      if (!l1.startsWith('I') && !l1.startsWith('A') && !l1.startsWith('C')) {
        continue;
      }

      final issuingCode = _fixAlpha(l1.substring(2, 5)).replaceAll('<', '');
      final docNoField = _fixDigitsPreserveAngle(l1.substring(5, 14));
      final docCheck = _fixDigit(l1[14]);
      final opt1 = l1.substring(15, 30);

      final dobRaw = _fixDigits(l2.substring(0, 6));
      final dobCheck = _fixDigit(l2[6]);
      final sexChar = l2[7];
      final expiryRaw = _fixDigits(l2.substring(8, 14));
      final expiryCheck = _fixDigit(l2[14]);
      final natCode = _fixAlpha(l2.substring(15, 18)).replaceAll('<', '');
      final opt2 = l2.substring(18, 29);
      final compositeCheck = _fixDigit(l2[29]);

      if (!_isValidDate6(dobRaw) || !_isValidDate6(expiryRaw)) continue;
      if (!verifyCheckDigit(docNoField, docCheck)) continue;
      if (!verifyCheckDigit(dobRaw, dobCheck)) continue;
      if (!verifyCheckDigit(expiryRaw, expiryCheck)) continue;

      final compositeInput =
          '$docNoField$docCheck$opt1$dobRaw$dobCheck$expiryRaw$expiryCheck$opt2';
      if (!verifyCheckDigit(compositeInput, compositeCheck)) continue;

      final fullName = _parseMrzName(
        l3,
        issuingCountry: issuingCode,
        nationality: natCode,
      );
      if (fullName.isEmpty) continue;

      // On Vietnam CCCD TD1, the full 12-digit CCCD is placed in opt1 (positions 15..26 of line 1)
      final opt1Digits = _fixDigits(opt1.replaceAll('<', ''));
      final cccd12Match = RegExp(r'\d{12}').firstMatch(opt1Digits);
      final docNumber =
          cccd12Match?.group(0) ?? docNoField.replaceAll('<', '');

      return ScanRecord(
        documentType: DocumentType.cccd,
        scanSource: ScanSource.cccdMrz,
        documentNumber: docNumber,
        fullName: fullName,
        dateOfBirth: _formatMrzDob(dobRaw),
        gender: _parseMrzSex(sexChar),
        nationality: _countryName(natCode.isEmpty ? issuingCode : natCode),
        issuingCountry: issuingCode.isEmpty ? 'VNM' : issuingCode,
        expiryDate: _formatMrzExpiry(expiryRaw),
        rawData: '$l1\n$l2\n$l3',
        scannedAt: scannedAt ?? DateTime.now(),
      );
    }
    return null;
  }

  /// ICAO 9303 weighted check digit calculation (weights 7, 3, 1 mod 10).
  static int computeCheckDigit(String input) {
    const weights = [7, 3, 1];
    int sum = 0;
    for (int i = 0; i < input.length; i++) {
      final value = _charValue(input.codeUnitAt(i));
      if (value < 0) return -1;
      sum += value * weights[i % 3];
    }
    return sum % 10;
  }

  static bool verifyCheckDigit(String input, String expectedDigit) {
    if (expectedDigit.length != 1) return false;
    final expected = int.tryParse(expectedDigit);
    if (expected == null) return false;
    return computeCheckDigit(input) == expected;
  }

  static int _charValue(int codeUnit) {
    if (codeUnit == 60) return 0; // '<'
    if (codeUnit >= 48 && codeUnit <= 57) return codeUnit - 48; // '0'-'9'
    if (codeUnit >= 65 && codeUnit <= 90) return codeUnit - 55; // 'A'-'Z' -> 10..35
    return -1;
  }

  static String _sanitizeMrzLine(String line) {
    var s = line.toUpperCase().replaceAll(' ', '');
    // Real Google ML Kit Latin OCR maps a single `<` to `«`, `‹`, `(`, `[`, etc.
    s = s
        .replaceAll('«', '<')
        .replaceAll('‹', '<')
        .replaceAll('(', '<')
        .replaceAll('[', '<')
        .replaceAll('{', '<')
        .replaceAll('≤', '<')
        .replaceAll('≪', '<')
        .replaceAll('〈', '<')
        .replaceAll('《', '<');
    s = s.replaceAll(RegExp(r'[^A-Z0-9<]'), '');
    return s;
  }

  /// Returns all plausible length-[target] candidates for a check-digit-protected
  /// MRZ data line (exact match, filler `<` drift repair, or trimming up to 4
  /// stray leading/trailing OCR characters).
  static List<String> _fitDataLineCandidates(String line, int target) {
    final candidates = <String>{};

    if (line.length == target) {
      candidates.add(line);
      return candidates.toList();
    }

    final single = _fitDataLine(line, target);
    if (single != null) candidates.add(single);

    if (line.length > target && line.length <= target + 4) {
      final extra = line.length - target;
      for (int offset = 0; offset <= extra; offset++) {
        candidates.add(line.substring(offset, offset + target));
      }
    }

    return candidates.toList();
  }

  /// Fits a check-digit-protected MRZ data line to [target] length, allowing
  /// minor filler `<` drift (e.g. ML Kit dropping/adding 1-2 `<` inside long
  /// `<<<<` runs right before the final composite check digit).
  static String? _fitDataLine(String line, int target) {
    final direct = _fitLength(line, target);
    if (direct != null) return direct;

    // If line is slightly shorter/longer (within +/- 5 chars) and ends with
    // a long `<` run followed by 1 check digit (common in TD1 line 2 & TD3 line 2),
    // adjust only the `<` filler run so the check digit remains at the end.
    final diff = target - line.length;
    if (diff.abs() <= 5) {
      final fillerMatch = RegExp(r'(<{3,})([A-Z0-9<])$').firstMatch(line);
      if (fillerMatch != null) {
        final fillers = fillerMatch.group(1)!;
        final newFillerLen = fillers.length + diff;
        if (newFillerLen >= 1) {
          final prefix = line.substring(0, fillerMatch.start);
          final suffix = fillerMatch.group(2)!;
          return '$prefix${'<' * newFillerLen}$suffix';
        }
      }
      // Also allow trailing `<` padding for TD1 line 1 (ends with `<<<`).
      if (diff > 0 && line.endsWith('<')) {
        return line.padRight(target, '<');
      }
    }
    return null;
  }

  /// Fits an MRZ name line (TD3 line 1 or TD1 line 3) where ML Kit frequently
  /// truncates trailing `<` fillers or misreads `<` as `K` inside trailing `<<<`.
  static String? _fitNameLine(
    String line,
    int target, {
    String? mustStartWith,
  }) {
    if (mustStartWith != null && !line.startsWith(mustStartWith)) {
      return null;
    }
    if (!line.contains('<<') && '<'.allMatches(line).length < 2) return null;

    // Clean common ML Kit `<` -> `K`/`C` artifacts strictly inside or at the
    // end of trailing `<` filler runs (including single `<` + `KKK` at EOL).
    var cleaned = line;
    while (true) {
      var next = cleaned.replaceFirstMapped(
        RegExp(r'(<+)[KC]+(<+)$'),
        (m) =>
            '${m.group(1)}${'<' * (m.group(0)!.length - m.group(1)!.length - m.group(2)!.length)}${m.group(2)}',
      );
      next = next.replaceFirstMapped(
        RegExp(r'(<{2,})[KC]+$'),
        (m) => '<' * m.group(0)!.length,
      );
      next = next.replaceFirstMapped(
        RegExp(r'(<+)[KC]{2,}$'),
        (m) => '<' * m.group(0)!.length,
      );
      if (next == cleaned) break;
      cleaned = next;
    }

    if (cleaned.length == target) return cleaned;
    if (cleaned.length < target && cleaned.length >= 10) {
      return cleaned.padRight(target, '<');
    }
    if (cleaned.length > target && cleaned.length <= target + 12) {
      return cleaned.substring(0, target);
    }
    return null;
  }

  static String? _fitLength(String line, int target) {
    if (line.length == target) return line;
    // Allow minor OCR clipping (+/- 2 chars) if line ends with fillers '<'
    if (line.length == target - 1 || line.length == target - 2) {
      if (line.endsWith('<')) {
        return line.padRight(target, '<');
      }
      return null;
    }
    if (line.length == target + 1 || line.length == target + 2) {
      // Sometimes extra stray char appears at end or start
      final trimmedEnd = line.substring(0, target);
      if (trimmedEnd.startsWith('P') ||
          trimmedEnd.startsWith('I') ||
          trimmedEnd.contains('<<')) {
        return trimmedEnd;
      }
      return line.substring(line.length - target);
    }
    return null;
  }

  static String? _tryFixPassportNumber(String raw, String expectedCheck) {
    // Variant 1: Keep prefix letter(s), fix trailing digits
    final chars = raw.split('');
    for (int prefixLen = 0; prefixLen <= 2; prefixLen++) {
      final candidate = List<String>.from(chars);
      for (int i = prefixLen; i < candidate.length; i++) {
        if (candidate[i] != '<') {
          candidate[i] = _fixDigit(candidate[i]);
        }
      }
      final joined = candidate.join();
      if (verifyCheckDigit(joined, expectedCheck)) return joined;
    }
    // Variant 2: Single-character O<->0 or I<->1 flip
    const swaps = {
      'O': '0',
      '0': 'O',
      'I': '1',
      '1': 'I',
      'B': '8',
      '8': 'B',
      'S': '5',
      '5': 'S',
      'Z': '2',
      '2': 'Z',
    };
    for (int i = 0; i < chars.length; i++) {
      final alt = swaps[chars[i]];
      if (alt != null) {
        final candidate = List<String>.from(chars);
        candidate[i] = alt;
        final joined = candidate.join();
        if (verifyCheckDigit(joined, expectedCheck)) return joined;
      }
    }
    return null;
  }

  static String _fixDigit(String ch) {
    switch (ch) {
      case 'O':
      case 'Q':
      case 'D':
        return '0';
      case 'I':
      case 'L':
      case 'T':
        return '1';
      case 'Z':
        return '2';
      case 'S':
        return '5';
      case 'G':
        return '6';
      case 'B':
        return '8';
      default:
        return ch;
    }
  }

  static String _fixDigits(String s) {
    return s.split('').map(_fixDigit).join();
  }

  static String _fixDigitsPreserveAngle(String s) {
    return s.split('').map((c) => c == '<' ? '<' : _fixDigit(c)).join();
  }

  static String _fixAlpha(String s) {
    return s.split('').map((ch) {
      switch (ch) {
        case '0':
          return 'O';
        case '1':
          return 'I';
        case '5':
          return 'S';
        case '8':
          return 'B';
        default:
          return ch;
      }
    }).join();
  }

  static bool _isValidDate6(String yymmdd) {
    if (!RegExp(r'^\d{6}$').hasMatch(yymmdd)) return false;
    final mm = int.parse(yymmdd.substring(2, 4));
    final dd = int.parse(yymmdd.substring(4, 6));
    return mm >= 1 && mm <= 12 && dd >= 1 && dd <= 31;
  }

  static String _formatMrzDob(String yymmdd) {
    final yy = int.parse(yymmdd.substring(0, 2));
    final mm = yymmdd.substring(2, 4);
    final dd = yymmdd.substring(4, 6);
    final currentYearShort = DateTime.now().year % 100;
    final year = yy <= currentYearShort ? 2000 + yy : 1900 + yy;
    return '$dd/$mm/$year';
  }

  static String _formatMrzExpiry(String yymmdd) {
    final yy = int.parse(yymmdd.substring(0, 2));
    final mm = yymmdd.substring(2, 4);
    final dd = yymmdd.substring(4, 6);
    final year = yy >= 80 ? 1900 + yy : 2000 + yy;
    return '$dd/$mm/$year';
  }

  static String _parseMrzSex(String ch) {
    if (ch == 'M') return 'Nam';
    if (ch == 'F') return 'Nữ';
    return '';
  }

  static String _parseMrzName(
    String field, {
    String issuingCountry = '',
    String nationality = '',
  }) {
    final isVietnamese = issuingCountry == 'VNM' || nationality == 'VNM';
    var body = field.replaceAll(RegExp(r'<+$'), '');
    if (body.isEmpty) return '';

    // In Vietnamese MRZ, `KK` never appears inside any real word — when ML Kit
    // misreads both chevrons of `<<` as `K` (e.g. `TAKKTHI<THU<HOAI`), restore `<<`.
    if (isVietnamese && !body.contains('<<') && body.contains('KK')) {
      body = body.replaceFirst('KK', '<<');
    }

    // Universal repair: every valid ICAO MRZ with surname + given name has a `<<`
    // separator. If ML Kit misread one `<` of `<<` as `K` (the #1 OCR-B `<`
    // confusion, e.g. `TA<<THI` -> `TAK<THI` or `TA<KTHI`), restore `<<`.
    if (!body.contains('<<') && body.contains('<')) {
      body = _repairBrokenNameSeparator(body);
    }

    final parts = body.split('<<');
    final surnameTokens = parts.isNotEmpty
        ? _cleanMrzNameTokens(
            _fixAlpha(parts[0]).split('<'),
            isVietnamese: isVietnamese,
          )
        : const <String>[];
    final givenTokens = parts.length > 1
        ? _cleanMrzNameTokens(
            _fixAlpha(parts.sublist(1).join('<')).split('<'),
            isVietnamese: isVietnamese,
          )
        : const <String>[];

    final combined = [...surnameTokens, ...givenTokens]
        .where((p) => p.isNotEmpty)
        .toList();

    // Strip any stray trailing filler-noise tokens (e.g. `KKK`, `CK`, or
    // standalone `K`/`C` at the end of a Vietnamese MRZ name).
    while (combined.length > 1) {
      final last = combined.last;
      final isFillerNoise = RegExp(r'^[KC]{2,}$').hasMatch(last) ||
          (isVietnamese && (last == 'K' || last == 'C'));
      if (!isFillerNoise) break;
      combined.removeLast();
    }

    return combined.join(' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// Repairs a single `<` -> `K` OCR misread at the surname/given-name `<<`
  /// boundary when `body` contains `<` separators but no `<<`.
  static String _repairBrokenNameSeparator(String body) {
    final tokens = body.split('<').where((t) => t.isNotEmpty).toList();
    if (tokens.length < 2) return body;

    final first = _fixAlpha(tokens[0]);
    final second = _fixAlpha(tokens[1]);

    // Case 1: First `<` of `<<` misread as `K` (e.g. `TAK<THI`, `NGUYENK<VAN`, `PARKK<JISUNG`)
    if (first.length >= 2 &&
        first.endsWith('K') &&
        !_hasImpossibleLeadingK(second)) {
      tokens[0] = first.substring(0, first.length - 1);
      return '${tokens[0]}<<${tokens.sublist(1).join('<')}';
    }

    // Case 2: Second `<` of `<<` misread as `K` (e.g. `TA<KTHI`, `PARK<KJISUNG`)
    if (second.length >= 2 && second.startsWith('K')) {
      tokens[1] = second.substring(1);
      return '${tokens[0]}<<${tokens.sublist(1).join('<')}';
    }

    return body;
  }

  /// Detects impossible `K + consonant` starts caused by `<` -> `K` OCR noise
  /// (e.g. `KTHI`, `KVAN`, `KMINH`, `KJISUNG`, `KKIM`) while preserving valid
  /// starts like `KHANH`, `KHOA`, `KRISTIN`, `KLAUS`, `KWON`, `KYLE`, `KNIGHT`.
  static bool _hasImpossibleLeadingK(String word) {
    return RegExp(r'^K(?:[BCDFGJMPQSTVXZ]|K)').hasMatch(word);
  }

  static final RegExp _vietnameseSyllableRegex = RegExp(
    r'^(?:NGH|NG|NH|CH|GH|GI|KH|PH|QU|TH|TR|[BCDGHKLMNPQRSTVX])?[AEIOUY]{1,3}(?:CH|NG|NH|[CMNPT])?$',
  );

  static bool _isValidVietnameseSyllable(String word) {
    if (word.isEmpty || word.length > 7) return false;
    return _vietnameseSyllableRegex.hasMatch(word);
  }

  /// Splits a Vietnamese MRZ token merged by `<` -> `C` or `K` OCR confusion
  /// (e.g. `THUCHOAI` -> `['THU', 'HOAI']`, `THICTHU` -> `['THI', 'THU']`,
  /// `TAKTHI` -> `['TA', 'THI']`). Valid single syllables (such as `THUC`,
  /// `PHUC`, `QUACH`, `KHANH`) are never modified.
  static List<String> _splitMergedVietnameseToken(
    String token, {
    int depth = 0,
  }) {
    if (_isValidVietnameseSyllable(token) || depth >= 3) {
      return [token];
    }

    // Prefer splitting on `KK`/`K` first, then single `C` (right-to-left so
    // `NGOCCHOA` splits as `NGOC` + `HOA` instead of `NGO` + `HOA`), then `CC`/`CK`/`KC`.
    for (final pattern in [RegExp(r'KK'), RegExp(r'K'), RegExp(r'C'), RegExp(r'CC|CK|KC')]) {
      final matches = pattern.allMatches(token).toList().reversed;
      for (final m in matches) {
        if (m.start == 0 || m.end == token.length) continue;
        final left = token.substring(0, m.start);
        final right = token.substring(m.end);
        if (!_isValidVietnameseSyllable(left)) continue;
        if (_isValidVietnameseSyllable(right)) {
          return [left, right];
        }
        final rightSplit = _splitMergedVietnameseToken(
          right,
          depth: depth + 1,
        );
        if (rightSplit.length > 1 &&
            rightSplit.every(_isValidVietnameseSyllable)) {
          return [left, ...rightSplit];
        }
      }
    }

    return [token];
  }

  /// Cleans individual MRZ name tokens. For Vietnamese (`VNM`) documents:
  /// - strips trailing/leading `<` -> `K` OCR noise (no standard Vietnamese
  ///   syllable ends with `K`)
  /// - splits tokens merged by `<` -> `C`/`K` (e.g. `THUCHOAI` -> `THU HOAI`)
  static List<String> _cleanMrzNameTokens(
    List<String> rawTokens, {
    required bool isVietnamese,
  }) {
    final result = <String>[];
    for (final raw in rawTokens) {
      var token = raw.trim();
      if (token.isEmpty) continue;
      if (isVietnamese) {
        while (token.length >= 3 && token.endsWith('K')) {
          token = token.substring(0, token.length - 1);
        }
        while (token.length >= 3 && _hasImpossibleLeadingK(token)) {
          token = token.substring(1);
        }
        if (token.isNotEmpty) {
          result.addAll(_splitMergedVietnameseToken(token));
        }
      } else {
        result.add(token);
      }
    }
    return result;
  }

  static String _countryName(String iso3) {
    if (iso3.isEmpty) return '';
    return _countryNames[iso3] ?? iso3;
  }
}
