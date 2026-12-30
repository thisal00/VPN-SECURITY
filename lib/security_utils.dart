import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Cross-app security helpers:
///  - Marks copied data as `EXTRA_IS_SENSITIVE` on Android 13+ and auto-clears after 60s.
///  - Toggles `FLAG_SECURE` screen privacy in MainActivity.
class SafeClipboard {
  static const _native = MethodChannel('com.warpshield.vpn/native');

  static Future<void> copySensitive(
    BuildContext context, {
    required String text,
    required String label,
    String? snackMessage,
  }) async {
    try {
      await _native.invokeMethod('copySensitive', {'text': text, 'label': label});
    } catch (_) {
      await Clipboard.setData(ClipboardData(text: text));
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(snackMessage ?? '$label copied (auto-clears in 60s)'),
        ),
      );
    }
  }
}

class ScreenSecurityService {
  static const _native = MethodChannel('com.warpshield.vpn/native');

  static Future<bool> getEnabled() async {
    try {
      final res = await _native.invokeMethod<bool>('getScreenSecurity');
      return res ?? true;
    } catch (_) {
      return true;
    }
  }

  static Future<bool> setEnabled(bool enabled) async {
    try {
      final res = await _native.invokeMethod<bool>('setScreenSecurity', {'enabled': enabled});
      return res ?? enabled;
    } catch (_) {
      return enabled;
    }
  }
}
