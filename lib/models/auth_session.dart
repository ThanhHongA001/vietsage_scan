class HotelInfo {
  const HotelInfo({
    required this.id,
    required this.code,
    required this.name,
    this.canUseScanner = true,
    this.canUseCamera = false,
    this.bound = false,
    this.online = false,
  });

  final String id;
  final String code;
  final String name;
  final bool canUseScanner;
  final bool canUseCamera;
  final bool bound;
  final bool online;

  factory HotelInfo.fromJson(Map<String, dynamic> json) {
    return HotelInfo(
      id: (json['id'] ?? '').toString(),
      code: (json['code'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      canUseScanner: json['canUseScanner'] != false,
      canUseCamera: json['canUseCamera'] == true,
      bound: json['bound'] == true,
      online: json['online'] == true,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'code': code,
      'name': name,
      'canUseScanner': canUseScanner,
      'canUseCamera': canUseCamera,
      'bound': bound,
      'online': online,
    };
  }
}

class AuthSession {
  const AuthSession({
    required this.accessToken,
    required this.refreshToken,
    required this.accessTokenExpiresAt,
    required this.email,
    required this.userId,
    this.sessionId = '',
    this.fullName = '',
    this.roleCode = '',
    this.roleName = '',
    this.hotels = const [],
    this.selectedHotelId,
    this.scope = 'SELF',
    this.deviceName = 'VietSage Scan Mobile',
  });

  final String accessToken;
  final String refreshToken;
  final int accessTokenExpiresAt;
  final String email;
  final String userId;
  final String sessionId;
  final String fullName;
  final String roleCode;
  final String roleName;
  final List<HotelInfo> hotels;
  final String? selectedHotelId;
  final String scope; // 'SELF' or 'HOTEL_DESK'
  final String deviceName;

  bool get isHotelDeskScope => scope == 'HOTEL_DESK';

  String? get effectiveHotelId {
    if (selectedHotelId != null &&
        hotels.any((h) => h.id == selectedHotelId)) {
      return selectedHotelId;
    }
    return hotels.isNotEmpty ? hotels.first.id : null;
  }

  HotelInfo? get selectedHotel {
    final id = effectiveHotelId;
    if (id == null) return null;
    for (final h in hotels) {
      if (h.id == id) return h;
    }
    return null;
  }

  bool needsProactiveRefresh({DateTime? now}) {
    final currentMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
    return accessTokenExpiresAt > 0 && currentMs > accessTokenExpiresAt - 60000;
  }

  AuthSession copyWith({
    String? accessToken,
    String? refreshToken,
    int? accessTokenExpiresAt,
    String? email,
    String? userId,
    String? sessionId,
    String? fullName,
    String? roleCode,
    String? roleName,
    List<HotelInfo>? hotels,
    String? selectedHotelId,
    String? scope,
    String? deviceName,
  }) {
    return AuthSession(
      accessToken: accessToken ?? this.accessToken,
      refreshToken: refreshToken ?? this.refreshToken,
      accessTokenExpiresAt: accessTokenExpiresAt ?? this.accessTokenExpiresAt,
      email: email ?? this.email,
      userId: userId ?? this.userId,
      sessionId: sessionId ?? this.sessionId,
      fullName: fullName ?? this.fullName,
      roleCode: roleCode ?? this.roleCode,
      roleName: roleName ?? this.roleName,
      hotels: hotels ?? this.hotels,
      selectedHotelId: selectedHotelId ?? this.selectedHotelId,
      scope: scope ?? this.scope,
      deviceName: deviceName ?? this.deviceName,
    );
  }

  factory AuthSession.fromLoginResponse(
    Map<String, dynamic> json, {
    String? existingHotelId,
    String scope = 'SELF',
    String deviceName = 'VietSage Scan Mobile',
  }) {
    final rawHotels = (json['hotels'] as List<dynamic>?) ?? const [];
    final hotels = rawHotels
        .whereType<Map<String, dynamic>>()
        .map(HotelInfo.fromJson)
        .where((h) => h.id.isNotEmpty)
        .toList();

    String? resolvedHotelId = existingHotelId;
    if (resolvedHotelId == null ||
        !hotels.any((h) => h.id == resolvedHotelId)) {
      resolvedHotelId = hotels.isNotEmpty ? hotels.first.id : null;
    }

    return AuthSession(
      accessToken: (json['accessToken'] ?? '').toString(),
      refreshToken: (json['refreshToken'] ?? '').toString(),
      accessTokenExpiresAt: _parseInt(json['accessTokenExpiresAt']),
      email: (json['email'] ?? '').toString(),
      userId: (json['userId'] ?? '').toString(),
      sessionId: (json['sessionId'] ?? '').toString(),
      fullName: (json['fullName'] ?? '').toString(),
      roleCode: (json['roleCode'] ?? '').toString(),
      roleName: (json['roleName'] ?? '').toString(),
      hotels: hotels,
      selectedHotelId: resolvedHotelId,
      scope: scope == 'HOTEL_DESK' ? 'HOTEL_DESK' : 'SELF',
      deviceName: deviceName,
    );
  }

  factory AuthSession.fromStorageJson(Map<String, dynamic> json) {
    final rawHotels = (json['hotels'] as List<dynamic>?) ?? const [];
    final hotels = rawHotels
        .whereType<Map<String, dynamic>>()
        .map(HotelInfo.fromJson)
        .where((h) => h.id.isNotEmpty)
        .toList();

    return AuthSession(
      accessToken: (json['accessToken'] ?? '').toString(),
      refreshToken: (json['refreshToken'] ?? '').toString(),
      accessTokenExpiresAt: _parseInt(json['accessTokenExpiresAt']),
      email: (json['email'] ?? '').toString(),
      userId: (json['userId'] ?? '').toString(),
      sessionId: (json['sessionId'] ?? '').toString(),
      fullName: (json['fullName'] ?? '').toString(),
      roleCode: (json['roleCode'] ?? '').toString(),
      roleName: (json['roleName'] ?? '').toString(),
      hotels: hotels,
      selectedHotelId: json['selectedHotelId']?.toString(),
      scope: json['scope'] == 'HOTEL_DESK' ? 'HOTEL_DESK' : 'SELF',
      deviceName:
          (json['deviceName'] ?? 'VietSage Scan Mobile').toString().trim(),
    );
  }

  Map<String, dynamic> toStorageJson() {
    return {
      'accessToken': accessToken,
      'refreshToken': refreshToken,
      'accessTokenExpiresAt': accessTokenExpiresAt,
      'email': email,
      'userId': userId,
      'sessionId': sessionId,
      'fullName': fullName,
      'roleCode': roleCode,
      'roleName': roleName,
      'hotels': hotels.map((h) => h.toJson()).toList(),
      'selectedHotelId': effectiveHotelId,
      'scope': scope,
      'deviceName': deviceName,
    };
  }

  static int _parseInt(Object? raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    return int.tryParse(raw?.toString() ?? '') ?? 0;
  }
}

class MobilePushResult {
  const MobilePushResult({
    this.transferId = '',
    this.delivered = false,
    this.deliveredCount = 0,
    this.targetLabel,
    this.targetContext,
    this.reason,
    this.guestCount = 0,
    this.missingBcaFields = const [],
    this.errorCode,
    this.errorMessage,
    this.retryAfterSeconds,
    this.isNetworkError = false,
    this.isAuthExpired = false,
  });

  final String transferId;
  final bool delivered;
  final int deliveredCount;
  final String? targetLabel;
  final String? targetContext;
  final String? reason;
  final int guestCount;
  final List<String> missingBcaFields;
  final String? errorCode;
  final String? errorMessage;
  final int? retryAfterSeconds;
  final bool isNetworkError;
  final bool isAuthExpired;

  bool get hasError => errorMessage != null && errorMessage!.isNotEmpty;
  bool get isNoActiveCheckInBox =>
      !delivered && !hasError && reason == 'NO_ACTIVE_CHECKIN_BOX';

  factory MobilePushResult.fromSuccessJson(Map<String, dynamic> json) {
    final guestsRaw = (json['guests'] as List<dynamic>?) ?? const [];
    final missingSet = <String>{};
    for (final g in guestsRaw) {
      if (g is Map<String, dynamic>) {
        final fields = g['missingBcaFields'];
        if (fields is List) {
          for (final f in fields) {
            final s = f.toString().trim();
            if (s.isNotEmpty) missingSet.add(s);
          }
        }
      }
    }

    return MobilePushResult(
      transferId: (json['transferId'] ?? '').toString(),
      delivered: json['delivered'] == true,
      deliveredCount: (json['deliveredCount'] is num)
          ? (json['deliveredCount'] as num).toInt()
          : 0,
      targetLabel: json['targetLabel']?.toString(),
      targetContext: json['targetContext']?.toString(),
      reason: json['reason']?.toString(),
      guestCount: (json['guestCount'] is num)
          ? (json['guestCount'] as num).toInt()
          : 0,
      missingBcaFields: missingSet.toList(),
    );
  }
}

class ActiveCheckInTarget {
  const ActiveCheckInTarget({
    required this.targetLabel,
    required this.targetContext,
    required this.ownSession,
  });

  final String targetLabel;
  final String targetContext;
  final bool ownSession;

  factory ActiveCheckInTarget.fromJson(Map<String, dynamic> json) {
    return ActiveCheckInTarget(
      targetLabel: (json['targetLabel'] ?? '').toString(),
      targetContext: (json['targetContext'] ?? '').toString(),
      ownSession: json['ownSession'] == true,
    );
  }
}

class MobileIntakeStatus {
  const MobileIntakeStatus({
    required this.activeCheckInBoxes,
    required this.selfActiveCheckInBoxes,
    required this.activeTargets,
  });

  final int activeCheckInBoxes;
  final int selfActiveCheckInBoxes;
  final List<ActiveCheckInTarget> activeTargets;

  factory MobileIntakeStatus.fromJson(Map<String, dynamic> json) {
    final targetsRaw = (json['activeTargets'] as List<dynamic>?) ?? const [];
    return MobileIntakeStatus(
      activeCheckInBoxes: (json['activeCheckInBoxes'] is num)
          ? (json['activeCheckInBoxes'] as num).toInt()
          : 0,
      selfActiveCheckInBoxes: (json['selfActiveCheckInBoxes'] is num)
          ? (json['selfActiveCheckInBoxes'] as num).toInt()
          : 0,
      activeTargets: targetsRaw
          .whereType<Map<String, dynamic>>()
          .map(ActiveCheckInTarget.fromJson)
          .toList(),
    );
  }
}
