import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:icons_plus/icons_plus.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

/// About Imishong Tunes: who we are, our team, privacy, open source.
const Color kBackgroundColor = Color(0xFF0B0710);

class About extends StatelessWidget {
  const About({super.key});

  static const _coral = Color(0xFFFF3B5C);
  static const _bg = Color(0xFF0B0710);
  static const _card = Color(0xFF17111F);
  static const _muted = Color(0xFFC3B9CF);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(
        backgroundColor: _bg,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new_rounded, color: Colors.white),
          onPressed: () => Navigator.pop(context),
        ),
        title: const Text('About', style: TextStyle(color: Colors.white)),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
        children: [
          _header(),
          const SizedBox(height: 28),
          _section(
            icon: MingCute.music_2_fill,
            title: 'Imishong Tunes',
            body:
                'A premium, ad-free music player from the Imishong family. '
                'Your local library and plugin-powered streaming in one place — '
                'karaoke lyrics, equalizer, global charts and playlists, '
                'built for people who simply love music.',
          ),
          _section(
            icon: MingCute.group_fill,
            title: 'Our Team',
            body:
                'Imishong Tunes is crafted step by step by a small, dedicated team:\n\n'
                '• Nur — Product Owner. Vision, design direction and every '
                'product decision.\n'
                '• Alfa — Engineering. Architecture, implementation, testing '
                'and delivery.\n\n'
                'Every feature is reviewed, tested and refined before it '
                'reaches you — one careful step at a time.',
          ),
          _section(
            icon: MingCute.eye_close_line,
            title: 'Your Privacy',
            body:
                'We do not track you. Imishong Tunes has no ads, no analytics '
                'trackers and no account requirement. Your library, playlists, '
                'history and settings stay on your device. '
                'What you listen to is your business — only yours.',
          ),
          _section(
            icon: MingCute.github_fill,
            title: 'Open Source',
            body:
                'Imishong Tunes is open source under the GPL-2.0 license. '
                'Plugins are community-powered and fully in your control — '
                'install, remove or replace them any time.',
          ),
          const SizedBox(height: 8),
          _linkButton(
            icon: MingCute.github_fill,
            label: 'Imishong Tunes on GitHub',
            url: 'https://github.com/bnurw/ImishongTunes',
          ),
          const SizedBox(height: 10),
          _linkButton(
            icon: MingCute.plugin_2_fill,
            label: 'Plugin Repository',
            url: 'https://github.com/bnurw/ImishongTunes-Plugins',
          ),
          const SizedBox(height: 24),
          FutureBuilder<PackageInfo>(
            future: PackageInfo.fromPlatform(),
            builder: (context, snap) {
              final v = snap.data;
              return Text(
                v == null ? '' : 'Version ${v.version}+${v.buildNumber}',
                textAlign: TextAlign.center,
                style: const TextStyle(color: _muted, fontSize: 13),
              );
            },
          ),
          const SizedBox(height: 6),
          const Text(
            'Made with care by the Imishong team.',
            textAlign: TextAlign.center,
            style: TextStyle(color: _muted, fontSize: 13),
          ),
        ],
      ),
    );
  }

  Widget _header() {
    return Column(
      children: [
        Container(
          width: 96,
          height: 96,
          decoration: const BoxDecoration(color: _coral, shape: BoxShape.circle),
          child: CustomPaint(painter: _ArcsPainter()),
        ),
        const SizedBox(height: 18),
        const Text(
          'Imishong Tunes',
          style: TextStyle(
            color: Colors.white,
            fontSize: 30,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.5,
          ),
        ),
        const SizedBox(height: 6),
        const Text(
          'Built for music. Made for you.',
          style: TextStyle(color: _muted, fontSize: 15),
        ),
      ],
    );
  }

  Widget _section({required IconData icon, required String title, required String body}) {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white.withValues(alpha: 0.05)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: _coral.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: _coral, size: 20),
              ),
              const SizedBox(width: 12),
              Text(
                title,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            body,
            style: const TextStyle(color: _muted, fontSize: 14.5, height: 1.55),
          ),
        ],
      ),
    );
  }

  Widget _linkButton({required IconData icon, required String label, required String url}) {
    return OutlinedButton.icon(
      onPressed: () => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication),
      icon: Icon(icon, color: Colors.white, size: 20),
      label: Text(label, style: const TextStyle(color: Colors.white)),
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(vertical: 14),
        side: BorderSide(color: Colors.white.withValues(alpha: 0.15)),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
    );
  }
}

/// The Imishong Tunes symbol: three white offset arcs on coral.
class _ArcsPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.width * 0.09
      ..strokeCap = StrokeCap.round;
    final center = Offset(size.width * 0.5, size.height * 0.52);
    for (var i = 0; i < 3; i++) {
      final r = size.width * (0.16 + i * 0.13);
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: r),
        math.pi * 0.75,
        math.pi * 1.1,
        false,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
