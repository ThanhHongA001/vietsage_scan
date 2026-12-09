import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class AppVersionInfo {
  const AppVersionInfo({
    required this.versionName,
    required this.versionCode,
  });

  final String versionName;
  final int versionCode;

  String get displayVersion => 'v$versionName';
}

class GitHubReleaseInfo {
  const GitHubReleaseInfo({
    required this.tagName,
    required this.version,
    required this.releaseName,
    required this.notes,
    required this.apkDownloadUrl,
    required this.apkFileName,
    required this.apkSizeBytes,
    required this.htmlUrl,
  });

  final String tagName;
  final String version;
  final String releaseName;
  final String notes;
  final String apkDownloadUrl;
  final String apkFileName;
  final int apkSizeBytes;
  final String htmlUrl;

  static GitHubReleaseInfo? fromGitHubJson(Map<String, dynamic> json) {
    final tagName = (json['tag_name'] ?? '').toString().trim();
    if (tagName.isEmpty) return null;

    final assets = (json['assets'] as List<dynamic>?) ?? const [];
    Map<String, dynamic>? apkAsset;
    for (final raw in assets) {
      if (raw is! Map<String, dynamic>) continue;
      final name = (raw['name'] ?? '').toString().toLowerCase();
      final url = (raw['browser_download_url'] ?? '').toString().trim();
      if (name.endsWith('.apk') && url.isNotEmpty) {
        apkAsset = raw;
        break;
      }
    }
    if (apkAsset == null) return null;

    final normalizedVersion = tagName.replaceFirst(RegExp(r'^[vV]'), '');
    final sizeRaw = apkAsset['size'];
    return GitHubReleaseInfo(
      tagName: tagName,
      version: normalizedVersion,
      releaseName: (json['name'] ?? tagName).toString().trim(),
      notes: (json['body'] ?? '').toString().trim(),
      apkDownloadUrl: (apkAsset['browser_download_url'] ?? '').toString().trim(),
      apkFileName: (apkAsset['name'] ?? 'VietSageScan.apk').toString().trim(),
      apkSizeBytes: sizeRaw is num ? sizeRaw.toInt() : 0,
      htmlUrl: (json['html_url'] ?? '').toString().trim(),
    );
  }
}

class UpdateCheckResult {
  const UpdateCheckResult({
    required this.currentVersion,
    this.latestRelease,
    this.hasUpdate = false,
    this.errorMessage,
  });

  final AppVersionInfo currentVersion;
  final GitHubReleaseInfo? latestRelease;
  final bool hasUpdate;
  final String? errorMessage;
}

enum ApkInstallLaunchStatus {
  started,
  needsPermission,
  unsupported,
  failed,
}

/// Checks GitHub Releases (`ThanhHongA001/vietsage_scan`) for newer Android APK
/// versions, streams the `.apk` download with live progress, and invokes the
/// native Android package installer via MethodChannel + FileProvider.
class AppUpdateService {
  AppUpdateService({
    this.repoOwner = defaultRepoOwner,
    this.repoName = defaultRepoName,
    http.Client? httpClient,
    Future<AppVersionInfo> Function()? getVersionOverride,
  })  : _client = httpClient ?? http.Client(),
        _versionLoader = getVersionOverride;

  static const String defaultRepoOwner = 'ThanhHongA001';
  static const String defaultRepoName = 'vietsage_scan';
  static const MethodChannel _channel =
      MethodChannel('com.vietsage.vietsage_scan/updater');

  static final AppUpdateService instance = AppUpdateService();

  final String repoOwner;
  final String repoName;
  final http.Client _client;
  final Future<AppVersionInfo> Function()? _versionLoader;

  AppVersionInfo? _cachedVersion;
  bool _hasAutoCheckedThisRun = false;

  Uri get latestReleaseApiUri => Uri.parse(
        'https://api.github.com/repos/$repoOwner/$repoName/releases/latest',
      );

  /// Reads installed app versionName & versionCode from native Android PackageManager.
  Future<AppVersionInfo> getCurrentVersion() async {
    if (_cachedVersion != null) return _cachedVersion!;
    if (_versionLoader != null) {
      _cachedVersion = await _versionLoader();
      return _cachedVersion!;
    }
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'getAppVersion',
      );
      if (raw != null) {
        final name = (raw['versionName'] ?? '1.0.2').toString().trim();
        final code = raw['versionCode'] is num
            ? (raw['versionCode'] as num).toInt()
            : 1;
        _cachedVersion = AppVersionInfo(versionName: name, versionCode: code);
        return _cachedVersion!;
      }
    } catch (e) {
      debugPrint('AppUpdateService getCurrentVersion error: $e');
    }
    _cachedVersion = const AppVersionInfo(versionName: '1.0.2', versionCode: 3);
    return _cachedVersion!;
  }

  /// Compares two semantic version strings (supporting optional leading `v`
  /// and optional `+buildNumber`, e.g. `v1.0.3` vs `1.0.2` or `v1.0.2+4` vs `1.0.2+3`).
  static bool isNewerVersion(
    String latestVersion,
    String currentVersion, {
    int? currentBuildCode,
  }) {
    final latestParsed = _parseSemVer(latestVersion);
    final currentParsed = _parseSemVer(
      currentVersion,
      fallbackBuild: currentBuildCode,
    );
    if (latestParsed == null || currentParsed == null) return false;

    for (int i = 0; i < 3; i++) {
      if (latestParsed.parts[i] != currentParsed.parts[i]) {
        return latestParsed.parts[i] > currentParsed.parts[i];
      }
    }
    if (latestParsed.build != null && currentParsed.build != null) {
      return latestParsed.build! > currentParsed.build!;
    }
    return false;
  }

  static ({List<int> parts, int? build})? _parseSemVer(
    String raw, {
    int? fallbackBuild,
  }) {
    final cleaned = raw.trim().replaceFirst(RegExp(r'^[vV]'), '');
    if (cleaned.isEmpty) return null;

    final plusSplit = cleaned.split('+');
    final core = plusSplit[0].split('-')[0];
    final segments = core.split('.');
    final nums = <int>[0, 0, 0];
    for (int i = 0; i < segments.length && i < 3; i++) {
      final parsed = int.tryParse(segments[i]);
      if (parsed == null) return null;
      nums[i] = parsed;
    }

    int? build = fallbackBuild;
    if (plusSplit.length > 1) {
      build = int.tryParse(plusSplit[1]) ?? build;
    }
    return (parts: nums, build: build);
  }

  /// Checks GitHub Releases for a newer APK version.
  Future<UpdateCheckResult> checkForUpdate({bool isAutoCheck = false}) async {
    final current = await getCurrentVersion();
    if (isAutoCheck) {
      if (_hasAutoCheckedThisRun) {
        return UpdateCheckResult(currentVersion: current);
      }
      _hasAutoCheckedThisRun = true;
    }

    http.Response res;
    try {
      res = await _client.get(
        latestReleaseApiUri,
        headers: const {
          'Accept': 'application/vnd.github+json',
          'User-Agent': 'VietSageScan-Android',
        },
      ).timeout(const Duration(seconds: 12));
    } on TimeoutException {
      return UpdateCheckResult(
        currentVersion: current,
        errorMessage: 'Kiểm tra cập nhật quá thời gian. Vui lòng thử lại.',
      );
    } on SocketException {
      return UpdateCheckResult(
        currentVersion: current,
        errorMessage: 'Không có kết nối mạng để kiểm tra cập nhật.',
      );
    } catch (e) {
      return UpdateCheckResult(
        currentVersion: current,
        errorMessage: 'Không thể kiểm tra cập nhật: $e',
      );
    }

    if (res.statusCode == 404) {
      return UpdateCheckResult(currentVersion: current, hasUpdate: false);
    }
    if (res.statusCode >= 400) {
      return UpdateCheckResult(
        currentVersion: current,
        errorMessage: 'Lỗi máy chủ GitHub (HTTP ${res.statusCode}).',
      );
    }

    try {
      final body = jsonDecode(utf8.decode(res.bodyBytes, allowMalformed: true));
      if (body is! Map<String, dynamic>) {
        return UpdateCheckResult(currentVersion: current);
      }
      final release = GitHubReleaseInfo.fromGitHubJson(body);
      if (release == null) {
        return UpdateCheckResult(currentVersion: current, hasUpdate: false);
      }
      final hasNew = isNewerVersion(
        release.version,
        current.versionName,
        currentBuildCode: current.versionCode,
      );
      return UpdateCheckResult(
        currentVersion: current,
        latestRelease: release,
        hasUpdate: hasNew,
      );
    } catch (e) {
      return UpdateCheckResult(
        currentVersion: current,
        errorMessage: 'Không đọc được thông tin bản phát hành: $e',
      );
    }
  }

  /// Downloads the APK asset to cache storage with streaming progress callbacks.
  Future<File> downloadApk(
    GitHubReleaseInfo release, {
    void Function(int receivedBytes, int totalBytes)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final request = http.Request('GET', Uri.parse(release.apkDownloadUrl))
      ..headers['User-Agent'] = 'VietSageScan-Android';

    final response = await _client.send(request).timeout(
          const Duration(seconds: 30),
        );

    if (response.statusCode >= 400) {
      throw Exception('Tải file APK thất bại (HTTP ${response.statusCode}).');
    }

    final totalBytes = response.contentLength ?? release.apkSizeBytes;
    final dir = await getTemporaryDirectory();
    final safeName =
        'vietsage_scan_${release.version.replaceAll(RegExp(r'[^0-9A-Za-z._-]'), '_')}.apk';
    final file = File(p.join(dir.path, safeName));
    final sink = file.openWrite();

    int received = 0;
    try {
      await for (final chunk in response.stream) {
        if (isCancelled?.call() == true) {
          throw Exception('Đã hủy tải bản cập nhật.');
        }
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, totalBytes);
      }
      await sink.flush();
      await sink.close();
    } catch (e) {
      await sink.close();
      if (await file.exists()) {
        await file.delete();
      }
      rethrow;
    }

    // Verify APK ZIP magic bytes ('PK') so a corrupt HTML/error page is never installed.
    final header = await file.openRead(0, 2).fold<List<int>>(
          <int>[],
          (acc, bytes) => acc..addAll(bytes),
        );
    if (header.length < 2 || header[0] != 0x50 || header[1] != 0x4B) {
      if (await file.exists()) await file.delete();
      throw Exception('File APK tải về không hợp lệ. Vui lòng thử lại.');
    }

    return file;
  }

  /// Launches the native Android package installer for [apkFilePath].
  Future<ApkInstallLaunchStatus> installApk(String apkFilePath) async {
    if (kIsWeb || !Platform.isAndroid) {
      return ApkInstallLaunchStatus.unsupported;
    }
    try {
      final res = await _channel.invokeMethod<String>(
        'installApk',
        {'path': apkFilePath},
      );
      if (res == 'STARTED') return ApkInstallLaunchStatus.started;
      if (res == 'NEEDS_PERMISSION') {
        return ApkInstallLaunchStatus.needsPermission;
      }
      return ApkInstallLaunchStatus.failed;
    } catch (e) {
      debugPrint('AppUpdateService installApk error: $e');
      return ApkInstallLaunchStatus.failed;
    }
  }
}
