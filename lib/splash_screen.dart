import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

import 'main.dart';
import 'onboarding_screen.dart';
import 'ui/cyber_theme.dart';
import 'warp_storage.dart';

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> {
  @override
  void initState() {
    super.initState();
    _initializeApp();
  }

  Future<void> _initializeApp() async {
    try {
      await MobileAds.instance.initialize().timeout(const Duration(seconds: 3));
    } catch (e) {
      debugPrint('MobileAds init skipped: $e');
    }

    final isFirstRun = await WarpStorage.isFirstRun();
    await Future.delayed(const Duration(milliseconds: 1100));

    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => isFirstRun ? const OnboardingScreen() : const MainSuperAppShell(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: CyberColors.bgBottom,
      body: CyberBackground(
        child: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 118,
                height: 118,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: CyberColors.cyan.withValues(alpha: 0.14),
                  border: Border.all(color: CyberColors.cyan.withValues(alpha: 0.35)),
                  boxShadow: [
                    BoxShadow(color: CyberColors.cyan.withValues(alpha: 0.28), blurRadius: 32, spreadRadius: 4),
                  ],
                ),
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Image.asset('assets/img/logo.png', fit: BoxFit.contain),
                ),
              ).animate().scale(duration: 600.ms, curve: Curves.easeOutBack).fadeIn(),
              const SizedBox(height: 22),
              const Text(
                'SECURE+ CYBER SHIELD',
                style: TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w900, letterSpacing: 2.0),
              ).animate().slideY(begin: 0.35, duration: 450.ms, delay: 200.ms).fadeIn(),
              const SizedBox(height: 6),
              const Text(
                'WIREGUARD • NETWORK RADAR',
                style: TextStyle(color: CyberColors.cyan, fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 3.0),
              ).animate().fadeIn(delay: 350.ms),
              const SizedBox(height: 40),
              const SizedBox(
                width: 28,
                height: 28,
                child: CircularProgressIndicator(strokeWidth: 2.5, color: CyberColors.cyan),
              ).animate().fadeIn(delay: 450.ms),
            ],
          ),
        ),
      ),
    );
  }
}
