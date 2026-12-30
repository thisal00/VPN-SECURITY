import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'ui/cyber_theme.dart';
import 'vpn_controller.dart';

class SecurityLogsScreen extends StatelessWidget {
  const SecurityLogsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final vpn = VpnController.instance;
    return ListenableBuilder(
      listenable: vpn,
      builder: (context, _) {
        final logs = vpn.logs;
        return Container(
          decoration: const BoxDecoration(
            color: CyberColors.surface,
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2)),
                    ),
                  ),
                  const SizedBox(height: 14),
                  CyberScreenHeader(
                    title: 'Tunnel Logs',
                    subtitle: 'Real-time WireGuard & registration events',
                    icon: CupertinoIcons.doc_text_fill,
                    actions: [
                      IconButton(
                        tooltip: 'Copy all logs',
                        onPressed: logs.isEmpty
                            ? null
                            : () {
                                final text = logs
                                    .map((e) => '[${e.time.toIso8601String().substring(11, 19)}] ${e.message}')
                                    .join('\n');
                                Clipboard.setData(ClipboardData(text: text));
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('Logs copied to clipboard')),
                                );
                              },
                        icon: const Icon(CupertinoIcons.doc_on_clipboard, color: CyberColors.cyan, size: 19),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  CyberCard(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    radius: 14,
                    borderColor: (vpn.isConnected ? CyberColors.green : CyberColors.textMuted).withValues(alpha: 0.3),
                    backgroundColor: (vpn.isConnected ? CyberColors.green : CyberColors.surfaceRaised).withValues(alpha: 0.14),
                    child: Row(
                      children: [
                        Icon(
                          vpn.isConnected ? CupertinoIcons.checkmark_shield_fill : CupertinoIcons.shield_slash,
                          color: vpn.isConnected ? CyberColors.green : CyberColors.textSecondary,
                          size: 19,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            vpn.isConnected
                                ? 'Tunnel active • Handshake verified (${vpn.config?.endpoint ?? ''})'
                                : 'Tunnel idle • Connect to inspect live handshakes',
                            style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Expanded(
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: const Color(0xFF030712),
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
                      ),
                      child: logs.isEmpty
                          ? const Center(
                              child: Text('No tunnel events recorded yet.', style: TextStyle(color: CyberColors.textMuted, fontSize: 12)),
                            )
                          : ListView.builder(
                              reverse: true,
                              itemCount: logs.length,
                              itemBuilder: (_, idx) {
                                final entry = logs[logs.length - 1 - idx];
                                final ts = entry.time.toIso8601String().substring(11, 19);
                                final col = switch (entry.level) {
                                  LogLevel.error => CyberColors.red,
                                  LogLevel.warn => CyberColors.amber,
                                  LogLevel.success => CyberColors.green,
                                  LogLevel.info => Colors.white70,
                                };
                                return Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 4),
                                  child: Text(
                                    '[$ts] ${entry.message}',
                                    style: TextStyle(color: col, fontSize: 11, fontFamily: 'monospace', height: 1.35),
                                  ),
                                );
                              },
                            ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
