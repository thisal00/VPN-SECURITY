import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';

import 'main.dart';
import 'ui/cyber_theme.dart';
import 'warp_storage.dart';

class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final PageController _pageController = PageController();
  int _currentPage = 0;

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  void _nextPage() {
    if (_currentPage < 2) {
      _pageController.nextPage(duration: const Duration(milliseconds: 280), curve: Curves.easeInOut);
    } else {
      _finishOnboarding();
    }
  }

  Future<void> _finishOnboarding() async {
    await WarpStorage.setFirstRun(false);
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const MainSuperAppShell()),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: CyberColors.bgBottom,
      body: CyberBackground(
        child: SafeArea(
          child: Column(
            children: [
              Align(
                alignment: Alignment.topRight,
                child: TextButton(
                  onPressed: _finishOnboarding,
                  child: const Text('Skip', style: TextStyle(color: CyberColors.textSecondary, fontWeight: FontWeight.w600)),
                ),
              ),
              Expanded(
                child: PageView(
                  controller: _pageController,
                  onPageChanged: (idx) => setState(() => _currentPage = idx),
                  physics: const BouncingScrollPhysics(),
                  children: [
                    _buildPage(
                      icon: CupertinoIcons.shield_fill,
                      title: 'Secure+ Cyber Shield',
                      description: 'Encrypted WireGuard tunnel powered by Cloudflare WARP with on-device Curve25519 keys.',
                      color: CyberColors.cyan,
                    ),
                    _buildPage(
                      icon: CupertinoIcons.antenna_radiowaves_left_right,
                      title: 'Wi-Fi, Cell Tower & Spy Cam Radar',
                      description: 'Audit and join Wi-Fi networks in-app, locate real nearby cell towers, and scan LANs for covert cameras.',
                      color: CyberColors.green,
                    ),
                    _buildPrivacyPage(),
                  ],
                ),
              ),
              _buildBottomControls(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPage({
    required IconData icon,
    required String title,
    required String description,
    required Color color,
  }) {
    return Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(30),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: color.withValues(alpha: 0.12),
              boxShadow: [BoxShadow(color: color.withValues(alpha: 0.22), blurRadius: 34, spreadRadius: 6)],
            ),
            child: Icon(icon, size: 74, color: color),
          ).animate().scale(duration: 450.ms).fadeIn(),
          const SizedBox(height: 40),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w900, color: Colors.white, height: 1.2),
          ),
          const SizedBox(height: 14),
          Text(
            description,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 14, color: CyberColors.textSecondary, height: 1.5),
          ),
        ],
      ),
    );
  }

  Widget _buildPrivacyPage() {
    return Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(28),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: CyberColors.violet.withValues(alpha: 0.14),
              boxShadow: [BoxShadow(color: CyberColors.violet.withValues(alpha: 0.22), blurRadius: 32, spreadRadius: 6)],
            ),
            child: const Icon(CupertinoIcons.lock_shield_fill, size: 70, color: CyberColors.violet),
          ),
          const SizedBox(height: 30),
          const Text(
            'Your Privacy, Guaranteed',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 26, fontWeight: FontWeight.w900, color: Colors.white, height: 1.2),
          ),
          const SizedBox(height: 20),
          CyberCard(
            borderColor: CyberColors.violet.withValues(alpha: 0.35),
            backgroundColor: CyberColors.violet.withValues(alpha: 0.10),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(CupertinoIcons.info_circle_fill, color: CyberColors.violet, size: 19),
                    SizedBox(width: 8),
                    Text('Android VpnService Notice', style: TextStyle(fontWeight: FontWeight.w800, color: Colors.white, fontSize: 14)),
                  ],
                ),
                SizedBox(height: 10),
                Text(
                  'Secure+ Cyber Shield uses Android VpnService to route traffic through an encrypted WireGuard tunnel. Keys are stored in your device Hardware Keystore and we never log browsing traffic.',
                  style: TextStyle(fontSize: 12, color: Colors.white70, height: 1.5),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBottomControls() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 8, 28, 36),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: List.generate(3, (index) {
              final active = _currentPage == index;
              return AnimatedContainer(
                duration: const Duration(milliseconds: 250),
                margin: const EdgeInsets.symmetric(horizontal: 4),
                height: 7,
                width: active ? 24 : 7,
                decoration: BoxDecoration(
                  color: active ? CyberColors.cyan : Colors.white24,
                  borderRadius: BorderRadius.circular(4),
                ),
              );
            }),
          ),
          const SizedBox(height: 24),
          SizedBox(
            width: double.infinity,
            height: 54,
            child: ElevatedButton(
              onPressed: _nextPage,
              style: ElevatedButton.styleFrom(
                backgroundColor: CyberColors.cyan,
                foregroundColor: Colors.black,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                elevation: 0,
              ),
              child: Text(
                _currentPage == 2 ? 'ACCEPT & CONTINUE' : 'NEXT',
                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800, letterSpacing: 1.1),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
