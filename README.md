# VietSage Scan

Ứng dụng di động (Flutter — Android & iOS) quét trực tiếp **CCCD thẻ cứng**, **VNeID (QR & ảnh thẻ CCCD điện tử)** và **Hộ chiếu (VN & quốc tế)** theo kiểu **lia cam nhận ngay — không cần bấm chụp**, sử dụng Google ML Kit chạy hoàn toàn trên thiết bị (0 đồng phí API).

## Tính năng chính
- **1 màn hình lia cam tự động nhận diện (Real-time):**
  - **CCCD thẻ cứng:** Bắt mã QR mặt trước (<0.5s, đủ dấu tiếng Việt + địa chỉ) và dự phòng MRZ 3 dòng mặt sau (TD1).
  - **VNeID:** Quét trực tiếp mã QR hoặc live OCR trên ảnh thẻ Căn cước điện tử trong VNeID; tự phát hiện và nhắc người dùng nếu đưa nhầm mã QR động mã hóa ở trang chủ VNeID.
  - **Hộ chiếu (mọi quốc gia):** Quét 2 dòng MRZ chuẩn ICAO 9303 (TD3) có kiểm tra Check Digit nghiêm ngặt + tự sửa lỗi OCR phổ biến (`O`↔`0`, `I`↔`1`).
  - **Hỗ trợ thêm:** Đèn Flash, chọn ảnh từ thư viện (tiện khi khách gửi ảnh VNeID/CCCD qua Zalo).
- **Lịch sử lưu trên máy (SQLite):** Tìm kiếm theo tên, số CCCD/hộ chiếu, địa chỉ, ghi chú; lọc theo loại giấy tờ và trạng thái gửi web; xem/sửa/copy nhanh từng trường hoặc toàn bộ.
- **Xuất file báo cáo:** Xuất **Excel (`.xlsx`)** và **CSV (`.csv` chuẩn UTF-8 BOM mở Excel không lỗi tiếng Việt)**, chia sẻ ngay qua Zalo/Email/Lưu máy.
- **Sẵn sàng đồng bộ lên Web (Webhook / REST API):** Nhập URL API + Token, hỗ trợ Test kết nối, tự động gửi sau khi lưu hoặc đồng bộ hàng loạt bản ghi chưa gửi.

## File cài đặt Android (APK)
- File cài sẵn: `VietSageScan-v1.0.0.apk` (copy sang điện thoại Android và mở cài đặt trực tiếp).

## Chạy & Build lại từ mã nguồn
```bash
cd d:\code\android\vietsage_scan
flutter pub get
flutter test
flutter run
flutter build apk --release
```

## Định dạng JSON gửi lên Web (`POST`, `Content-Type: application/json`)
```json
{
  "app": "VietSage Scan",
  "local_id": 1,
  "document_type": "cccd",
  "document_type_label": "CCCD / Căn cước",
  "scan_source": "cccd_qr",
  "document_number": "001090012345",
  "old_id_number": "012345678",
  "full_name": "NGUYỄN VĂN AN",
  "date_of_birth": "01/01/1990",
  "gender": "Nam",
  "nationality": "Việt Nam",
  "issuing_country": "VNM",
  "address": "Số 10 Kim Mã, Ba Đình, Hà Nội",
  "issue_date": "15/05/2022",
  "expiry_date": "",
  "note": "Phòng 201",
  "scanned_at": "2026-12-08T00:15:00.000"
}
```
