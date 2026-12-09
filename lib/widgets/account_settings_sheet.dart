import 'package:flutter/material.dart';

import '../models/auth_session.dart';
import '../services/app_update_service.dart';
import '../services/vietsage_api_service.dart';
import 'update_dialog.dart';

/// Modal bottom sheet showing logged-in receptionist info, hotel selector
/// (`hotels[]`), `"Gửi cho quầy chung"` (`HOTEL_DESK` vs `SELF`) toggle,
/// live PC check-in box status check, hotel context sync, and Logout.
class AccountSettingsSheet extends StatefulWidget {
  const AccountSettingsSheet({super.key});

  static Future<void> open(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => const AccountSettingsSheet(),
    );
  }

  @override
  State<AccountSettingsSheet> createState() => _AccountSettingsSheetState();
}

class _AccountSettingsSheetState extends State<AccountSettingsSheet> {
  bool _isSyncing = false;
  bool _isCheckingStatus = false;
  bool _isCheckingUpdate = false;
  bool _isLoggingOut = false;
  MobileIntakeStatus? _status;
  String? _statusMessage;
  String? _updateMessage;
  AppVersionInfo? _appVersion;

  @override
  void initState() {
    super.initState();
    _checkPcStatus();
    _loadAppVersion();
  }

  Future<void> _loadAppVersion() async {
    final v = await AppUpdateService.instance.getCurrentVersion();
    if (mounted) setState(() => _appVersion = v);
  }

  Future<void> _checkForUpdates() async {
    if (_isCheckingUpdate) return;
    setState(() {
      _isCheckingUpdate = true;
      _updateMessage = null;
    });
    final res = await AppUpdateService.instance.checkForUpdate();
    if (!mounted) return;
    setState(() {
      _isCheckingUpdate = false;
      _appVersion = res.currentVersion;
    });
    if (res.hasUpdate && res.latestRelease != null) {
      await UpdateDialog.show(
        context,
        currentVersion: res.currentVersion,
        release: res.latestRelease!,
      );
    } else {
      setState(() {
        _updateMessage = res.errorMessage ??
            'Bạn đang dùng phiên bản mới nhất (${res.currentVersion.displayVersion}).';
      });
    }
  }

  Future<void> _checkPcStatus() async {
    if (_isCheckingStatus) return;
    setState(() {
      _isCheckingStatus = true;
      _statusMessage = null;
    });
    final result = await VietSageApiService.instance.getIntakeStatus();
    if (!mounted) return;
    setState(() {
      _isCheckingStatus = false;
      _status = result;
      if (result == null) {
        _statusMessage = 'Không kiểm tra được trạng thái PC (kiểm tra mạng).';
      }
    });
  }

  Future<void> _syncHotels() async {
    if (_isSyncing) return;
    setState(() => _isSyncing = true);
    await VietSageApiService.instance.syncContext();
    if (!mounted) return;
    setState(() => _isSyncing = false);
    await _checkPcStatus();
  }

  Future<void> _confirmLogout() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Đăng xuất khỏi ứng dụng?'),
        content: const Text(
          'Phiên đăng nhập trên điện thoại sẽ được thu hồi. Trình duyệt trên máy tính không bị ảnh hưởng.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Hủy'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Đăng xuất'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isLoggingOut = true);
    await VietSageApiService.instance.logout();
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    const brandTeal = Color(0xFF0F766E);

    return ValueListenableBuilder<AuthSession?>(
      valueListenable: VietSageApiService.instance.sessionNotifier,
      builder: (context, session, _) {
        if (session == null) {
          return const SizedBox.shrink();
        }

        final selectedHotel = session.selectedHotel;
        final activeTargets = _status?.activeTargets ?? const [];

        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Colors.grey.shade300,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ),
                const SizedBox(height: 16),

                // Account Header
                Row(
                  children: [
                    CircleAvatar(
                      radius: 22,
                      backgroundColor: brandTeal.withValues(alpha: 0.12),
                      child: const Icon(
                        Icons.person_rounded,
                        color: brandTeal,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            session.fullName.isNotEmpty
                                ? session.fullName
                                : session.email,
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF0F172A),
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            [
                              session.email,
                              if (session.roleName.isNotEmpty) session.roleName,
                            ].join(' • '),
                            style: TextStyle(
                              fontSize: 12.5,
                              color: Colors.blueGrey.shade600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Đồng bộ lại',
                      onPressed: _isSyncing ? null : _syncHotels,
                      icon: _isSyncing
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.refresh_rounded),
                    ),
                  ],
                ),

                const SizedBox(height: 16),

                // PC Check-in Box Status Card
                Container(
                  padding: const EdgeInsets.all(13),
                  decoration: BoxDecoration(
                    color: activeTargets.isNotEmpty
                        ? const Color(0xFFF0FDFA)
                        : const Color(0xFFF8FAFC),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: activeTargets.isNotEmpty
                          ? const Color(0xFF99F6E4)
                          : Colors.grey.shade200,
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        activeTargets.isNotEmpty
                            ? Icons.desktop_windows_rounded
                            : Icons.desktop_access_disabled_rounded,
                        size: 20,
                        color: activeTargets.isNotEmpty
                            ? brandTeal
                            : Colors.blueGrey.shade400,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _isCheckingStatus
                            ? Text(
                                'Đang kiểm tra Box Check-in trên PC...',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: Colors.blueGrey.shade600,
                                ),
                              )
                            : activeTargets.isNotEmpty
                                ? Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      const Text(
                                        'PC đang mở Box Check-in:',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          color: brandTeal,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        activeTargets
                                            .map((t) => t.targetLabel)
                                            .where((s) => s.isNotEmpty)
                                            .join(', '),
                                        style: const TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w700,
                                          color: Color(0xFF0F172A),
                                        ),
                                      ),
                                    ],
                                  )
                                : Text(
                                    _statusMessage ??
                                        'Máy tính hiện chưa mở hộp Check-in nào.',
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: Colors.blueGrey.shade600,
                                    ),
                                  ),
                      ),
                      TextButton(
                        onPressed: _isCheckingStatus ? null : _checkPcStatus,
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        child: const Text('Kiểm tra'),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 16),

                // Hotel Selector
                const Text(
                  'Khách sạn đang trực',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF334155),
                  ),
                ),
                const SizedBox(height: 8),
                if (session.hotels.isEmpty)
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.amber.shade50,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      'Tài khoản chưa có khách sạn nào được cấp quyền quét.',
                      style: TextStyle(
                        fontSize: 13,
                        color: Colors.amber.shade900,
                      ),
                    ),
                  )
                else if (session.hotels.length == 1)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF8FAFC),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: Colors.grey.shade200),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.apartment_rounded,
                          size: 20,
                          color: brandTeal,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            selectedHotel != null
                                ? (selectedHotel.code.isNotEmpty
                                    ? '${selectedHotel.name} (${selectedHotel.code})'
                                    : selectedHotel.name)
                                : '',
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 14,
                              color: Color(0xFF0F172A),
                            ),
                          ),
                        ),
                      ],
                    ),
                  )
                else
                  Container(
                    decoration: BoxDecoration(
                      color: const Color(0xFFF8FAFC),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: Colors.grey.shade200),
                    ),
                    child: Column(
                      children: [
                        for (int i = 0; i < session.hotels.length; i++) ...[
                          if (i > 0)
                            const Divider(height: 1, color: Color(0xFFE2E8F0)),
                          ListTile(
                            dense: true,
                            leading: Icon(
                              session.hotels[i].id == session.effectiveHotelId
                                  ? Icons.radio_button_checked_rounded
                                  : Icons.radio_button_off_rounded,
                              color: session.hotels[i].id ==
                                      session.effectiveHotelId
                                  ? brandTeal
                                  : Colors.blueGrey.shade400,
                              size: 20,
                            ),
                            title: Text(
                              session.hotels[i].name,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 14,
                              ),
                            ),
                            subtitle: session.hotels[i].code.isNotEmpty
                                ? Text(session.hotels[i].code)
                                : null,
                            onTap: () async {
                              await VietSageApiService.instance
                                  .selectHotel(session.hotels[i].id);
                              await _checkPcStatus();
                            },
                          ),
                        ],
                      ],
                    ),
                  ),

                const SizedBox(height: 14),

                // Scope toggle: SELF vs HOTEL_DESK
                Container(
                  decoration: BoxDecoration(
                    color: const Color(0xFFF8FAFC),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.grey.shade200),
                  ),
                  child: SwitchListTile(
                    value: session.isHotelDeskScope,
                    activeThumbColor: brandTeal,
                    title: const Text(
                      'Gửi cho quầy chung',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                    subtitle: Text(
                      session.isHotelDeskScope
                          ? 'Đang gửi cho mọi máy tính quầy trong cùng khách sạn (HOTEL_DESK)'
                          : 'Chỉ đổ vào Box Check-in của đúng tài khoản này (SELF)',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.blueGrey.shade600,
                      ),
                    ),
                    onChanged: (val) async {
                      await VietSageApiService.instance.setScope(
                        val ? 'HOTEL_DESK' : 'SELF',
                      );
                    },
                  ),
                ),

                const SizedBox(height: 12),

                // App Update Check tile
                Container(
                  decoration: BoxDecoration(
                    color: const Color(0xFFF8FAFC),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.grey.shade200),
                  ),
                  child: ListTile(
                    dense: true,
                    leading: const Icon(
                      Icons.system_update_rounded,
                      color: brandTeal,
                      size: 20,
                    ),
                    title: Text(
                      _appVersion != null
                          ? 'Cập nhật ứng dụng (${_appVersion!.displayVersion})'
                          : 'Cập nhật ứng dụng',
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13.5,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                    subtitle: _updateMessage != null
                        ? Text(
                            _updateMessage!,
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.blueGrey.shade600,
                            ),
                          )
                        : const Text(
                            'Kiểm tra bản APK mới trên GitHub Releases',
                            style: TextStyle(
                              fontSize: 12,
                              color: Color(0xFF64748B),
                            ),
                          ),
                    trailing: _isCheckingUpdate
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : TextButton(
                            onPressed: _checkForUpdates,
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                            ),
                            child: const Text('Kiểm tra'),
                          ),
                  ),
                ),

                const SizedBox(height: 16),

                // Logout Button
                OutlinedButton.icon(
                  onPressed: _isLoggingOut ? null : _confirmLogout,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.red.shade700,
                    side: BorderSide(color: Colors.red.shade200),
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  icon: _isLoggingOut
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.logout_rounded, size: 18),
                  label: const Text(
                    'Đăng xuất khỏi điện thoại',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
