import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:icons_plus/icons_plus.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

/// About Imishong Tunes: who we are, our team, privacy, open source.
///
/// Flat, image-first layout: the Coral Arcs symbol leads, then plain
/// sections separated by hairlines. No cards. The logo artwork carries
/// no app-name text; the name is shown separately below it.
const Color kBackgroundColor = Color(0xFF0B0710);

class About extends StatelessWidget {
  const About({super.key});

  static const _coral = Color(0xFFFF3B5C);
  static const _bg = Color(0xFF0B0710);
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
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 40),
        children: [
          _hero(),
          const SizedBox(height: 36),
          _features(),
          _section(
            icon: MingCute.music_2_fill,
            title: 'About Imishong Tunes',
            body:
                'Imishong Tunes is a modern music player designed to bring '
                'your entire music experience together. Enjoy your local '
                'music library and discover more through a flexible, '
                'plugin-powered streaming system.\n\n'
                'With powerful playback features, custom playlists, an '
                'equalizer, lyrics support and more, Imishong Tunes gives '
                'you the freedom to enjoy music your way.',
          ),
          _section(
            icon: MingCute.music_2_fill,
            title: 'Our Mission',
            body:
                'We believe music should be simple, accessible and enjoyable '
                'for everyone. Our mission is to build a powerful music '
                'platform that keeps evolving with new ideas, features and '
                'improvements.',
          ),
          _section(
            icon: MingCute.plugin_2_fill,
            title: 'Free Plugin Ecosystem',
            body:
                'Discover more music through our community-powered plugin '
                'ecosystem.\n\n'
                '• Free plugin integration.\n'
                '• Explore additional music sources.\n'
                '• Install, manage or remove plugins.\n'
                '• Expand your music experience whenever you want.',
          ),
          _section(
            icon: MingCute.plugin_2_fill,
            title: 'Continuous Improvements',
            body:
                'Imishong Tunes is continuously evolving. We regularly work '
                'on:\n\n'
                '• New features and improvements.\n'
                '• Performance optimization.\n'
                '• Bug fixes and stability.\n'
                '• Plugin compatibility updates.\n'
                '• Better user experience.\n\n'
                'Our goal is to make every update better than the last.',
          ),
          _section(
            icon: MingCute.eye_close_line,
            title: 'Your Privacy',
            body:
                'Your privacy matters. Guest mode stays on your phone. '
                'If you sign in with Google, your taste and listening '
                'data sync securely to your own account so your feed '
                'follows you. We never sell your data.',
          ),
          _section(
            icon: MingCute.github_fill,
            title: 'Open Source',
            body:
                'Imishong Tunes is an open-source project licensed under '
                'GPL-2.0. We believe in transparency, community '
                'contributions and giving users more control over their '
                'music experience.',
          ),
          _section(
            icon: MingCute.group_fill,
            title: 'Our Team',
            body:
                'Built with dedication by a small team:\n\n'
                '• Nur — Product Owner, Vision & Design Direction.\n'
                '• Alfa — Engineering, Architecture & Development.',
          ),
          _section(
            icon: MingCute.music_2_fill,
            title: 'Thank You',
            body:
                'Thank you for being part of the Imishong Tunes journey.\n\n'
                'More Music. More Freedom. Always Evolving.',
            last: true,
          ),
          const SizedBox(height: 12),
          _linkRow(
            icon: MingCute.github_fill,
            label: 'Imishong Tunes on GitHub',
            url: 'https://github.com/bnurw/ImishongTunes',
          ),
          _linkRow(
            icon: MingCute.plugin_2_fill,
            label: 'Plugin Repository',
            url: 'https://github.com/bnurw/ImishongTunes-Plugins',
            last: true,
          ),
          const SizedBox(height: 32),
          const Text(
            'Made with care by the Imishong team.',
            textAlign: TextAlign.center,
            style: TextStyle(color: _muted, fontSize: 13),
          ),
        ],
      ),
    );
  }

  /// Image-first hero: symbol only (no name inside the artwork),
  /// name and tagline as separate text below, version underneath.
  Widget _hero() {
    return Column(
      children: [
        Container(
          width: 152,
          height: 152,
          decoration: const BoxDecoration(color: _coral, shape: BoxShape.circle),
          child: CustomPaint(painter: _ArcsPainter()),
        ),
        const SizedBox(height: 24),
        const Text(
          'Imishong Tunes',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: Colors.white,
            fontSize: 32,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.5,
          ),
        ),
        const SizedBox(height: 8),
        const Text(
          'Built for Music. Made for You.',
          textAlign: TextAlign.center,
          style: TextStyle(color: _muted, fontSize: 16),
        ),
        const SizedBox(height: 14),
        Container(width: 36, height: 3, color: _coral),
        const SizedBox(height: 14),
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
      ],
    );
  }

  /// Flat feature list: white icon + label rows, hairline dividers,
  /// no card backgrounds.
  Widget _features() {
    const features = <(IconData, String, String)>[
      (MingCute.music_2_fill, 'Your music, together',
          'Local library and plugin-powered discovery in one player.'),
      (MingCute.play_circle_fill, 'Powerful playback',
          'Playlists, queue and an equalizer tuned your way.'),
      (Icons.subtitles_rounded, 'Lyrics support',
          'Follow the words while the music plays.'),
      (MingCute.download_2_fill, 'Downloads & offline',
          'Save songs and keep listening without a connection.'),
      (MingCute.plugin_2_fill, 'Free plugins',
          'Install, manage or remove extra music sources.'),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Features',
          style: TextStyle(
            color: Colors.white,
            fontSize: 20,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 6),
        for (var i = 0; i < features.length; i++)
          _featureRow(features[i], last: i == features.length - 1),
        const SizedBox(height: 28),
      ],
    );
  }

  Widget _featureRow((IconData, String, String) feature, {bool last = false}) {
    final (icon, title, subtitle) = feature;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14),
      decoration: BoxDecoration(
        border: last
            ? null
            : Border(
                bottom: BorderSide(color: Colors.white.withValues(alpha: 0.07)),
              ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: Colors.white, size: 24),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  style: const TextStyle(color: _muted, fontSize: 14, height: 1.45),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Flat section: icon + title + body on the page background,
  /// separated from the next section by a hairline only.
  Widget _section({
    required IconData icon,
    required String title,
    required String body,
    bool last = false,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 20),
      decoration: BoxDecoration(
        border: last
            ? null
            : Border(
                bottom: BorderSide(color: Colors.white.withValues(alpha: 0.07)),
              ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: Colors.white, size: 22),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            body,
            style: const TextStyle(color: _muted, fontSize: 14.5, height: 1.55),
          ),
        ],
      ),
    );
  }

  Widget _linkRow({
    required IconData icon,
    required String label,
    required String url,
    bool last = false,
  }) {
    return InkWell(
      onTap: () =>
          launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 16),
        decoration: BoxDecoration(
          border: last
              ? null
              : Border(
                  bottom:
                      BorderSide(color: Colors.white.withValues(alpha: 0.07)),
                ),
        ),
        child: Row(
          children: [
            Icon(icon, color: Colors.white, size: 22),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                label,
                style: const TextStyle(color: Colors.white, fontSize: 15),
              ),
            ),
            Icon(
              Icons.arrow_forward_ios_rounded,
              color: Colors.white.withValues(alpha: 0.5),
              size: 16,
            ),
          ],
        ),
      ),
    );
  }
}

/// The Imishong Tunes symbol ("I Coral Arcs"): three white offset arcs
/// on a bold coral circle. Symbol only — no app-name text in the artwork.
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
