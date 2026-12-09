import 'package:flutter/material.dart';

import 'batch_scan_screen.dart';
import 'history_screen.dart';
import 'scanner_screen.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _selectedIndex = 0;
  int _historyRefreshTick = 0;
  int _totalCount = 0;

  void _notifyHistoryChanged() {
    setState(() {
      _historyRefreshTick++;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _selectedIndex,
        children: [
          ScannerScreen(
            isActive: _selectedIndex == 0,
            onRecordSaved: _notifyHistoryChanged,
          ),
          HistoryScreen(
            refreshTick: _historyRefreshTick,
            onCountChanged: (count) {
              if (count != _totalCount && mounted) {
                setState(() => _totalCount = count);
              }
            },
          ),
          BatchScanScreen(
            isActive: _selectedIndex == 2,
            onRecordsSaved: _notifyHistoryChanged,
          ),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _selectedIndex,
        onDestinationSelected: (index) {
          setState(() => _selectedIndex = index);
          if (index == 1) _notifyHistoryChanged();
        },
        destinations: [
          const NavigationDestination(
            icon: Icon(Icons.qr_code_scanner_outlined),
            selectedIcon: Icon(Icons.qr_code_scanner_rounded),
            label: 'Quét ngay',
          ),
          NavigationDestination(
            icon: Badge(
              isLabelVisible: _totalCount > 0,
              label: Text('$_totalCount'),
              child: const Icon(Icons.history_outlined),
            ),
            selectedIcon: Badge(
              isLabelVisible: _totalCount > 0,
              label: Text('$_totalCount'),
              child: const Icon(Icons.history_rounded),
            ),
            label: 'Lịch sử',
          ),
          const NavigationDestination(
            icon: Icon(Icons.burst_mode_outlined),
            selectedIcon: Icon(Icons.burst_mode_rounded),
            label: 'Quét loạt ảnh',
          ),
        ],
      ),
    );
  }
}
