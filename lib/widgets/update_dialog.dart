import 'dart:io';

import 'package:flutter/material.dart';

import '../services/app_update_service.dart';

/// Interactive OTA Update dialog that displays GitHub Release notes, downloads
/// the signed `.apk` with live progress, and triggers Android's native installer.
class UpdateDialog extends StatefulWidget {
  const UpdateDialog({
    super.key,
    required this.currentVersion,
    required this.release,
  });

  final AppVersionInfo currentVersion;
  final GitHubReleaseInfo release;

  static Future<void> show(
    BuildContext context, {
    required AppVersionInfo currentVersion,
    required GitHubReleaseInfo release,
  }) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => UpdateDialog(
        currentVersion: currentVersion,
        release: release,
      ),
    );
  }

  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  bool _isDownloading = false;
  bool _cancelled = false;
  bool _needsInstallPermission = false;
  int _receivedBytes = 0;
  int _totalBytes = 0;
  File? _downloadedFile;
  String? _errorMessage;

  Future<void> _startDownloadAndInstall() async {
    if (_isDownloading) return;
    setState(() {
      _isDownloading = true;
      _cancelled = false;
      _needsInstallPermission = false;
      _errorMessage = null;
      _receivedBytes = 0;
      _totalBytes = widget.release.apkSizeBytes;
    });

    try {
      final file = await AppUpdateService.instance.downloadApk(
        widget.release,
        onProgress: (received, total) {
          if (!mounted) return;
          setState(() {
            _receivedBytes = received;
            if (total > 0) _totalBytes = total;
          });
        },
        isCancelled: () => _cancelled,
      );

      if (!mounted) return;
      setState(() {
        _isDownloading = false;
        _downloadedFile = file;
      });
      await _triggerInstall(file);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isDownloading = false;
        _errorMessage = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _triggerInstall(File file) async {
    final status = await AppUpdateService.instance.installApk(file.path);
    if (!mounted) return;
    if (status == ApkInstallLaunchStatus.needsPermission) {
      setState(() {
        _needsInstallPermission = true;
      });
    } else if (status == ApkInstallLaunchStatus.failed) {
      setState(() {
        _errorMessage =
            'Không thể mở trình cài đặt Android. Vui lòng thử bấm Cài đặt lại.';
      });
    }
  }

  String _formatMb(int bytes) {
    if (bytes <= 0) return '0 MB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    const brandTeal = Color(0xFF0F766E);
    final progress = (_totalBytes > 0)
        ? (_receivedBytes / _totalBytes).clamp(0.0, 1.0)
        : null;
    final pct = progress != null ? (progress * 100).round() : 0;

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: brandTeal.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(
              Icons.system_update_rounded,
              color: brandTeal,
              size: 22,
            ),
          ),
          const SizedBox(width: 10),
          const Expanded(
            child: Text(
              'Có bản cập nhật mới',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF1F5F9),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    widget.currentVersion.displayVersion,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF475569),
                    ),
                  ),
                ),
                const Icon(
                  Icons.arrow_forward_rounded,
                  size: 16,
                  color: Color(0xFF64748B),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: const Color(0xFFCCFBF1),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    widget.release.tagName,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: brandTeal,
                    ),
                  ),
                ),
                if (widget.release.apkSizeBytes > 0)
                  Text(
                    '(${_formatMb(widget.release.apkSizeBytes)})',
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.blueGrey.shade500,
                    ),
                  ),
              ],
            ),
            if (widget.release.notes.isNotEmpty) ...[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.grey.shade200),
                ),
                child: Text(
                  widget.release.notes,
                  style: const TextStyle(
                    fontSize: 13,
                    height: 1.4,
                    color: Color(0xFF334155),
                  ),
                ),
              ),
            ],
            if (_isDownloading) ...[
              const SizedBox(height: 16),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 8,
                  backgroundColor: const Color(0xFFCCFBF1),
                  color: brandTeal,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _totalBytes > 0
                    ? 'Đang tải: $pct% (${_formatMb(_receivedBytes)} / ${_formatMb(_totalBytes)})'
                    : 'Đang tải bản cập nhật (${_formatMb(_receivedBytes)})...',
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: brandTeal,
                ),
              ),
            ],
            if (_needsInstallPermission) ...[
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.amber.shade50,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.amber.shade200),
                ),
                child: Text(
                  'Hãy bật "Cho phép từ nguồn này" trong cài đặt vừa mở, sau đó quay lại bấm "Cài đặt ngay".',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: Colors.amber.shade900,
                    height: 1.35,
                  ),
                ),
              ),
            ],
            if (_errorMessage != null) ...[
              const SizedBox(height: 12),
              Text(
                _errorMessage!,
                style: TextStyle(
                  fontSize: 12.5,
                  color: Colors.red.shade700,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        if (_isDownloading)
          TextButton(
            onPressed: () {
              setState(() => _cancelled = true);
              Navigator.of(context).pop();
            },
            child: const Text('Hủy tải'),
          )
        else ...[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Để sau'),
          ),
          if (_downloadedFile != null)
            FilledButton.icon(
              onPressed: () => _triggerInstall(_downloadedFile!),
              icon: const Icon(Icons.install_mobile_rounded, size: 18),
              label: const Text('Cài đặt ngay'),
            )
          else
            FilledButton.icon(
              onPressed: _startDownloadAndInstall,
              icon: const Icon(Icons.download_rounded, size: 18),
              label: const Text('Cập nhật ngay'),
            ),
        ],
      ],
    );
  }
}
