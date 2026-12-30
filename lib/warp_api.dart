import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

/// Result of a WARP registration attempt.
class WarpRegistration {
  final Map<String, String>? keys;
  final String? error;
  const WarpRegistration.ok(this.keys) : error = null;
  const WarpRegistration.fail(this.error) : keys = null;
  bool get isOk => keys != null;
}

/// Cloudflare WARP consumer registration.
///
/// Generates a real Curve25519 key pair natively via AmneziaWG and registers
/// only the *public* key with Cloudflare.
class WarpApi {
  static const _channel = MethodChannel('billion.group.wireguard_flutter/wgcontrol');
  static const String _regUrl = 'https://api.cloudflareclient.com/v0a2158/reg';

  static Future<Map<String, String>> _generateKeyPair() async {
    final res = await _channel.invokeMapMethod<String, String>('generateKeyPair');
    if (res == null || (res['private_key'] ?? '').isEmpty || (res['public_key'] ?? '').isEmpty) {
      throw Exception('Native key generation failed');
    }
    return res;
  }

  static Future<WarpRegistration> registerDevice() async {
    final Map<String, String> keyPair;
    try {
      keyPair = await _generateKeyPair();
    } catch (e) {
      return WarpRegistration.fail('Key generation failed: $e');
    }

    String lastError = 'Unknown error';
    for (int attempt = 0; attempt < 4; attempt++) {
      try {
        final response = await http
            .post(
              Uri.parse(_regUrl),
              headers: const {
                'Content-Type': 'application/json; charset=UTF-8',
                'User-Agent': 'okhttp/3.12.1',
                'CF-Client-Version': 'a-6.30-3596',
              },
              body: jsonEncode({
                'key': keyPair['public_key'],
                'install_id': '',
                'fcm_token': '',
                'tos': DateTime.now().toUtc().toIso8601String(),
                'model': 'Android',
                'serial_number': '',
                'type': 'Android',
                'locale': 'en_US',
              }),
            )
            .timeout(const Duration(seconds: 12));

        debugPrint('WARP reg [${attempt + 1}] -> ${response.statusCode}');

        if (response.statusCode == 200 || response.statusCode == 201) {
          final decoded = jsonDecode(response.body) as Map<String, dynamic>;
          final data = (decoded['result'] as Map<String, dynamic>?) ?? decoded;
          final cfg = data['config'] as Map<String, dynamic>;
          final peer = (cfg['peers'] as List).first as Map<String, dynamic>;
          final addrs = cfg['interface']['addresses'] as Map<String, dynamic>;

          // Prefer numeric v4 endpoint with port 2408 (v4 often arrives as "ip:0")
          final epMap = (peer['endpoint'] as Map<String, dynamic>?) ?? const {};
          final rawV4 = (epMap['v4'] ?? '').toString().split(':').first;
          final rawHost = (epMap['host'] ?? '').toString();
          final resolvedEp = rawV4.isNotEmpty ? '$rawV4:2408' : rawHost;

          return WarpRegistration.ok({
            'private_key': keyPair['private_key']!,
            'public_key': keyPair['public_key']!,
            'peer_public_key': (peer['public_key'] ?? '').toString(),
            'local_ipv4': (addrs['v4'] ?? '').toString(),
            'local_ipv6': (addrs['v6'] ?? '').toString(),
            'endpoint': resolvedEp,
            'device_id': (data['id'] ?? '').toString(),
            'token': (data['token'] ?? '').toString(),
          });
        }

        lastError = 'Cloudflare API returned HTTP ${response.statusCode}';
        if (response.statusCode != 429 && response.statusCode < 500) break;
      } catch (e) {
        lastError = e.toString();
      }
      final delayMs = (pow(2, attempt) * 800).toInt() + Random().nextInt(600);
      await Future.delayed(Duration(milliseconds: delayMs));
    }
    return WarpRegistration.fail(lastError);
  }
}
