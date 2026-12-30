import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'cellular_tracker_screen.dart';
import 'ui/cyber_theme.dart';
import 'wifi_scanner_screen.dart';

class NetworkScannerScreen extends StatelessWidget {
  final VoidCallback onAutoShield;
  final bool isVpnConnected;

  const NetworkScannerScreen({
    super.key,
    required this.onAutoShield,
    required this.isVpnConnected,
  });

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          bottom: false,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: CyberColors.surface.withValues(alpha: 0.75),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
                  ),
                  child: TabBar(
                    indicator: BoxDecoration(
                      color: CyberColors.cyan.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: CyberColors.cyan.withValues(alpha: 0.45)),
                    ),
                    indicatorSize: TabBarIndicatorSize.tab,
                    dividerColor: Colors.transparent,
                    labelColor: Colors.white,
                    unselectedLabelColor: CyberColors.textSecondary,
                    labelStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                    tabs: const [
                      Tab(
                        height: 36,
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(CupertinoIcons.wifi, size: 15),
                            SizedBox(width: 6),
                            Text('Wi-Fi Radar'),
                          ],
                        ),
                      ),
                      Tab(
                        height: 36,
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(CupertinoIcons.antenna_radiowaves_left_right, size: 15),
                            SizedBox(width: 6),
                            Text('Cell Towers'),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: TabBarView(
                  physics: const NeverScrollableScrollPhysics(),
                  children: [
                    WifiScannerScreen(
                      onAutoShield: onAutoShield,
                      isVpnConnected: isVpnConnected,
                    ),
                    const CellularTrackerScreen(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
