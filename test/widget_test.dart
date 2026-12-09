import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart';
import 'package:vietsage_scan/models/scan_record.dart';
import 'package:vietsage_scan/parsers/cccd_qr_parser.dart';
import 'package:vietsage_scan/parsers/mrz_parser.dart';
import 'package:vietsage_scan/parsers/vneid_ocr_parser.dart';
import 'package:vietsage_scan/screens/batch_scan_screen.dart';
import 'package:vietsage_scan/screens/history_screen.dart';
import 'package:vietsage_scan/screens/login_screen.dart';
import 'package:vietsage_scan/screens/scan_result_screen.dart';
import 'package:vietsage_scan/services/app_update_service.dart';
import 'package:vietsage_scan/services/database_service.dart';
import 'package:vietsage_scan/services/document_analyzer.dart';
import 'package:vietsage_scan/services/export_service.dart';
import 'package:vietsage_scan/services/vietsage_api_service.dart';

String _buildValidTd3Mrz({
  required String issuing,
  required String surname,
  required String givenName,
  required String passportNo,
  required String nationality,
  required String dob6,
  required String sex,
  required String expiry6,
  String optional14 = '',
}) {
  final line1Body = 'P<$issuing$surname<<$givenName';
  final line1 = line1Body.padRight(44, '<').substring(0, 44);

  final docField = passportNo.padRight(9, '<').substring(0, 9);
  final docCheck = MrzParser.computeCheckDigit(docField);
  final dobCheck = MrzParser.computeCheckDigit(dob6);
  final expCheck = MrzParser.computeCheckDigit(expiry6);
  final optField = optional14.padRight(14, '<').substring(0, 14);
  final optCheck =
      optional14.isEmpty ? '<' : '${MrzParser.computeCheckDigit(optField)}';
  final compositeInput =
      '$docField$docCheck$dob6$dobCheck$expiry6$expCheck$optField$optCheck';
  final compCheck = MrzParser.computeCheckDigit(compositeInput);

  final line2 =
      '$docField$docCheck$nationality$dob6$dobCheck$sex$expiry6$expCheck$optField$optCheck$compCheck';
  return '$line1\n$line2';
}

String _buildValidTd1Mrz({
  required String issuing,
  required String shortDoc9,
  required String cccd12,
  required String dob6,
  required String sex,
  required String expiry6,
  required String nationality,
  required String surname,
  required String givenName,
}) {
  final docField = shortDoc9.padRight(9, '<').substring(0, 9);
  final docCheck = MrzParser.computeCheckDigit(docField);
  final opt1 = cccd12.padRight(15, '<').substring(0, 15);
  final line1 = 'ID$issuing$docField$docCheck$opt1';

  final dobCheck = MrzParser.computeCheckDigit(dob6);
  final expCheck = MrzParser.computeCheckDigit(expiry6);
  const opt2 = '<<<<<<<<<<<';
  final compInput = '$docField$docCheck$opt1$dob6$dobCheck$expiry6$expCheck$opt2';
  final compCheck = MrzParser.computeCheckDigit(compInput);
  final line2 = '$dob6$dobCheck$sex$expiry6$expCheck$nationality$opt2$compCheck';

  final line3 = '$surname<<$givenName'.padRight(30, '<').substring(0, 30);
  return '$line1\n$line2\n$line3';
}

void main() {
  group('CccdQrParser', () {
    test('parses standard 7-field Vietnam CCCD / VNeID card QR', () {
      const qr =
          '001090012345|012345678|Nguyễn Văn An|01021990|Nam|Số 10 Kim Mã, Ba Đình, Hà Nội|15052022';
      final result = CccdQrParser.parse(qr);

      expect(result.status, CccdQrStatus.success);
      expect(result.record, isNotNull);
      expect(result.record!.documentType, DocumentType.cccd);
      expect(result.record!.documentNumber, '001090012345');
      expect(result.record!.oldIdNumber, '012345678');
      expect(result.record!.fullName, 'Nguyễn Văn An');
      expect(result.record!.dateOfBirth, '01/02/1990');
      expect(result.record!.gender, 'Nam');
      expect(result.record!.address, 'Số 10 Kim Mã, Ba Đình, Hà Nội');
      expect(result.record!.issueDate, '15/05/2022');
    });

    test('parses Thẻ Căn cước without old CMND', () {
      const qr =
          '079204009876||Trần Thị Bình|25122004|Nữ|Phường Bến Nghé, Quận 1, TP Hồ Chí Minh|01072024';
      final result = CccdQrParser.parse(qr);

      expect(result.status, CccdQrStatus.success);
      expect(result.record!.oldIdNumber, '');
      expect(result.record!.fullName, 'Trần Thị Bình');
      expect(result.record!.gender, 'Nữ');
    });

    test('detects encrypted dynamic VNeID home-screen QR', () {
      const jwtLike =
          'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIwMDEwOTAwMTIzNDUiLCJleHAiOjE3OTAwMDAwMDB9.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c';
      final result = CccdQrParser.parse(jwtLike);

      expect(result.status, CccdQrStatus.vneidEncryptedQr);
      expect(result.message, contains('Thẻ Căn cước'));
    });

    test('rejects unrelated QR payloads', () {
      final result = CccdQrParser.parse('https://example.com/hello');
      expect(result.status, CccdQrStatus.invalid);
    });
  });

  group('MrzParser', () {
    test('parses valid Vietnam TD3 Passport MRZ with embedded CCCD', () {
      final mrz = _buildValidTd3Mrz(
        issuing: 'VNM',
        surname: 'NGUYEN',
        givenName: 'VAN<AN',
        passportNo: 'P01234567',
        nationality: 'VNM',
        dob6: '900115',
        sex: 'M',
        expiry6: '330520',
        optional14: '001090012345',
      );

      final record = MrzParser.parseFromOcrText('PASSPORT\n$mrz');
      expect(record, isNotNull);
      expect(record!.documentType, DocumentType.passport);
      expect(record.documentNumber, 'P01234567');
      expect(record.oldIdNumber, '001090012345');
      expect(record.fullName, 'NGUYEN VAN AN');
      expect(record.dateOfBirth, '15/01/1990');
      expect(record.gender, 'Nam');
      expect(record.nationality, 'Việt Nam');
      expect(record.expiryDate, '20/05/2033');
    });

    test('fixes common OCR O->0 confusion in Passport MRZ dates & numbers', () {
      final mrz = _buildValidTd3Mrz(
        issuing: 'KOR',
        surname: 'KIM',
        givenName: 'MIN<JUN',
        passportNo: 'M10203040',
        nationality: 'KOR',
        dob6: '950809',
        sex: 'M',
        expiry6: '301010',
      );

      // Simulate OCR confusing 0 -> O in line 2
      final lines = mrz.split('\n');
      final noisyLine2 = lines[1].replaceFirst('950809', '95O8O9');
      final record = MrzParser.parseFromOcrText('${lines[0]}\n$noisyLine2');

      expect(record, isNotNull);
      expect(record!.fullName, 'KIM MIN JUN');
      expect(record.nationality, 'Hàn Quốc');
      expect(record.dateOfBirth, '09/08/1995');
    });

    test('rejects Passport MRZ with corrupted check digit', () {
      final mrz = _buildValidTd3Mrz(
        issuing: 'USA',
        surname: 'DOE',
        givenName: 'JOHN',
        passportNo: '512345678',
        nationality: 'USA',
        dob6: '880412',
        sex: 'M',
        expiry6: '310412',
      );
      final lines = mrz.split('\n');
      final broken = '${lines[1].substring(0, 43)}9';
      // Ensure last char is actually changed
      final originalLast = lines[1][43];
      final tampered =
          '${lines[1].substring(0, 43)}${originalLast == '9' ? '8' : '9'}';
      expect(
        MrzParser.parseFromOcrText('${lines[0]}\n$tampered'),
        isNull,
      );
      expect(broken.length, 44);
    });

    test('parses Vietnam CCCD back TD1 MRZ (3 lines x 30 chars)', () {
      final mrz = _buildValidTd1Mrz(
        issuing: 'VNM',
        shortDoc9: '090012345',
        cccd12: '001090012345',
        dob6: '900115',
        sex: 'F',
        expiry6: '300115',
        nationality: 'VNM',
        surname: 'LE',
        givenName: 'THI<MAI',
      );

      final record = MrzParser.parseFromOcrText(mrz);
      expect(record, isNotNull);
      expect(record!.documentType, DocumentType.cccd);
      expect(record.scanSource, ScanSource.cccdMrz);
      expect(record.documentNumber, '001090012345');
      expect(record.fullName, 'LE THI MAI');
      expect(record.gender, 'Nữ');
      expect(record.dateOfBirth, '15/01/1990');
    });

    test('parses real ML Kit TD1 MRZ with guillemet « and shortened name fillers', () {
      const realMlKitOcr = '''
MẶT SAU THẺ CCCD
IDVNMO950123455079095012345<<<
9508152M3508150VNM<<«««««<<««3
NGUYEN<<VAN<AN<<<K<<<««
''';
      final record = MrzParser.parseFromOcrText(realMlKitOcr);
      expect(record, isNotNull);
      expect(record!.scanSource, ScanSource.cccdMrz);
      expect(record.documentNumber, '079095012345');
      expect(record.fullName, 'NGUYEN VAN AN');
      expect(record.dateOfBirth, '15/08/1995');
      expect(record.expiryDate, '15/08/2035');
    });

    test('parses South Korean PM Passport MRZ with no < fillers on line 2', () {
      const koreanPassportOcr = '''
REPUBLIC OF KOREA
PASSPORT
PMKORLEE<<DONGKYU<<<<<<<<<<<<<<<<<<<<<<<<<<<
M838133440KOR8411132M29072401151117V18775666
''';
      final record = MrzParser.parseFromOcrText(koreanPassportOcr);
      expect(record, isNotNull);
      expect(record!.documentType, DocumentType.passport);
      expect(record.scanSource, ScanSource.passportMrz);
      expect(record.documentNumber, 'M83813344');
      expect(record.oldIdNumber, '1151117V187756');
      expect(record.fullName, 'LEE DONGKYU');
      expect(record.dateOfBirth, '13/11/1984');
      expect(record.gender, 'Nam');
      expect(record.nationality, 'Hàn Quốc');
      expect(record.issuingCountry, 'KOR');
      expect(record.expiryDate, '24/07/2029');
    });

    test('parses South Korean MRZ even with OCR noise on optional V, trailing noise, or split line', () {
      const noisyOcr = '''
PMKORLEE<<DONGKYU<<<<««««««K
M838133440KOR8411132M29072401151117U18775666X
''';
      final record1 = MrzParser.parseFromOcrText(noisyOcr);
      expect(record1, isNotNull);
      expect(record1!.documentNumber, 'M83813344');
      expect(record1.oldIdNumber, '1151117V187756');
      expect(record1.fullName, 'LEE DONGKYU');

      const splitLineOcr = '''
PMKORLEE<<DONGKYU<<<<<<<<<<<<<<<<<<<<<<<<<<<
M838133440KOR8411132M
29072401151117V18775666
''';
      final record2 = MrzParser.parseFromOcrText(splitLineOcr);
      expect(record2, isNotNull);
      expect(record2!.documentNumber, 'M83813344');
      expect(record2.dateOfBirth, '13/11/1984');
    });

    test('repairs < misread as K in Vietnamese MRZ names (TA<< -> TAK< / TA<K / HOAIK<)', () {
      final baseTd1 = _buildValidTd1Mrz(
        issuing: 'VNM',
        shortDoc9: '095012345',
        cccd12: '034195012345',
        dob6: '950615',
        sex: 'F',
        expiry6: '350615',
        nationality: 'VNM',
        surname: 'TA',
        givenName: 'THI<THU<HOAI',
      );
      final td1Lines = baseTd1.split('\n');

      // 1. First `<` of `<<` misread as `K`: `TAK<THI<THU<HOAI`
      final r1 = MrzParser.parseFromOcrText(
        '${td1Lines[0]}\n${td1Lines[1]}\nTAK<THI<THU<HOAI<<<<<<<<<<<<<<',
      );
      expect(r1, isNotNull);
      expect(r1!.fullName, 'TA THI THU HOAI');

      // 2. Second `<` of `<<` misread as `K`: `TA<KTHI<THU<HOAI`
      final r2 = MrzParser.parseFromOcrText(
        '${td1Lines[0]}\n${td1Lines[1]}\nTA<KTHI<THU<HOAI<<<<<<<<<<<<<<',
      );
      expect(r2, isNotNull);
      expect(r2!.fullName, 'TA THI THU HOAI');

      // 3. Both `<` of `<<` misread as `K`: `TAKKTHI<THU<HOAI`
      final r3 = MrzParser.parseFromOcrText(
        '${td1Lines[0]}\n${td1Lines[1]}\nTAKKTHI<THU<HOAI<<<<<<<<<<<<<<',
      );
      expect(r3, isNotNull);
      expect(r3!.fullName, 'TA THI THU HOAI');

      // 4. First `<` of trailing `<<<` misread as `K`: `TA<<THI<THU<HOAIK<<<`
      final r4 = MrzParser.parseFromOcrText(
        '${td1Lines[0]}\n${td1Lines[1]}\nTA<<THI<THU<HOAIK<<<<<<<<<<<<<',
      );
      expect(r4, isNotNull);
      expect(r4!.fullName, 'TA THI THU HOAI');

      // 5. Passport TD3 with `P<VNMTAK<THI<THU<HOAI`
      final baseTd3 = _buildValidTd3Mrz(
        issuing: 'VNM',
        surname: 'TA',
        givenName: 'THI<THU<HOAI',
        passportNo: 'P09876543',
        nationality: 'VNM',
        dob6: '950615',
        sex: 'F',
        expiry6: '350615',
      );
      final td3Lines = baseTd3.split('\n');
      final noisyTd3Line1 = td3Lines[0].replaceFirst('TA<<', 'TAK<');
      final r5 = MrzParser.parseFromOcrText('$noisyTd3Line1\n${td3Lines[1]}');
      expect(r5, isNotNull);
      expect(r5!.fullName, 'TA THI THU HOAI');

      // 6. Preserves genuine K in Korean surname PARK and Vietnamese KHANH
      final korTd3 = _buildValidTd3Mrz(
        issuing: 'KOR',
        surname: 'PARK',
        givenName: 'JISUNG',
        passportNo: 'M12345678',
        nationality: 'KOR',
        dob6: '900225',
        sex: 'M',
        expiry6: '320225',
      );
      final korLines = korTd3.split('\n');
      expect(MrzParser.parseFromOcrText(korTd3)!.fullName, 'PARK JISUNG');
      expect(
        MrzParser.parseFromOcrText(
          '${korLines[0].replaceFirst('PARK<<', 'PARKK<')}\n${korLines[1]}',
        )!
            .fullName,
        'PARK JISUNG',
      );
      expect(
        MrzParser.parseFromOcrText(
          '${korLines[0].replaceFirst('PARK<<', 'PARK<K')}\n${korLines[1]}',
        )!
            .fullName,
        'PARK JISUNG',
      );

      final rKhanh = MrzParser.parseFromOcrText(
        '${td1Lines[0]}\n${td1Lines[1]}\nLEK<KHANH<<<<<<<<<<<<<<<<<<<<<',
      );
      expect(rKhanh, isNotNull);
      expect(rKhanh!.fullName, 'LE KHANH');

      // 7. Exact real-world passport OCR bug: dropped `<` in `P<VNM` -> `PVNM`,
      // `<` -> `C` in `THU<HOAI` -> `THUCHOAI`, and truncated trailing `<KKK`
      final rRealBug = MrzParser.parseFromOcrText(
        'PVNMTA<<THI<THUCHOAI<KKK\n${td3Lines[1]}',
      );
      expect(rRealBug, isNotNull);
      expect(rRealBug!.fullName, 'TA THI THU HOAI');

      // 8. Extra `<` in passport header (`P<<VNM`) does not leak `M` into surname
      final rExtraChevron = MrzParser.parseFromOcrText(
        'P<<VNMTA<<THI<THU<HOAI<<<<<<<<<<<<<<<<<<<<<<\n${td3Lines[1]}',
      );
      expect(rExtraChevron, isNotNull);
      expect(rExtraChevron!.fullName, 'TA THI THU HOAI');

      // 9. Preserves valid Vietnamese syllables ending in C/CH while splitting C-merged pairs
      final rValidC = MrzParser.parseFromOcrText(
        '${td1Lines[0]}\n${td1Lines[1]}\nQUACH<<THUC<NGOCCHOA<<<<<<<<<<',
      );
      expect(rValidC, isNotNull);
      expect(rValidC!.fullName, 'QUACH THUC NGOC HOA');
    });
  });

  group('VneidOcrParser', () {
    test('parses VNeID electronic CCCD screen text', () {
      const ocrSample = '''
CỘNG HÒA XÃ HỘI CHỦ NGHĨA VIỆT NAM
CĂN CƯỚC CÔNG DÂN
Số / No.: 001092004567
Họ và tên / Full name:
PHẠM MINH TUẤN
Ngày sinh / Date of birth: 14/06/1992
Giới tính / Sex: Nam   Quốc tịch / Nationality: Việt Nam
Nơi thường trú / Place of residence:
Tổ 5, Phường Dịch Vọng Hậu
Cầu Giấy, Hà Nội
Có giá trị đến: 14/06/2032
''';

      final record = VneidOcrParser.parseFromOcrText(ocrSample);
      expect(record, isNotNull);
      expect(record!.scanSource, ScanSource.vneidOcr);
      expect(record.documentNumber, '001092004567');
      expect(record.fullName, 'PHẠM MINH TUẤN');
      expect(record.dateOfBirth, '14/06/1992');
      expect(record.gender, 'Nam');
      expect(record.address, contains('Cầu Giấy, Hà Nội'));
      expect(record.expiryDate, '14/06/2032');
    });
  });

  group('ExportService', () {
    final sample = [
      ScanRecord(
        id: 1,
        documentType: DocumentType.cccd,
        scanSource: ScanSource.cccdQr,
        documentNumber: '001090012345',
        fullName: 'Nguyễn Văn An',
        dateOfBirth: '01/02/1990',
        gender: 'Nam',
        nationality: 'Việt Nam',
        address: 'Số 10 Kim Mã, Ba Đình, Hà Nội',
        note: 'Phòng 301, 2 đêm',
        scannedAt: DateTime(2026, 12, 8, 0, 15),
      ),
    ];

    test('generates UTF-8 BOM CSV without address and with proper comma escaping', () {
      final csv = ExportService.buildCsvContent(sample);
      expect(csv.startsWith('\uFEFF'), isTrue);
      expect(csv, contains('"Phòng 301, 2 đêm"'));
      expect(csv, contains('Nguyễn Văn An'));
      expect(csv, isNot(contains('Địa chỉ thường trú')));
      expect(csv, isNot(contains('Kim Mã')));
    });

    test('generates valid .xlsx Excel binary', () {
      final bytes = ExportService.buildExcelBytes(sample);
      expect(bytes.length, greaterThan(1000));
      // XLSX is a ZIP archive starting with 'PK' (0x50, 0x4B)
      expect(bytes[0], 0x50);
      expect(bytes[1], 0x4B);
    });
  });

  group('ScanResultScreen', () {
    testWidgets(
      'displays read-only single-line document fields, hides address, and allows editing note',
      (tester) async {
        final record = ScanRecord(
          id: 7,
          documentType: DocumentType.cccd,
          scanSource: ScanSource.cccdQr,
          documentNumber: '001090012345',
          oldIdNumber: '012345678',
          fullName: 'Nguyễn Văn An',
          dateOfBirth: '01/02/1990',
          gender: 'Nam',
          nationality: 'Việt Nam',
          address: 'Số 10 Kim Mã, Ba Đình, Hà Nội',
          issueDate: '15/05/2022',
          note: 'Phòng 205',
          rawData: '001090012345|012345678|Nguyễn Văn An|01021990|Nam|...|15052022',
          scannedAt: DateTime(2026, 12, 8, 20, 30),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ScanResultScreen(
              initialRecord: record,
              isEditingExisting: true,
              autoSaved: true,
            ),
          ),
        );

        // Top hero box and raw data card are hidden.
        expect(find.text('Thông tin giấy tờ'), findsOneWidget);
        expect(find.textContaining('có thể chỉnh sửa'), findsNothing);
        expect(find.text('Quét thành công • Đã lưu lịch sử'), findsNothing);
        expect(find.text('Dữ liệu gốc trong mã'), findsNothing);

        // Permanent residence is completely hidden.
        expect(find.text('Nơi thường trú'), findsNothing);
        expect(find.textContaining('Kim Mã'), findsNothing);
        expect(record.toCopyableText(), isNot(contains('Thường trú')));

        // All scanned fields are shown on individual rows.
        expect(find.text('Số CCCD / Định danh'), findsOneWidget);
        expect(find.text('Họ và tên'), findsOneWidget);
        expect(find.text('Ngày sinh'), findsOneWidget);
        expect(find.text('Giới tính'), findsOneWidget);
        expect(find.text('Quốc tịch'), findsOneWidget);

        // Scroll down to verify remaining rows and the editable Note field.
        await tester.scrollUntilVisible(
          find.byType(TextField),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('Số CMND cũ'), findsOneWidget);
        expect(find.text('Ngày cấp'), findsOneWidget);
        expect(find.text('Dữ liệu gốc trong mã'), findsNothing);

        // Only 1 editable TextField exists on the screen: the hotel Note field.
        expect(find.byType(TextField), findsOneWidget);
        expect(find.text('Quét tiếp'), findsOneWidget);
        expect(find.text('Lưu ghi chú'), findsNothing);
        await tester.enterText(
          find.byType(TextField),
          'Phòng 302 - check-in 14h',
        );
        expect(find.text('Phòng 302 - check-in 14h'), findsOneWidget);
      },
    );

    testWidgets(
      'shows same-day duplicate notice when scanning same document a second time today',
      (tester) async {
        final record = ScanRecord(
          id: 9,
          documentType: DocumentType.passport,
          scanSource: ScanSource.passportMrz,
          documentNumber: 'P09876543',
          fullName: 'TA THI THU HOAI',
          dateOfBirth: '05/08/1996',
          gender: 'Nữ',
          nationality: 'Việt Nam',
          scannedAt: DateTime(2026, 12, 8, 21, 50),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ScanResultScreen(
              initialRecord: record,
              isEditingExisting: true,
              autoSaved: false,
              isDuplicateToday: true,
            ),
          ),
        );

        expect(find.text('Đã quét hôm nay • Không tính trùng'), findsOneWidget);
        expect(find.text('Quét tiếp'), findsOneWidget);
      },
    );
  });

  group('DatabaseService daily deduplication helpers', () {
    test('computes exact calendar day bounds and normalized identity keys', () {
      final (start, next) = DatabaseService.dayBoundsFor(
        DateTime(2026, 12, 8, 22, 25, 14),
      );
      expect(start, DateTime(2026, 12, 8, 0, 0, 0));
      expect(next, DateTime(2026, 12, 9, 0, 0, 0));

      final r1 = ScanRecord(
        documentType: DocumentType.passport,
        scanSource: ScanSource.passportMrz,
        documentNumber: ' p09876543 ',
        fullName: 'TA THI THU HOAI',
        scannedAt: DateTime(2026, 12, 8, 10, 0),
      );
      final r2 = ScanRecord(
        documentType: DocumentType.passport,
        scanSource: ScanSource.gallery,
        documentNumber: 'P09876543',
        fullName: 'TA THI THU HOAI',
        scannedAt: DateTime(2026, 12, 8, 22, 0),
      );
      expect(
        DatabaseService.normalizedIdentityKey(r1),
        DatabaseService.normalizedIdentityKey(r2),
      );

      // Existing same-day duplicates are cleaned down to 1 (keeping the one with note),
      // while next-day scan of the same passport is preserved.
      final day1NoNote = ScanRecord(
        id: 1,
        documentType: DocumentType.passport,
        scanSource: ScanSource.passportMrz,
        documentNumber: 'C7781258',
        fullName: 'TA THI THU HOAI',
        scannedAt: DateTime(2026, 12, 8, 23, 17, 10),
      );
      final day1WithNote = ScanRecord(
        id: 2,
        documentType: DocumentType.passport,
        scanSource: ScanSource.passportMrz,
        documentNumber: 'C7781258',
        fullName: 'TA THI THU HOAI',
        note: 'Phòng 201',
        scannedAt: DateTime(2026, 12, 8, 23, 17, 45),
      );
      final day2SamePassport = ScanRecord(
        id: 3,
        documentType: DocumentType.passport,
        scanSource: ScanSource.passportMrz,
        documentNumber: 'C7781258',
        fullName: 'TA THI THU HOAI',
        scannedAt: DateTime(2026, 12, 9, 10, 0, 0),
      );
      expect(
        DatabaseService.findRedundantDailyDuplicateIds([
          day1NoNote,
          day1WithNote,
          day2SamePassport,
        ]),
        [1],
      );
    });
  });

  group('HistoryDateFilter', () {
    test('resolves all / day / month / year bounds accurately', () {
      const all = HistoryDateFilter.all();
      expect(all.isFiltered, isFalse);
      expect(all.resolveBounds(), (null, null));

      const day = HistoryDateFilter.day(2026, 12, 8);
      expect(day.isFiltered, isTrue);
      expect(day.buttonLabel, '08/12/2026');
      expect(
        day.resolveBounds(),
        (DateTime(2026, 12, 8), DateTime(2026, 12, 9)),
      );

      const decMonth = HistoryDateFilter.month(2026, 12);
      expect(decMonth.buttonLabel, 'Tháng 12/2026');
      expect(
        decMonth.resolveBounds(),
        (DateTime(2026, 12, 1), DateTime(2027, 1, 1)),
      );

      const year = HistoryDateFilter.year(2026);
      expect(year.buttonLabel, 'Năm 2026');
      expect(
        year.resolveBounds(),
        (DateTime(2026, 1, 1), DateTime(2027, 1, 1)),
      );

      // Leap year check
      expect(HistoryDateFilter.daysInMonth(2024, 2), 29);
      expect(HistoryDateFilter.daysInMonth(2026, 2), 28);
    });
  });

  group('BatchScanScreen auto-save', () {
    testWidgets(
      'automatically saves decoded QR records to history and skips duplicates',
      (tester) async {
        final savedRecords = <ScanRecord>[];
        var nextId = 1;
        var notifiedCount = 0;

        final qr1 = ScanRecord(
          documentType: DocumentType.cccd,
          scanSource: ScanSource.gallery,
          documentNumber: '001090012345',
          fullName: 'Nguyễn Văn An',
          dateOfBirth: '01/02/1990',
          gender: 'Nam',
          nationality: 'Việt Nam',
          scannedAt: DateTime(2026, 12, 8, 20, 50),
        );
        final qr2 = ScanRecord(
          documentType: DocumentType.barcode,
          scanSource: ScanSource.gallery,
          documentNumber: 'https://vietsage.vn/qr-demo',
          fullName: 'QR Code',
          rawData: 'https://vietsage.vn/qr-demo',
          scannedAt: DateTime(2026, 12, 8, 20, 51),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: BatchScanScreen(
              onRecordsSaved: () => notifiedCount++,
              pickImages: () async => [
                XFile('fake_img_1.jpg'),
                XFile('fake_img_2.jpg'),
                XFile('fake_img_3.jpg'),
              ],
              analyzeFile: (path) async {
                if (path == 'fake_img_1.jpg') {
                  return ImageAnalysisResult(records: [qr1]);
                }
                if (path == 'fake_img_2.jpg') {
                  return ImageAnalysisResult(records: [qr2]);
                }
                // Duplicate of qr1 in 3rd image
                return ImageAnalysisResult(records: [qr1]);
              },
              insertRecord: (record) async {
                final inserted = record.copyWith(id: nextId++);
                savedRecords.add(inserted);
                return inserted;
              },
            ),
          ),
        );

        await tester.tap(find.text('Chọn danh sách ảnh để quét'));
        await tester.pumpAndSettle();

        // Both unique QR records are auto-saved without clicking "Lưu lịch sử".
        expect(savedRecords.length, 2);
        expect(savedRecords[0].documentNumber, '001090012345');
        expect(savedRecords[1].documentNumber, 'https://vietsage.vn/qr-demo');
        expect(notifiedCount, greaterThan(0));

        // UI reflects auto-saved status immediately.
        expect(find.text('Đã lưu (2)'), findsOneWidget);
        expect(
          find.text('Đã tự động lưu 2 kết quả vào Lịch sử!'),
          findsOneWidget,
        );
        expect(find.text('Đã lưu'), findsNWidgets(2));
        expect(find.text('Trùng (1)'), findsOneWidget);
      },
    );

    testWidgets(
      'automatically pushes unique batch guests (including same-day history duplicates) to PC and supports retry',
      (tester) async {
        final storage = <String, String>{};
        bool pcBoxOpen = false;
        int pushCalls = 0;
        List<dynamic> lastPushedItems = const [];

        final mockClient = MockClient((req) async {
          if (req.url.path == '/api/auth/scanner/account/login') {
            return http.Response.bytes(
              utf8.encode(
                jsonEncode({
                  'accessToken': 'tok_batch',
                  'refreshToken': 'vsr_batch',
                  'accessTokenExpiresAt': DateTime.now()
                      .add(const Duration(hours: 1))
                      .millisecondsSinceEpoch,
                  'email': 'letan@hotel.vn',
                  'userId': 'usr_1',
                  'hotels': [
                    {'id': 'h1', 'code': 'H1', 'name': 'Hotel 1'},
                  ],
                }),
              ),
              200,
              headers: const {
                'content-type': 'application/json; charset=utf-8',
              },
            );
          }

          if (req.url.path == '/api/mobile-intake/hotels/h1/push') {
            pushCalls++;
            final body = jsonDecode(req.body) as Map<String, dynamic>;
            lastPushedItems = (body['items'] as List<dynamic>?) ?? const [];
            if (!pcBoxOpen) {
              return http.Response.bytes(
                utf8.encode(
                  jsonEncode({
                    'transferId': 'tf_b1',
                    'delivered': false,
                    'deliveredCount': 0,
                    'reason': 'NO_ACTIVE_CHECKIN_BOX',
                    'guestCount': lastPushedItems.length,
                    'guests': [],
                  }),
                ),
                200,
                headers: const {
                  'content-type': 'application/json; charset=utf-8',
                },
              );
            }
            return http.Response.bytes(
              utf8.encode(
                jsonEncode({
                  'transferId': 'tf_b2',
                  'delivered': true,
                  'deliveredCount': 1,
                  'targetLabel': 'Phòng 302',
                  'guestCount': lastPushedItems.length,
                  'guests': [],
                }),
              ),
              200,
              headers: const {
                'content-type': 'application/json; charset=utf-8',
              },
            );
          }

          return http.Response('Not found', 404);
        });

        final api = VietSageApiService(
          baseUrl: 'https://vietsage.com',
          httpClient: mockClient,
          readStorage: (k) async => storage[k],
          writeStorage: (k, v) async => storage[k] = v,
          deleteStorage: (k) async => storage.remove(k),
        );
        await api.login(email: 'letan@hotel.vn', password: 'pw');

        final guest1 = ScanRecord(
          documentType: DocumentType.cccd,
          scanSource: ScanSource.gallery,
          documentNumber: '015080000018',
          fullName: 'Vũ Nguyên Thức',
          scannedAt: DateTime(2026, 12, 9, 19, 58),
        );
        final guest2 = ScanRecord(
          documentType: DocumentType.passport,
          scanSource: ScanSource.gallery,
          documentNumber: 'M83813344',
          fullName: 'LEE DONGKYU',
          scannedAt: DateTime(2026, 12, 9, 19, 58),
        );
        final guest3AlreadyInHistory = ScanRecord(
          documentType: DocumentType.passport,
          scanSource: ScanSource.gallery,
          documentNumber: 'C7781258',
          fullName: 'TA THI THU HOAI',
          scannedAt: DateTime(2026, 12, 9, 19, 58),
        );

        var nextId = 100;
        await tester.pumpWidget(
          MaterialApp(
            home: BatchScanScreen(
              onRecordsSaved: () {},
              apiService: api,
              pickImages: () async => [
                XFile('img1.jpg'),
                XFile('img2.jpg'),
                XFile('img3.jpg'),
                XFile('img4_dup_guest1.jpg'),
              ],
              analyzeFile: (path) async {
                if (path == 'img1.jpg') {
                  return ImageAnalysisResult(records: [guest1]);
                }
                if (path == 'img2.jpg') {
                  return ImageAnalysisResult(records: [guest2]);
                }
                if (path == 'img3.jpg') {
                  return ImageAnalysisResult(records: [guest3AlreadyInHistory]);
                }
                return ImageAnalysisResult(records: [guest1]);
              },
              insertRecordResult: (record) async {
                if (record.documentNumber == 'C7781258') {
                  return InsertScanResult(
                    record: record.copyWith(id: 50),
                    isDuplicateToday: true,
                  );
                }
                return InsertScanResult(
                  record: record.copyWith(id: nextId++),
                  isDuplicateToday: false,
                );
              },
            ),
          ),
        );

        await tester.tap(find.text('Chọn danh sách ảnh để quét'));
        await tester.pumpAndSettle();

        // Auto-pushed immediately after scan without manual tap!
        expect(pushCalls, 1);
        // Includes all 3 unique guests (even C7781258 which was duplicate in history today),
        // while deduplicating img4_dup_guest1 within the batch.
        expect(lastPushedItems.length, 3);
        expect(find.text('Máy tính chưa mở hộp Check-in'), findsOneWidget);
        expect(
          find.text('Mở phòng trên PC rồi bấm Gửi lại (3 khách).'),
          findsOneWidget,
        );

        // Open check-in box on PC and tap "Gửi lại".
        pcBoxOpen = true;
        await tester.tap(find.text('Gửi lại'));
        await tester.pumpAndSettle();

        expect(pushCalls, 2);
        expect(lastPushedItems.length, 3);
        expect(find.text('Đã đẩy 3 khách vào Phòng 302'), findsOneWidget);
      },
    );
  });

  group('VietSageApiService & LoginScreen', () {
    http.Response jsonUtf8Response(Map<String, dynamic> data, int status) {
      return http.Response.bytes(
        utf8.encode(jsonEncode(data)),
        status,
        headers: const {'content-type': 'application/json; charset=utf-8'},
      );
    }

    test('login, 401 silent refresh with Idempotency-Key, push retry, and logout', () async {
      final storage = <String, String>{};
      int pushAttempts = 0;
      String? capturedIdempotencyHeader;
      String? capturedAuthOnRetry;
      bool logoutCalled = false;

      final mockClient = MockClient((req) async {
        if (req.url.path == '/api/auth/scanner/account/login') {
          return jsonUtf8Response(
            {
              'accessToken': 'tok_initial',
              'refreshToken': 'vsr_initial',
              'accessTokenExpiresAt':
                  DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch,
              'email': 'letan@hotel.vn',
              'userId': 'usr_1',
              'sessionId': 'ses_1',
              'fullName': 'Nguyễn Thị Lan',
              'roleCode': 'HOTEL_FRONTDESK',
              'roleName': 'Lễ tân',
              'hotels': [
                {
                  'id': 'hotel_001',
                  'code': 'SGSTAR',
                  'name': 'Saigon Star Hotel',
                  'canUseScanner': true,
                },
              ],
            },
            200,
          );
        }

        if (req.url.path == '/api/mobile-intake/hotels/hotel_001/push') {
          pushAttempts++;
          if (pushAttempts == 1) {
            return jsonUtf8Response({'error': 'UNAUTHORIZED'}, 401);
          }
          capturedAuthOnRetry = req.headers['Authorization'];
          return jsonUtf8Response(
            {
              'transferId': 'tf_123',
              'delivered': true,
              'deliveredCount': 1,
              'targetLabel': 'Phòng 301',
              'targetContext': 'room:301',
              'reason': null,
              'guestCount': 1,
              'guests': [
                {
                  'displayName': 'TA THI THU HOAI',
                  'identityNumber': 'C7781258',
                  'missingBcaFields': [],
                },
              ],
            },
            200,
          );
        }

        if (req.url.path == '/api/auth/scanner/account/refresh') {
          capturedIdempotencyHeader = req.headers['Idempotency-Key'];
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          expect(body['refreshToken'], 'vsr_initial');
          expect(body['idempotencyKey'], capturedIdempotencyHeader);
          return jsonUtf8Response(
            {
              'accessToken': 'tok_refreshed',
              'refreshToken': 'vsr_rotated',
              'accessTokenExpiresAt':
                  DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch,
              'email': 'letan@hotel.vn',
            },
            200,
          );
        }

        if (req.url.path == '/api/auth/scanner/account' &&
            req.method == 'DELETE') {
          logoutCalled = true;
          return jsonUtf8Response({'success': true}, 200);
        }

        return http.Response('Not found', 404);
      });

      final api = VietSageApiService(
        baseUrl: 'https://vietsage.com',
        httpClient: mockClient,
        readStorage: (k) async => storage[k],
        writeStorage: (k, v) async => storage[k] = v,
        deleteStorage: (k) async => storage.remove(k),
      );

      final session = await api.login(
        email: 'letan@hotel.vn',
        password: 'secret',
      );
      expect(session.effectiveHotelId, 'hotel_001');
      expect(api.isLoggedIn, isTrue);

      final scan = ScanRecord(
        documentType: DocumentType.passport,
        scanSource: ScanSource.passportMrz,
        documentNumber: 'C7781258',
        fullName: 'TA THI THU HOAI',
        dateOfBirth: '05/08/1996',
        gender: 'Nữ',
        nationality: 'Việt Nam',
        scannedAt: DateTime(2026, 12, 9, 0, 15),
      );

      final pushRes = await api.pushScanRecord(scan);
      expect(pushAttempts, 2);
      expect(capturedIdempotencyHeader, isNotEmpty);
      expect(capturedAuthOnRetry, 'Bearer tok_refreshed');
      expect(pushRes.delivered, isTrue);
      expect(pushRes.targetLabel, 'Phòng 301');
      expect(api.currentSession!.refreshToken, 'vsr_rotated');

      await api.logout();
      expect(logoutCalled, isTrue);
      expect(api.isLoggedIn, isFalse);
      expect(storage, isEmpty);
    });

    testWidgets('LoginScreen signs in and updates sessionNotifier', (tester) async {
      final storage = <String, String>{};
      final mockClient = MockClient((req) async {
        return jsonUtf8Response(
          {
            'accessToken': 'tok_ui',
            'refreshToken': 'vsr_ui',
            'accessTokenExpiresAt':
                DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch,
            'email': 'owner@hotel.vn',
            'userId': 'usr_owner',
            'fullName': 'Chủ Khách Sạn',
            'roleCode': 'TENANT_OWNER',
            'roleName': 'Chủ khách sạn',
            'hotels': [
              {'id': 'h1', 'code': 'VS1', 'name': 'VietSage Hotel'},
            ],
          },
          200,
        );
      });

      final api = VietSageApiService(
        baseUrl: 'https://vietsage.com',
        httpClient: mockClient,
        readStorage: (k) async => storage[k],
        writeStorage: (k, v) async => storage[k] = v,
        deleteStorage: (k) async => storage.remove(k),
      );

      await tester.pumpWidget(
        MaterialApp(home: LoginScreen(apiService: api)),
      );

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Email tài khoản'),
        'owner@hotel.vn',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Mật khẩu'),
        '12345678',
      );
      await tester.tap(find.text('Đăng nhập'));
      await tester.pumpAndSettle();

      expect(api.isLoggedIn, isTrue);
      expect(api.currentSession!.selectedHotel?.name, 'VietSage Hotel');
    });

    testWidgets('ScanResultScreen auto-pushes to PC and renders delivered / retry states', (tester) async {
      final storage = <String, String>{};
      bool pcBoxOpen = false;

      final mockClient = MockClient((req) async {
        if (req.url.path == '/api/auth/scanner/account/login') {
          return http.Response(
            jsonEncode({
              'accessToken': 'tok_1',
              'refreshToken': 'vsr_1',
              'accessTokenExpiresAt':
                  DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch,
              'email': 'letan@hotel.vn',
              'userId': 'usr_1',
              'hotels': [
                {'id': 'h1', 'code': 'H1', 'name': 'Hotel 1'},
              ],
            }),
            200,
          );
        }
        if (req.url.path == '/api/mobile-intake/hotels/h1/push') {
          if (!pcBoxOpen) {
            return http.Response(
              jsonEncode({
                'transferId': 'tf_1',
                'delivered': false,
                'deliveredCount': 0,
                'reason': 'NO_ACTIVE_CHECKIN_BOX',
                'guestCount': 1,
                'guests': [],
              }),
              200,
            );
          }
          return jsonUtf8Response(
            {
              'transferId': 'tf_2',
              'delivered': true,
              'deliveredCount': 1,
              'targetLabel': 'Phòng 301',
              'guestCount': 1,
              'guests': [
                {'missingBcaFields': ['dateOfBirth']},
              ],
            },
            200,
          );
        }
        return http.Response('Not found', 404);
      });

      final api = VietSageApiService(
        baseUrl: 'https://vietsage.com',
        httpClient: mockClient,
        readStorage: (k) async => storage[k],
        writeStorage: (k, v) async => storage[k] = v,
        deleteStorage: (k) async => storage.remove(k),
      );
      await api.login(email: 'letan@hotel.vn', password: 'pw');

      final record = ScanRecord(
        id: 10,
        documentType: DocumentType.passport,
        scanSource: ScanSource.passportMrz,
        documentNumber: 'C7781258',
        fullName: 'TA THI THU HOAI',
        scannedAt: DateTime(2026, 12, 9, 0, 20),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ScanResultScreen(
            initialRecord: record,
            isEditingExisting: true,
            autoSaved: true,
            autoPushToPc: true,
            apiService: api,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Initially PC box is closed -> shows amber notice + "Gửi lại" button.
      expect(find.text('Máy tính chưa mở hộp Check-in'), findsOneWidget);
      expect(find.text('Gửi lại'), findsOneWidget);

      // Now receptionist opens Room 301 on PC and taps "Gửi lại".
      pcBoxOpen = true;
      await tester.tap(find.text('Gửi lại'));
      await tester.pumpAndSettle();

      expect(find.text('Đã điền vào Phòng 301'), findsOneWidget);
      expect(
        find.textContaining('Trên PC đã viền đỏ ô cần bổ sung: Ngày sinh'),
        findsOneWidget,
      );
    });
  });

  group('AppUpdateService', () {
    test('compares semantic versions accurately', () {
      expect(AppUpdateService.isNewerVersion('v1.0.3', '1.0.2'), isTrue);
      expect(AppUpdateService.isNewerVersion('v1.0.10', '1.0.2'), isTrue);
      expect(AppUpdateService.isNewerVersion('v1.1.0', '1.0.9'), isTrue);
      expect(AppUpdateService.isNewerVersion('v2.0.0', '1.9.9'), isTrue);
      expect(
        AppUpdateService.isNewerVersion(
          'v1.0.2+4',
          '1.0.2',
          currentBuildCode: 3,
        ),
        isTrue,
      );
      expect(AppUpdateService.isNewerVersion('v1.0.2', '1.0.2'), isFalse);
      expect(AppUpdateService.isNewerVersion('v1.0.1', '1.0.2'), isFalse);
    });

    test('parses GitHub latest release and detects newer APK asset', () async {
      final mockClient = MockClient((req) async {
        expect(
          req.url.toString(),
          'https://api.github.com/repos/ThanhHongA001/vietsage_scan/releases/latest',
        );
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'tag_name': 'v1.0.3',
              'name': 'VietSage Scan v1.0.3',
              'body': '- Sửa lỗi quét hộ chiếu\n- Cải thiện tốc độ',
              'html_url':
                  'https://github.com/ThanhHongA001/vietsage_scan/releases/tag/v1.0.3',
              'assets': [
                {
                  'name': 'VietSageScan-v1.0.3.apk',
                  'size': 108000000,
                  'browser_download_url':
                      'https://github.com/ThanhHongA001/vietsage_scan/releases/download/v1.0.3/VietSageScan-v1.0.3.apk',
                },
              ],
            }),
          ),
          200,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final updater = AppUpdateService(
        httpClient: mockClient,
        getVersionOverride: () async =>
            const AppVersionInfo(versionName: '1.0.2', versionCode: 3),
      );

      final result = await updater.checkForUpdate();
      expect(result.hasUpdate, isTrue);
      expect(result.latestRelease, isNotNull);
      expect(result.latestRelease!.tagName, 'v1.0.3');
      expect(result.latestRelease!.apkFileName, 'VietSageScan-v1.0.3.apk');
      expect(result.latestRelease!.notes, contains('Sửa lỗi quét hộ chiếu'));
    });
  });

  group('DocumentAnalyzer.looksLikeDocumentOrCode', () {
    test('returns true only when image contains a code, MRZ, or ID document', () {
      // No code / blank / unrelated scene -> skip saving
      expect(
        DocumentAnalyzer.looksLikeDocumentOrCode(ocrText: '', barcodeCount: 0),
        isFalse,
      );
      expect(
        DocumentAnalyzer.looksLikeDocumentOrCode(
          ocrText: 'Ban le tan khach san',
          barcodeCount: 0,
        ),
        isFalse,
      );

      // Has barcode/QR or encrypted VNeID QR -> save
      expect(
        DocumentAnalyzer.looksLikeDocumentOrCode(ocrText: '', barcodeCount: 1),
        isTrue,
      );
      expect(
        DocumentAnalyzer.looksLikeDocumentOrCode(
          ocrText: '',
          barcodeCount: 0,
          hasVneidEncryptedQr: true,
        ),
        isTrue,
      );

      // Blurry Passport / CCCD MRZ -> save
      expect(
        DocumentAnalyzer.looksLikeDocumentOrCode(
          ocrText: 'PASSPORT\nP<VNMTA<<THI<<<',
          barcodeCount: 0,
        ),
        isTrue,
      );

      // Blurry CCCD front text -> save
      expect(
        DocumentAnalyzer.looksLikeDocumentOrCode(
          ocrText: 'CĂN CƯỚC CÔNG DÂN\nHọ và tên:',
          barcodeCount: 0,
        ),
        isTrue,
      );

      // Blurry Passport with 7-digit passport number or DOB -> save
      expect(
        DocumentAnalyzer.looksLikeDocumentOrCode(
          ocrText: 'C7781258',
          barcodeCount: 0,
        ),
        isTrue,
      );
      expect(
        DocumentAnalyzer.looksLikeDocumentOrCode(
          ocrText: '05/08/1996',
          barcodeCount: 0,
        ),
        isTrue,
      );
    });
  });

  group('ScanStatus history logging & BatchScanScreen auto-clear on tab switch', () {
    test('DatabaseService deduplication preserves duplicate and failed status logs', () {
      final success1 = ScanRecord(
        id: 1,
        documentType: DocumentType.cccd,
        scanSource: ScanSource.cccdQr,
        documentNumber: '001090012345',
        fullName: 'Nguyễn Văn An',
        scanStatus: ScanStatus.success,
        scannedAt: DateTime(2026, 12, 9, 10, 0),
      );
      final duplicateLog = ScanRecord(
        id: 2,
        documentType: DocumentType.cccd,
        scanSource: ScanSource.cccdQr,
        documentNumber: '001090012345',
        fullName: 'Nguyễn Văn An',
        scanStatus: ScanStatus.duplicate,
        statusMessage: 'Đã quét trùng trong ngày',
        scannedAt: DateTime(2026, 12, 9, 10, 5),
      );
      final failedLog = ScanRecord(
        id: 3,
        documentType: DocumentType.cccd,
        scanSource: ScanSource.gallery,
        documentNumber: '',
        fullName: 'blurry.jpg',
        scanStatus: ScanStatus.failed,
        statusMessage: 'Không tìm thấy mã QR / giấy tờ',
        scannedAt: DateTime(2026, 12, 9, 10, 6),
      );

      expect(
        DatabaseService.findRedundantDailyDuplicateIds([
          success1,
          duplicateLog,
          failedLog,
        ]),
        isEmpty,
      );

      final csv = ExportService.buildCsvContent([
        success1,
        duplicateLog,
        failedLog,
      ]);
      expect(csv, contains('Trạng thái'));
      expect(csv, contains('Thành công'));
      expect(csv, contains('Trùng'));
      expect(csv, contains('Thất bại'));
      expect(csv, contains('Không tìm thấy mã QR / giấy tờ'));
    });

    testWidgets(
      'BatchScanScreen logs duplicate & failed items to history and clears when leaving tab after completion',
      (tester) async {
        final savedSuccess = <ScanRecord>[];
        final loggedStatuses = <ScanRecord>[];
        var nextId = 1;
        bool isActive = true;
        late StateSetter setHostState;

        final validGuest = ScanRecord(
          documentType: DocumentType.cccd,
          scanSource: ScanSource.gallery,
          documentNumber: '001090099999',
          fullName: 'Trần Minh Quân',
          scannedAt: DateTime(2026, 12, 9, 20, 30),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: StatefulBuilder(
              builder: (context, setState) {
                setHostState = setState;
                return BatchScanScreen(
                  isActive: isActive,
                  onRecordsSaved: () {},
                  pickImages: () async => [
                    XFile('ok.jpg'),
                    XFile('dup.jpg'),
                    XFile('bad.jpg'),
                  ],
                  analyzeFile: (path) async {
                    if (path == 'ok.jpg' || path == 'dup.jpg') {
                      return ImageAnalysisResult(records: [validGuest]);
                    }
                    return const ImageAnalysisResult(records: []);
                  },
                  insertRecord: (record) async {
                    final inserted = record.copyWith(id: nextId++);
                    savedSuccess.add(inserted);
                    return inserted;
                  },
                  insertStatusLog: (record) async {
                    loggedStatuses.add(record);
                  },
                );
              },
            ),
          ),
        );

        await tester.tap(find.text('Chọn danh sách ảnh để quét'));
        await tester.pumpAndSettle();

        expect(savedSuccess.length, 1);
        expect(loggedStatuses.length, 2);
        expect(
          loggedStatuses.where((r) => r.scanStatus == ScanStatus.duplicate).length,
          1,
        );
        expect(
          loggedStatuses.where((r) => r.scanStatus == ScanStatus.failed).length,
          1,
        );
        expect(find.text('Trần Minh Quân'), findsWidgets);

        // Switching away to another tab after flow completes auto-clears the screen.
        setHostState(() => isActive = false);
        await tester.pumpAndSettle();

        // Returning to BatchScanScreen shows a clean empty state ready for next batch.
        setHostState(() => isActive = true);
        await tester.pumpAndSettle();

        expect(find.text('Chọn danh sách ảnh để quét'), findsOneWidget);
        expect(find.text('Trần Minh Quân'), findsNothing);
      },
    );
  });
}
