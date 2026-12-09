import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../models/auth_session.dart';
import '../models/scan_record.dart';

class VietSageApiException implements Exception {
  const VietSageApiException(
    this.message, {
    this.statusCode,
    this.errorCode,
  });

  final String message;
  final int? statusCode;
  final String? errorCode;

  @override
  String toString() => message;
}

/// Stateless HTTP client for VietSage Mobile Intake & Scanner Account Auth.
///
/// Implements the contract in `MOBILE_INTAKE_API_GUIDE.md`:
/// - `POST /api/auth/scanner/account/login`
/// - `POST /api/auth/scanner/account/refresh` (rotating refresh token + `Idempotency-Key`)
/// - `GET  /api/auth/scanner/account/context`
/// - `DELETE /api/auth/scanner/account`
/// - `POST /api/mobile-intake/hotels/{hotelId}/push`
/// - `GET  /api/mobile-intake/hotels/{hotelId}/status`
class VietSageApiService {
  VietSageApiService({
    String? baseUrl,
    http.Client? httpClient,
    FlutterSecureStorage? secureStorage,
    Future<String?> Function(String key)? readStorage,
    Future<void> Function(String key, String value)? writeStorage,
    Future<void> Function(String key)? deleteStorage,
  })  : baseUrl = (baseUrl ?? defaultBaseUrl).replaceAll(RegExp(r'/+$'), ''),
        _client = httpClient ?? http.Client(),
        _secureStorage = secureStorage ?? const FlutterSecureStorage(),
        _readStorageOverride = readStorage,
        _writeStorageOverride = writeStorage,
        _deleteStorageOverride = deleteStorage;

  static const String defaultBaseUrl = 'https://vietsage.com';
  static const String _sessionStorageKey = 'vietsage_scanner_auth_session_v1';
  static const Duration _requestTimeout = Duration(seconds: 15);

  static final VietSageApiService instance = VietSageApiService();

  final String baseUrl;
  final http.Client _client;
  final FlutterSecureStorage _secureStorage;
  final Future<String?> Function(String key)? _readStorageOverride;
  final Future<void> Function(String key, String value)? _writeStorageOverride;
  final Future<void> Function(String key)? _deleteStorageOverride;

  final ValueNotifier<AuthSession?> sessionNotifier =
      ValueNotifier<AuthSession?>(null);

  AuthSession? get currentSession => sessionNotifier.value;
  bool get isLoggedIn =>
      currentSession != null && currentSession!.accessToken.isNotEmpty;

  Future<AuthSession?>? _refreshInFlight;

  Future<String?> _readStorage(String key) {
    final override = _readStorageOverride;
    if (override != null) return override(key);
    return _secureStorage.read(key: key);
  }

  Future<void> _writeStorage(String key, String value) {
    final override = _writeStorageOverride;
    if (override != null) return override(key, value);
    return _secureStorage.write(key: key, value: value);
  }

  Future<void> _deleteStorage(String key) {
    final override = _deleteStorageOverride;
    if (override != null) return override(key);
    return _secureStorage.delete(key: key);
  }

  Future<void> _saveSession(AuthSession session) async {
    sessionNotifier.value = session;
    await _writeStorage(
      _sessionStorageKey,
      jsonEncode(session.toStorageJson()),
    );
  }

  Future<void> clearLocalSession() async {
    sessionNotifier.value = null;
    try {
      await _deleteStorage(_sessionStorageKey);
    } catch (e) {
      debugPrint('VietSageApi clearLocalSession error: $e');
    }
  }

  /// Restores persisted login session from secure storage on app startup.
  Future<AuthSession?> restoreSession() async {
    try {
      final raw = await _readStorage(_sessionStorageKey);
      if (raw == null || raw.trim().isEmpty) {
        sessionNotifier.value = null;
        return null;
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        await clearLocalSession();
        return null;
      }
      final session = AuthSession.fromStorageJson(decoded);
      if (session.accessToken.isEmpty || session.refreshToken.isEmpty) {
        await clearLocalSession();
        return null;
      }
      sessionNotifier.value = session;
      return session;
    } catch (e) {
      debugPrint('VietSageApi restoreSession error: $e');
      sessionNotifier.value = null;
      return null;
    }
  }

  /// `POST /api/auth/scanner/account/login`
  Future<AuthSession> login({
    required String email,
    required String password,
  }) async {
    final uri = Uri.parse('$baseUrl/api/auth/scanner/account/login');
    final http.Response res;
    try {
      res = await _client
          .post(
            uri,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({
              'email': email.trim(),
              'password': password,
            }),
          )
          .timeout(_requestTimeout);
    } on TimeoutException {
      throw const VietSageApiException(
        'Kết nối tới máy chủ quá thời gian. Vui lòng kiểm tra mạng và thử lại.',
      );
    } on SocketException {
      throw const VietSageApiException(
        'Không có kết nối mạng. Vui lòng kiểm tra Wi-Fi / 4G và thử lại.',
      );
    } catch (e) {
      throw VietSageApiException('Không thể kết nối tới máy chủ: $e');
    }

    final body = _tryDecodeResponse(res);
    if (res.statusCode >= 400) {
      final errorCode = _extractErrorCode(body);
      final serverMessage = _extractErrorMessage(body);
      if (res.statusCode == 401) {
        throw VietSageApiException(
          serverMessage ?? 'Email hoặc mật khẩu không chính xác.',
          statusCode: 401,
          errorCode: errorCode,
        );
      }
      if (res.statusCode == 403) {
        throw VietSageApiException(
          serverMessage ??
              'Tài khoản này không có quyền quét giấy tờ check-in khách sạn.',
          statusCode: 403,
          errorCode: errorCode,
        );
      }
      if (res.statusCode == 429) {
        throw VietSageApiException(
          serverMessage ??
              'Bạn thử đăng nhập quá nhiều lần. Vui lòng đợi một chút rồi thử lại.',
          statusCode: 429,
          errorCode: errorCode,
        );
      }
      throw VietSageApiException(
        serverMessage ?? 'Đăng nhập thất bại (HTTP ${res.statusCode}).',
        statusCode: res.statusCode,
        errorCode: errorCode,
      );
    }

    final previous = currentSession;
    final session = AuthSession.fromLoginResponse(
      body,
      existingHotelId: previous?.selectedHotelId,
      scope: previous?.scope ?? 'SELF',
      deviceName: _defaultDeviceName(),
    );

    if (session.accessToken.isEmpty || session.refreshToken.isEmpty) {
      throw const VietSageApiException(
        'Phản hồi đăng nhập không hợp lệ (thiếu token).',
      );
    }

    await _saveSession(session);
    return session;
  }

  /// `POST /api/auth/scanner/account/refresh`
  /// Serialized so concurrent calls never rotate the same refresh token twice.
  Future<AuthSession?> refreshSession() {
    final existingFuture = _refreshInFlight;
    if (existingFuture != null) return existingFuture;

    final future = _performRefresh();
    _refreshInFlight = future;
    future.whenComplete(() {
      if (identical(_refreshInFlight, future)) {
        _refreshInFlight = null;
      }
    });
    return future;
  }

  Future<AuthSession?> _performRefresh() async {
    final session = currentSession;
    if (session == null || session.refreshToken.isEmpty) return null;

    final idempotencyKey = generateUuidV4();
    final uri = Uri.parse('$baseUrl/api/auth/scanner/account/refresh');

    http.Response? res;
    for (int attempt = 0; attempt < 2; attempt++) {
      try {
        res = await _client
            .post(
              uri,
              headers: {
                'Content-Type': 'application/json',
                'Idempotency-Key': idempotencyKey,
              },
              body: jsonEncode({
                'refreshToken': session.refreshToken,
                'idempotencyKey': idempotencyKey,
              }),
            )
            .timeout(_requestTimeout);
        break;
      } on SocketException {
        if (attempt == 1) return null;
      } on TimeoutException {
        if (attempt == 1) return null;
      } catch (_) {
        return null;
      }
    }

    if (res == null) return null;

    if (res.statusCode == 401 || res.statusCode == 403) {
      await clearLocalSession();
      return null;
    }

    if (res.statusCode >= 400) {
      return null;
    }

    final body = _tryDecodeResponse(res);
    final newAccess = (body['accessToken'] ?? '').toString();
    final newRefresh = (body['refreshToken'] ?? '').toString();
    final newExpiresAt = body['accessTokenExpiresAt'];
    if (newAccess.isEmpty || newRefresh.isEmpty) return null;

    final updated = session.copyWith(
      accessToken: newAccess,
      refreshToken: newRefresh,
      accessTokenExpiresAt: newExpiresAt is num
          ? newExpiresAt.toInt()
          : (int.tryParse(newExpiresAt?.toString() ?? '') ??
              session.accessTokenExpiresAt),
      email: (body['email'] ?? '').toString().isNotEmpty
          ? body['email'].toString()
          : session.email,
    );
    await _saveSession(updated);
    return updated;
  }

  /// Ensures we have a fresh access token, proactively refreshing when
  /// `now > accessTokenExpiresAt - 60_000`.
  Future<AuthSession?> _ensureFreshSession() async {
    final session = currentSession;
    if (session == null) return null;
    if (session.needsProactiveRefresh()) {
      final refreshed = await refreshSession();
      return refreshed ?? currentSession;
    }
    return session;
  }

  /// `GET /api/auth/scanner/account/context`
  Future<AuthSession?> syncContext() async {
    var session = await _ensureFreshSession();
    if (session == null) return null;

    http.Response res;
    try {
      res = await _getContextRaw(session.accessToken);
    } catch (_) {
      return currentSession;
    }

    if (res.statusCode == 401) {
      final refreshed = await refreshSession();
      if (refreshed == null) return null;
      session = refreshed;
      try {
        res = await _getContextRaw(session.accessToken);
      } catch (_) {
        return currentSession;
      }
      if (res.statusCode == 401) {
        await clearLocalSession();
        return null;
      }
    }

    if (res.statusCode >= 400) {
      return currentSession;
    }

    final body = _tryDecodeResponse(res);
    final rawHotels = (body['hotels'] as List<dynamic>?) ?? const [];
    final hotels = rawHotels
        .whereType<Map<String, dynamic>>()
        .map(HotelInfo.fromJson)
        .where((h) => h.id.isNotEmpty)
        .toList();

    String? nextHotelId = session.selectedHotelId;
    if (nextHotelId == null || !hotels.any((h) => h.id == nextHotelId)) {
      nextHotelId = hotels.isNotEmpty ? hotels.first.id : null;
    }

    final updated = session.copyWith(
      userId: (body['userId'] ?? '').toString().isNotEmpty
          ? body['userId'].toString()
          : session.userId,
      sessionId: (body['sessionId'] ?? '').toString().isNotEmpty
          ? body['sessionId'].toString()
          : session.sessionId,
      email: (body['email'] ?? '').toString().isNotEmpty
          ? body['email'].toString()
          : session.email,
      fullName: (body['fullName'] ?? '').toString().isNotEmpty
          ? body['fullName'].toString()
          : session.fullName,
      roleCode: (body['roleCode'] ?? '').toString().isNotEmpty
          ? body['roleCode'].toString()
          : session.roleCode,
      roleName: (body['roleName'] ?? '').toString().isNotEmpty
          ? body['roleName'].toString()
          : session.roleName,
      hotels: hotels.isNotEmpty ? hotels : session.hotels,
      selectedHotelId: nextHotelId,
    );
    await _saveSession(updated);
    return updated;
  }

  Future<http.Response> _getContextRaw(String accessToken) {
    return _client.get(
      Uri.parse('$baseUrl/api/auth/scanner/account/context'),
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $accessToken',
      },
    ).timeout(_requestTimeout);
  }

  /// Updates selected hotel locally and persists it.
  Future<void> selectHotel(String hotelId) async {
    final session = currentSession;
    if (session == null) return;
    if (!session.hotels.any((h) => h.id == hotelId)) return;
    await _saveSession(session.copyWith(selectedHotelId: hotelId));
  }

  /// Toggles `"SELF"` vs `"HOTEL_DESK"` scope and persists it.
  Future<void> setScope(String scope) async {
    final session = currentSession;
    if (session == null) return;
    final normalized = scope == 'HOTEL_DESK' ? 'HOTEL_DESK' : 'SELF';
    await _saveSession(session.copyWith(scope: normalized));
  }

  /// `DELETE /api/auth/scanner/account`
  /// Revokes ONLY the mobile app session (never logs out PC Chrome).
  Future<void> logout() async {
    final session = currentSession;
    if (session != null && session.accessToken.isNotEmpty) {
      try {
        await _client
            .delete(
              Uri.parse('$baseUrl/api/auth/scanner/account'),
              headers: {
                'Content-Type': 'application/json',
                'Authorization': 'Bearer ${session.accessToken}',
              },
            )
            .timeout(const Duration(seconds: 8));
      } catch (e) {
        debugPrint('VietSageApi logout network error (ignored): $e');
      }
    }
    await clearLocalSession();
  }

  /// `GET /api/mobile-intake/hotels/{hotelId}/status`
  Future<MobileIntakeStatus?> getIntakeStatus() async {
    var session = await _ensureFreshSession();
    final hotelId = session?.effectiveHotelId;
    if (session == null || hotelId == null) return null;

    Future<http.Response> call(String token) => _client.get(
          Uri.parse(
            '$baseUrl/api/mobile-intake/hotels/${Uri.encodeComponent(hotelId)}/status',
          ),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $token',
          },
        ).timeout(_requestTimeout);

    http.Response res;
    try {
      res = await call(session.accessToken);
      if (res.statusCode == 401) {
        final refreshed = await refreshSession();
        if (refreshed == null) return null;
        session = refreshed;
        res = await call(session.accessToken);
      }
    } catch (_) {
      return null;
    }

    if (res.statusCode >= 400) return null;
    final body = _tryDecodeResponse(res);
    return MobileIntakeStatus.fromJson(body);
  }

  /// Builds the permissive `guest` payload object from a local [ScanRecord].
  static Map<String, dynamic> buildGuestPayload(ScanRecord record) {
    final documentKind = switch (record.documentType) {
      DocumentType.cccd => 'cccd',
      DocumentType.passport => 'passport',
      DocumentType.barcode => 'other',
    };

    final guest = <String, dynamic>{
      'documentKind': documentKind,
      if (record.fullName.trim().isNotEmpty)
        'displayName': record.fullName.trim(),
      if (record.documentNumber.trim().isNotEmpty)
        'identityNumber': record.documentNumber.trim(),
      if (record.dateOfBirth.trim().isNotEmpty)
        'dateOfBirth': record.dateOfBirth.trim(),
      if (record.gender.trim().isNotEmpty) 'gender': record.gender.trim(),
      if (record.nationality.trim().isNotEmpty)
        'nationality': record.nationality.trim(),
      if (record.address.trim().isNotEmpty)
        'residencePlace': record.address.trim(),
      if (record.issueDate.trim().isNotEmpty)
        'identityIssueDate': record.issueDate.trim(),
      if (record.expiryDate.trim().isNotEmpty)
        'identityExpiryDate': record.expiryDate.trim(),
    };
    return guest;
  }

  static bool _shouldAttachRawQr(ScanRecord record) {
    if (record.rawData.trim().isEmpty) return false;
    if (record.rawData.length > 4096) return false;
    return record.scanSource == ScanSource.cccdQr ||
        record.scanSource == ScanSource.cccdMrz ||
        record.scanSource == ScanSource.passportMrz ||
        record.documentType == DocumentType.cccd;
  }

  /// `POST /api/mobile-intake/hotels/{hotelId}/push` for a single scanned record.
  Future<MobilePushResult> pushScanRecord(
    ScanRecord record, {
    String? transferId,
  }) async {
    final guest = buildGuestPayload(record);
    final rawQr = _shouldAttachRawQr(record) ? record.rawData.trim() : null;
    if (guest.isEmpty && (rawQr == null || rawQr.isEmpty)) {
      return const MobilePushResult(
        errorCode: 'MOBILE_INTAKE_EMPTY_PAYLOAD',
        errorMessage: 'Không có dữ liệu giấy tờ để gửi lên máy tính.',
      );
    }

    final payload = <String, dynamic>{
      'transferId': (transferId != null && transferId.isNotEmpty)
          ? transferId
          : generateUuidV4(),
      'capturedAt': record.scannedAt.toUtc().toIso8601String(),
      if (rawQr != null && rawQr.isNotEmpty) 'rawQr': rawQr,
      'guest': guest,
    };

    return _sendPushPayload(payload);
  }

  /// `POST /api/mobile-intake/hotels/{hotelId}/push` for batch records (`items[]`,
  /// chunked in groups of 20 per API limit).
  Future<MobilePushResult> pushBatchRecords(List<ScanRecord> records) async {
    final valid = records
        .where(
          (r) =>
              r.documentType != DocumentType.barcode ||
              r.documentNumber.trim().isNotEmpty,
        )
        .toList();
    if (valid.isEmpty) {
      return const MobilePushResult(
        errorCode: 'MOBILE_INTAKE_EMPTY_PAYLOAD',
        errorMessage: 'Chưa có dữ liệu hợp lệ để gửi lên máy tính.',
      );
    }

    int totalDelivered = 0;
    int totalGuests = 0;
    String? lastTargetLabel;
    String? lastTargetContext;
    String? lastReason;
    final missingBca = <String>{};
    String lastTransferId = '';

    for (int offset = 0; offset < valid.length; offset += 20) {
      final chunk = valid.sublist(
        offset,
        (offset + 20 > valid.length) ? valid.length : offset + 20,
      );
      final items = chunk.map((r) {
        final rawQr = _shouldAttachRawQr(r) ? r.rawData.trim() : null;
        return <String, dynamic>{
          if (rawQr != null && rawQr.isNotEmpty) 'rawQr': rawQr,
          'guest': buildGuestPayload(r),
        };
      }).toList();

      final res = await _sendPushPayload({
        'transferId': generateUuidV4(),
        'capturedAt': DateTime.now().toUtc().toIso8601String(),
        'items': items,
      });

      if (res.hasError || res.isAuthExpired) {
        return res;
      }

      lastTransferId = res.transferId;
      totalDelivered += res.deliveredCount;
      totalGuests += res.guestCount;
      if (res.targetLabel != null && res.targetLabel!.isNotEmpty) {
        lastTargetLabel = res.targetLabel;
      }
      if (res.targetContext != null && res.targetContext!.isNotEmpty) {
        lastTargetContext = res.targetContext;
      }
      if (res.reason != null) lastReason = res.reason;
      missingBca.addAll(res.missingBcaFields);
    }

    return MobilePushResult(
      transferId: lastTransferId,
      delivered: totalDelivered > 0,
      deliveredCount: totalDelivered,
      targetLabel: lastTargetLabel,
      targetContext: lastTargetContext,
      reason: totalDelivered > 0 ? null : lastReason,
      guestCount: totalGuests,
      missingBcaFields: missingBca.toList(),
    );
  }

  Future<MobilePushResult> _sendPushPayload(
    Map<String, dynamic> payloadBody,
  ) async {
    var session = await _ensureFreshSession();
    if (session == null) {
      return const MobilePushResult(
        errorCode: 'UNAUTHORIZED',
        errorMessage: 'Phiên đăng nhập đã hết hạn. Vui lòng đăng nhập lại.',
        isAuthExpired: true,
      );
    }

    var hotelId = session.effectiveHotelId;
    if (hotelId == null || hotelId.isEmpty) {
      session = await syncContext();
      hotelId = session?.effectiveHotelId;
      if (session == null || hotelId == null || hotelId.isEmpty) {
        return const MobilePushResult(
          errorCode: 'FORBIDDEN',
          errorMessage:
              'Tài khoản chưa được gắn khách sạn nào để đẩy dữ liệu Check-in.',
        );
      }
    }

    final bodyWithSession = <String, dynamic>{
      ...payloadBody,
      'scope': session.scope,
      'deviceName': session.deviceName,
    };

    Future<http.Response> postOnce(String token, String targetHotelId) {
      final uri = Uri.parse(
        '$baseUrl/api/mobile-intake/hotels/${Uri.encodeComponent(targetHotelId)}/push',
      );
      return _client
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $token',
            },
            body: jsonEncode(bodyWithSession),
          )
          .timeout(_requestTimeout);
    }

    http.Response res;
    try {
      res = await postOnce(session.accessToken, hotelId);
      if (res.statusCode == 401) {
        final refreshed = await refreshSession();
        if (refreshed == null) {
          return const MobilePushResult(
            errorCode: 'UNAUTHORIZED',
            errorMessage: 'Phiên đăng nhập đã hết hạn. Vui lòng đăng nhập lại.',
            isAuthExpired: true,
          );
        }
        session = refreshed;
        res = await postOnce(session.accessToken, hotelId);
        if (res.statusCode == 401) {
          await clearLocalSession();
          return const MobilePushResult(
            errorCode: 'UNAUTHORIZED',
            errorMessage: 'Phiên đăng nhập đã hết hạn. Vui lòng đăng nhập lại.',
            isAuthExpired: true,
          );
        }
      }
    } on TimeoutException {
      return const MobilePushResult(
        errorCode: 'MOBILE_INTAKE_UNAVAILABLE',
        errorMessage: 'Mất kết nối tới máy chủ (quá thời gian). Bấm Thử gửi lại.',
        isNetworkError: true,
      );
    } on SocketException {
      return const MobilePushResult(
        errorCode: 'MOBILE_INTAKE_UNAVAILABLE',
        errorMessage: 'Không có kết nối mạng. Kiểm tra Wi-Fi/4G rồi bấm Thử gửi lại.',
        isNetworkError: true,
      );
    } catch (e) {
      return MobilePushResult(
        errorCode: 'MOBILE_INTAKE_UNAVAILABLE',
        errorMessage: 'Lỗi gửi dữ liệu lên máy tính: $e',
        isNetworkError: true,
      );
    }

    final decoded = _tryDecodeResponse(res);
    if (res.statusCode >= 200 && res.statusCode < 300) {
      return MobilePushResult.fromSuccessJson(decoded);
    }

    final errorCode = _extractErrorCode(decoded);
    final serverMessage = _extractErrorMessage(decoded);

    if (res.statusCode == 403) {
      await syncContext();
      return MobilePushResult(
        errorCode: errorCode ?? 'FORBIDDEN',
        errorMessage: serverMessage ??
            'Tài khoản không có quyền gửi vào khách sạn này. Đã đồng bộ lại danh sách khách sạn.',
      );
    }

    if (res.statusCode == 422 ||
        errorCode == 'MOBILE_INTAKE_VNEID_DYNAMIC_QR') {
      return MobilePushResult(
        errorCode: errorCode ?? 'MOBILE_INTAKE_VNEID_DYNAMIC_QR',
        errorMessage: serverMessage ??
            'Hãy quét mã QR góc phải trên thẻ CCCD gắn chip (không dùng mã QR động VNeID).',
      );
    }

    if (res.statusCode == 413) {
      return const MobilePushResult(
        errorCode: 'BODY_LIMIT',
        errorMessage: 'Dữ liệu gửi vượt quá giới hạn 64 KB.',
      );
    }

    if (res.statusCode == 429) {
      final retryAfter = int.tryParse(res.headers['retry-after'] ?? '');
      return MobilePushResult(
        errorCode: errorCode ?? 'RATE_LIMITED',
        errorMessage: retryAfter != null
            ? 'Gửi quá nhanh. Vui lòng đợi ${retryAfter}s rồi bấm Gửi lại.'
            : 'Gửi quá nhanh. Vui lòng đợi vài giây rồi bấm Gửi lại.',
        retryAfterSeconds: retryAfter,
      );
    }

    if (res.statusCode == 503) {
      return MobilePushResult(
        errorCode: errorCode ?? 'MOBILE_INTAKE_UNAVAILABLE',
        errorMessage: serverMessage ??
            'Máy chủ tạm gián đoạn. Vui lòng bấm Thử gửi lại.',
        isNetworkError: true,
      );
    }

    return MobilePushResult(
      errorCode: errorCode ?? 'HTTP_${res.statusCode}',
      errorMessage:
          serverMessage ?? 'Gửi dữ liệu thất bại (HTTP ${res.statusCode}).',
    );
  }

  static Map<String, dynamic> _tryDecodeResponse(http.Response res) {
    if (res.bodyBytes.isEmpty) return const {};
    try {
      final text = utf8.decode(res.bodyBytes, allowMalformed: true);
      if (text.trim().isEmpty) return const {};
      final decoded = jsonDecode(text);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {}
    return const {};
  }

  static String? _extractErrorCode(Map<String, dynamic> body) {
    final raw = body['error'] ?? body['code'];
    if (raw is String && raw.trim().isNotEmpty) return raw.trim();
    if (raw is Map<String, dynamic> && raw['code'] != null) {
      return raw['code'].toString();
    }
    return null;
  }

  static String? _extractErrorMessage(Map<String, dynamic> body) {
    final msg = body['message'];
    if (msg is String && msg.trim().isNotEmpty) return msg.trim();
    if (msg is List && msg.isNotEmpty) return msg.first.toString();
    final err = body['error'];
    if (err is Map<String, dynamic> && err['message'] != null) {
      return err['message'].toString();
    }
    return null;
  }

  static String _defaultDeviceName() {
    if (kIsWeb) return 'VietSage Web';
    if (Platform.isAndroid) return 'Android - VietSage Scan';
    if (Platform.isIOS) return 'iPhone - VietSage Scan';
    return 'VietSage Scan Mobile';
  }

  /// Generates an RFC-4122 UUID v4 using `Random.secure()`.
  static String generateUuidV4() {
    final rnd = Random.secure();
    final bytes = List<int>.generate(16, (_) => rnd.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;

    String hex(int start, int end) => bytes
        .sublist(start, end)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();

    return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
  }
}
