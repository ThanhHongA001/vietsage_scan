import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'models/auth_session.dart';
import 'screens/home_shell.dart';
import 'screens/login_screen.dart';
import 'services/app_update_service.dart';
import 'services/vietsage_api_service.dart';
import 'widgets/update_dialog.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
  ]);
  runApp(const VietSageScanApp());
}

class VietSageScanApp extends StatelessWidget {
  const VietSageScanApp({super.key});

  @override
  Widget build(BuildContext context) {
    const brandTeal = Color(0xFF0F766E);

    return MaterialApp(
      title: 'VietSage Scan',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: brandTeal,
          primary: brandTeal,
        ),
        appBarTheme: const AppBarTheme(
          centerTitle: false,
          backgroundColor: Colors.white,
          foregroundColor: Color(0xFF0F172A),
          elevation: 0,
          scrolledUnderElevation: 1,
        ),
      ),
      home: const _AuthGate(),
    );
  }
}

/// Outer authentication gate: restores persisted session from secure storage,
/// requires login before entering [HomeShell], and automatically returns to
/// [LoginScreen] if the user logs out or their session expires.
class _AuthGate extends StatefulWidget {
  const _AuthGate();

  @override
  State<_AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<_AuthGate> {
  bool _isBootstrapping = true;

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    final session = await VietSageApiService.instance.restoreSession();
    if (mounted) {
      setState(() => _isBootstrapping = false);
    }
    if (session != null) {
      // Silently refresh hotel list & permissions in the background.
      VietSageApiService.instance.syncContext();
    }
    // Check GitHub Releases silently in background after first frame.
    Future<void>.delayed(const Duration(milliseconds: 1200), () async {
      if (!mounted) return;
      final res = await AppUpdateService.instance.checkForUpdate(
        isAutoCheck: true,
      );
      if (mounted && res.hasUpdate && res.latestRelease != null) {
        UpdateDialog.show(
          context,
          currentVersion: res.currentVersion,
          release: res.latestRelease!,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_isBootstrapping) {
      return const Scaffold(
        backgroundColor: Color(0xFFF8FAFC),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(color: Color(0xFF0F766E)),
              SizedBox(height: 14),
              Text(
                'Đang kiểm tra phiên đăng nhập...',
                style: TextStyle(color: Color(0xFF475569)),
              ),
            ],
          ),
        ),
      );
    }

    return ValueListenableBuilder<AuthSession?>(
      valueListenable: VietSageApiService.instance.sessionNotifier,
      builder: (context, session, _) {
        if (session == null || session.accessToken.isEmpty) {
          return const LoginScreen();
        }
        return const HomeShell();
      },
    );
  }
}
