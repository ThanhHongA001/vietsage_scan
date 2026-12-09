import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vietsage_scan/models/scan_record.dart';
import 'package:vietsage_scan/parsers/cccd_qr_parser.dart';
import 'package:vietsage_scan/parsers/qr_detail_parser.dart';
import 'package:vietsage_scan/screens/scan_result_screen.dart';

void main() {
  group('CccdQrParser edge-case formats', () {
    test('parses CCCD QR with UTF-8 BOM, zero-width chars, and fullwidth pipe', () {
      const qr =
          '\uFEFF001090012345｜012345678｜Nguyễn Văn An｜1990-02-01｜Nam｜Hà Nội｜15/05/2022';
      final result = CccdQrParser.parse(qr);

      expect(result.status, CccdQrStatus.success);
      expect(result.record, isNotNull);
      expect(result.record!.documentType, DocumentType.cccd);
      expect(result.record!.documentNumber, '001090012345');
      expect(result.record!.oldIdNumber, '012345678');
      expect(result.record!.fullName, 'Nguyễn Văn An');
      expect(result.record!.dateOfBirth, '01/02/1990');
      expect(result.record!.gender, 'Nam');
      expect(result.record!.issueDate, '15/05/2022');
    });

    test('parses compact 6-field and 5-field CCCD QR without old CMND column', () {
      const qr6 =
          '079204009876|Trần Thị Bình|25122004|Nữ|Phường Bến Nghé, Quận 1, TP HCM|01072024';
      final res6 = CccdQrParser.parse(qr6);
      expect(res6.status, CccdQrStatus.success);
      expect(res6.record!.documentNumber, '079204009876');
      expect(res6.record!.oldIdNumber, '');
      expect(res6.record!.fullName, 'Trần Thị Bình');
      expect(res6.record!.dateOfBirth, '25/12/2004');
      expect(res6.record!.gender, 'Nữ');
      expect(res6.record!.issueDate, '01/07/2024');

      const qr5 = '079204009876|Trần Thị Bình|25122004|Nữ|TP Hồ Chí Minh';
      final res5 = CccdQrParser.parse(qr5);
      expect(res5.status, CccdQrStatus.success);
      expect(res5.record!.fullName, 'Trần Thị Bình');
      expect(res5.record!.dateOfBirth, '25/12/2004');
      expect(res5.record!.gender, 'Nữ');
    });
  });

  group('QrDetailParser', () {
    test('splits VietQR / EMVCo banking QR into individual fields', () {
      const accBlock = '000697043601131012345678901'; // len 27
      final tag38Val = '0010A0000007270127${accBlock}0208QRIBFTTA'; // len 57
      const noteText = 'THANH TOAN P201';
      final noteBlock =
          '08${noteText.length.toString().padLeft(2, '0')}$noteText';
      final vietQr =
          '00020101021238${tag38Val.length.toString().padLeft(2, '0')}$tag38Val'
          '530370454061500005802VN'
          '62${noteBlock.length.toString().padLeft(2, '0')}$noteBlock'
          '6304ABCD';

      final detail = QrDetailParser.parse(vietQr, formatLabel: 'QR Code');
      expect(detail.isStructured, isTrue);
      expect(detail.categoryLabel, 'VietQR • Chuyển khoản');

      final byLabel = {for (final f in detail.fields) f.label: f.value};
      expect(byLabel['Ngân hàng'], 'Vietcombank (BIN 970436)');
      expect(byLabel['Số tài khoản'], '1012345678901');
      expect(byLabel['Số tiền'], '150.000 VND');
      expect(byLabel['Nội dung chuyển khoản'], 'THANH TOAN P201');
    });

    test('splits Wi-Fi, vCard, JSON, URL, multiline, and pipe QR payloads', () {
      final wifi = QrDetailParser.parse(
        'WIFI:T:WPA;S:VietSage_Guest;P:hotel2026;;',
        formatLabel: 'QR Code',
      );
      expect(wifi.isStructured, isTrue);
      expect(wifi.fields.any((f) => f.label == 'Tên mạng (SSID)' && f.value == 'VietSage_Guest'), isTrue);
      expect(wifi.fields.any((f) => f.label == 'Mật khẩu' && f.value == 'hotel2026'), isTrue);

      final vcard = QrDetailParser.parse(
        'BEGIN:VCARD\nVERSION:3.0\nFN:Nguyễn Minh Đức\nTEL:0909123456\nEMAIL:duc@hotel.vn\nEND:VCARD',
        formatLabel: 'QR Code',
      );
      expect(vcard.isStructured, isTrue);
      expect(vcard.fields.any((f) => f.label == 'Họ và tên' && f.value == 'Nguyễn Minh Đức'), isTrue);
      expect(vcard.fields.any((f) => f.label == 'Số điện thoại' && f.value == '0909123456'), isTrue);

      final jsonQr = QrDetailParser.parse(
        '{"bookingCode":"VS-9988","fullName":"Lê Văn Nam","room":"305"}',
        formatLabel: 'QR Code',
      );
      expect(jsonQr.isStructured, isTrue);
      expect(jsonQr.fields.any((f) => f.label == 'Mã' && f.value == 'VS-9988'), isTrue);
      expect(jsonQr.fields.any((f) => f.label == 'Họ và tên' && f.value == 'Lê Văn Nam'), isTrue);
      expect(jsonQr.fields.any((f) => f.label == 'Số phòng' && f.value == '305'), isTrue);

      final urlQr = QrDetailParser.parse(
        'https://vietsage.com/checkin?room=201&guest=An',
        formatLabel: 'QR Code',
      );
      expect(urlQr.isStructured, isTrue);
      expect(urlQr.fields.any((f) => f.label == 'Tên miền' && f.value == 'vietsage.com'), isTrue);
      expect(urlQr.fields.any((f) => f.label == 'Số phòng' && f.value == '201'), isTrue);

      final pipeQr = QrDetailParser.parse(
        'VS2026|Phòng 402|2 đêm',
        formatLabel: 'QR Code',
      );
      expect(pipeQr.isStructured, isTrue);
      expect(pipeQr.fields.any((f) => f.label == 'Thông tin 1' && f.value == 'VS2026'), isTrue);
      expect(pipeQr.fields.any((f) => f.label == 'Thông tin 2' && f.value == 'Phòng 402'), isTrue);
      expect(pipeQr.fields.any((f) => f.label == 'Thông tin 3' && f.value == '2 đêm'), isTrue);

      final plainBarcode = QrDetailParser.parse(
        '8934563123456',
        formatLabel: 'Mã vạch EAN-13',
      );
      expect(plainBarcode.isStructured, isFalse);
      expect(plainBarcode.fields.first.label, 'Giá trị mã vạch / QR');
    });
  });

  group('ScanResultScreen QR detail splitting', () {
    testWidgets(
      'recovers previously misclassified CCCD QR saved as barcode and splits into standard CCCD rows',
      (tester) async {
        const rawCccd =
            '\uFEFF079204009876|Trần Thị Bình|25122004|Nữ|Quận 1, TP HCM|01072024';
        final legacyRecord = ScanRecord(
          id: 42,
          documentType: DocumentType.barcode,
          scanSource: ScanSource.barcode,
          documentNumber: rawCccd,
          fullName: 'QR Code',
          rawData: rawCccd,
          scannedAt: DateTime(2026, 12, 9, 20, 40),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ScanResultScreen(
              initialRecord: legacyRecord,
              isEditingExisting: true,
            ),
          ),
        );

        expect(find.text('Thông tin giấy tờ'), findsOneWidget);
        expect(find.text('Giá trị mã vạch / QR'), findsNothing);
        expect(find.text('Số CCCD / Định danh'), findsOneWidget);
        expect(find.text('079204009876'), findsOneWidget);
        expect(find.text('Họ và tên'), findsOneWidget);
        expect(find.text('Trần Thị Bình'), findsOneWidget);
        expect(find.text('Ngày sinh'), findsOneWidget);
        expect(find.text('25/12/2004'), findsOneWidget);
        expect(find.text('Giới tính'), findsOneWidget);
        expect(find.text('Nữ'), findsOneWidget);
      },
    );

    testWidgets(
      'splits structured generic QR (VietQR) into separate rows instead of 1 lumped block',
      (tester) async {
        const accBlock = '000697043601131012345678901';
        final tag38Val = '0010A0000007270127${accBlock}0208QRIBFTTA';
        const noteText = 'THANH TOAN P201';
        final noteBlock =
            '08${noteText.length.toString().padLeft(2, '0')}$noteText';
        final vietQr =
            '00020101021238${tag38Val.length.toString().padLeft(2, '0')}$tag38Val'
            '530370454061500005802VN'
            '62${noteBlock.length.toString().padLeft(2, '0')}$noteBlock'
            '6304ABCD';

        final qrRecord = ScanRecord(
          id: 43,
          documentType: DocumentType.barcode,
          scanSource: ScanSource.barcode,
          documentNumber: vietQr,
          fullName: 'QR Code',
          rawData: vietQr,
          scannedAt: DateTime(2026, 12, 9, 20, 42),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ScanResultScreen(
              initialRecord: qrRecord,
              isEditingExisting: true,
            ),
          ),
        );

        expect(find.text('Giá trị mã vạch / QR'), findsNothing);
        expect(find.text('Ngân hàng'), findsOneWidget);
        expect(find.text('Vietcombank (BIN 970436)'), findsOneWidget);
        expect(find.text('Số tài khoản'), findsOneWidget);
        expect(find.text('1012345678901'), findsOneWidget);
        expect(find.text('Số tiền'), findsOneWidget);
        expect(find.text('150.000 VND'), findsOneWidget);
        expect(find.text('Nội dung chuyển khoản'), findsOneWidget);
        expect(find.text('THANH TOAN P201'), findsOneWidget);
      },
    );
  });
}
