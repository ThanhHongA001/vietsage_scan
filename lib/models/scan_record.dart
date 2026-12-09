import 'package:intl/intl.dart';

enum DocumentType {
  cccd('cccd', 'CCCD / Căn cước'),
  passport('passport', 'Hộ chiếu'),
  barcode('barcode', 'Mã vạch / QR');

  const DocumentType(this.code, this.label);
  final String code;
  final String label;

  static DocumentType fromCode(String? code) {
    return DocumentType.values.firstWhere(
      (e) => e.code == code,
      orElse: () => DocumentType.cccd,
    );
  }
}

enum ScanSource {
  cccdQr('cccd_qr', 'QR CCCD / VNeID'),
  cccdMrz('cccd_mrz', 'MRZ mặt sau CCCD'),
  vneidOcr('vneid_ocr', 'Quét trực tiếp ảnh VNeID / CCCD'),
  passportMrz('passport_mrz', 'MRZ Hộ chiếu'),
  barcode('barcode', 'Mã vạch / QR'),
  gallery('gallery', 'Ảnh từ thư viện');

  const ScanSource(this.code, this.label);
  final String code;
  final String label;

  static ScanSource fromCode(String? code) {
    return ScanSource.values.firstWhere(
      (e) => e.code == code,
      orElse: () => ScanSource.cccdQr,
    );
  }
}

enum ScanStatus {
  success('success', 'Thành công'),
  duplicate('duplicate', 'Trùng'),
  failed('failed', 'Thất bại');

  const ScanStatus(this.code, this.label);
  final String code;
  final String label;

  static ScanStatus fromCode(String? code) {
    return ScanStatus.values.firstWhere(
      (e) => e.code == code,
      orElse: () => ScanStatus.success,
    );
  }
}

class ScanRecord {
  const ScanRecord({
    this.id,
    required this.documentType,
    required this.scanSource,
    required this.documentNumber,
    this.oldIdNumber = '',
    required this.fullName,
    this.dateOfBirth = '',
    this.gender = '',
    this.nationality = '',
    this.issuingCountry = '',
    this.address = '',
    this.issueDate = '',
    this.expiryDate = '',
    this.note = '',
    this.rawData = '',
    this.scanStatus = ScanStatus.success,
    this.statusMessage = '',
    this.imagePath = '',
    required this.scannedAt,
  });

  final int? id;
  final DocumentType documentType;
  final ScanSource scanSource;
  final String documentNumber;
  final String oldIdNumber;
  final String fullName;
  final String dateOfBirth;
  final String gender;
  final String nationality;
  final String issuingCountry;
  final String address;
  final String issueDate;
  final String expiryDate;
  final String note;
  final String rawData;
  final ScanStatus scanStatus;
  final String statusMessage;
  final String imagePath;
  final DateTime scannedAt;

  bool get isFailed => scanStatus == ScanStatus.failed;
  bool get isDuplicateStatus => scanStatus == ScanStatus.duplicate;

  ScanRecord copyWith({
    int? id,
    DocumentType? documentType,
    ScanSource? scanSource,
    String? documentNumber,
    String? oldIdNumber,
    String? fullName,
    String? dateOfBirth,
    String? gender,
    String? nationality,
    String? issuingCountry,
    String? address,
    String? issueDate,
    String? expiryDate,
    String? note,
    String? rawData,
    ScanStatus? scanStatus,
    String? statusMessage,
    String? imagePath,
    DateTime? scannedAt,
  }) {
    return ScanRecord(
      id: id ?? this.id,
      documentType: documentType ?? this.documentType,
      scanSource: scanSource ?? this.scanSource,
      documentNumber: documentNumber ?? this.documentNumber,
      oldIdNumber: oldIdNumber ?? this.oldIdNumber,
      fullName: fullName ?? this.fullName,
      dateOfBirth: dateOfBirth ?? this.dateOfBirth,
      gender: gender ?? this.gender,
      nationality: nationality ?? this.nationality,
      issuingCountry: issuingCountry ?? this.issuingCountry,
      address: address ?? this.address,
      issueDate: issueDate ?? this.issueDate,
      expiryDate: expiryDate ?? this.expiryDate,
      note: note ?? this.note,
      rawData: rawData ?? this.rawData,
      scanStatus: scanStatus ?? this.scanStatus,
      statusMessage: statusMessage ?? this.statusMessage,
      imagePath: imagePath ?? this.imagePath,
      scannedAt: scannedAt ?? this.scannedAt,
    );
  }

  Map<String, Object?> toDbMap() {
    return {
      if (id != null) 'id': id,
      'document_type': documentType.code,
      'scan_source': scanSource.code,
      'document_number': documentNumber,
      'old_id_number': oldIdNumber,
      'full_name': fullName,
      'date_of_birth': dateOfBirth,
      'gender': gender,
      'nationality': nationality,
      'issuing_country': issuingCountry,
      'address': address,
      'issue_date': issueDate,
      'expiry_date': expiryDate,
      'note': note,
      'raw_data': rawData,
      'scan_status': scanStatus.code,
      'status_message': statusMessage,
      'image_path': imagePath,
      'scanned_at': scannedAt.toIso8601String(),
    };
  }

  factory ScanRecord.fromDbMap(Map<String, Object?> map) {
    return ScanRecord(
      id: map['id'] as int?,
      documentType: DocumentType.fromCode(map['document_type'] as String?),
      scanSource: ScanSource.fromCode(map['scan_source'] as String?),
      documentNumber: (map['document_number'] as String?) ?? '',
      oldIdNumber: (map['old_id_number'] as String?) ?? '',
      fullName: (map['full_name'] as String?) ?? '',
      dateOfBirth: (map['date_of_birth'] as String?) ?? '',
      gender: (map['gender'] as String?) ?? '',
      nationality: (map['nationality'] as String?) ?? '',
      issuingCountry: (map['issuing_country'] as String?) ?? '',
      address: (map['address'] as String?) ?? '',
      issueDate: (map['issue_date'] as String?) ?? '',
      expiryDate: (map['expiry_date'] as String?) ?? '',
      note: (map['note'] as String?) ?? '',
      rawData: (map['raw_data'] as String?) ?? '',
      scanStatus: ScanStatus.fromCode(map['scan_status'] as String?),
      statusMessage: (map['status_message'] as String?) ?? '',
      imagePath: (map['image_path'] as String?) ?? '',
      scannedAt: DateTime.tryParse((map['scanned_at'] as String?) ?? '') ??
          DateTime.now(),
    );
  }

  String toCopyableText() {
    final buffer = StringBuffer();
    buffer.writeln('Trạng thái: ${scanStatus.label}');
    if (isFailed) {
      if (fullName.isNotEmpty) buffer.writeln('Nguồn/Tệp: $fullName');
      if (statusMessage.isNotEmpty) buffer.writeln('Chi tiết lỗi: $statusMessage');
      if (imagePath.isNotEmpty) buffer.writeln('Ảnh: $imagePath');
      if (note.isNotEmpty) buffer.writeln('Ghi chú: $note');
      buffer.write(
        'Thời gian quét: ${DateFormat('dd/MM/yyyy HH:mm').format(scannedAt)}',
      );
      return buffer.toString();
    }
    buffer.writeln('Loại: ${documentType.label}');
    if (documentType == DocumentType.barcode) {
      buffer.writeln('Mã quét được: $documentNumber');
      if (fullName.isNotEmpty) buffer.writeln('Định dạng: $fullName');
      if (rawData.isNotEmpty && rawData != documentNumber) {
        buffer.writeln('Nội dung: $rawData');
      }
    } else {
      buffer.writeln(
        documentType == DocumentType.passport
            ? 'Số hộ chiếu: $documentNumber'
            : 'Số CCCD: $documentNumber',
      );
      if (oldIdNumber.isNotEmpty) {
        buffer.writeln(
          documentType == DocumentType.passport
              ? 'Số định danh/CCCD: $oldIdNumber'
              : 'Số CMND cũ: $oldIdNumber',
        );
      }
      if (fullName.isNotEmpty) buffer.writeln('Họ và tên: $fullName');
      if (dateOfBirth.isNotEmpty) buffer.writeln('Ngày sinh: $dateOfBirth');
      if (gender.isNotEmpty) buffer.writeln('Giới tính: $gender');
      if (nationality.isNotEmpty) buffer.writeln('Quốc tịch: $nationality');
      if (issueDate.isNotEmpty) buffer.writeln('Ngày cấp: $issueDate');
      if (expiryDate.isNotEmpty) buffer.writeln('Có giá trị đến: $expiryDate');
    }
    if (statusMessage.isNotEmpty) buffer.writeln('Chi tiết: $statusMessage');
    if (note.isNotEmpty) buffer.writeln('Ghi chú: $note');
    buffer.write(
      'Thời gian quét: ${DateFormat('dd/MM/yyyy HH:mm').format(scannedAt)}',
    );
    return buffer.toString();
  }
}
