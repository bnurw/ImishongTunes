import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:Bloomee/core/constants/setting_keys.dart';
import 'package:Bloomee/core/theme/app_theme.dart';
import 'package:Bloomee/l10n/app_localizations.dart';
import 'package:Bloomee/l10n/language_options.dart';
import 'package:Bloomee/services/auth_service.dart';
import 'package:Bloomee/services/db/dao/settings_dao.dart';
import 'package:Bloomee/services/db/db_provider.dart';

/// First interface after the splash logo: sign in with Google, or
/// continue as guest. Shown once as a gate (see [LoginGate]); after
/// that it stays reachable from Settings.
///
/// Guest is a real choice, never a trap: the gate completes, the app
/// opens fully, and signing in later from Settings still works.
/// Signing in completes the gate automatically when the browser
/// deep-link callback lands (AuthService.signedInNotifier).
class LoginScreen extends StatefulWidget {
  /// Gate mode: called once when the user signs in or chooses guest.
  /// Null when pushed from Settings (Back pops instead).
  final VoidCallback? onComplete;

  const LoginScreen({super.key, this.onComplete});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen>
    with TickerProviderStateMixin {
  late final AnimationController _arcs = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 14),
  )..repeat();

  late final AnimationController _spin = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  bool _waitingForGoogle = false;
  bool _openFailed = false;
  bool _completed = false;

  @override
  void initState() {
    super.initState();
    AuthService.signedInNotifier.addListener(_onSignedInChanged);
    // Session restore may have finished before this page built.
    if (AuthService.isSignedIn) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _onSignedInChanged());
    }
  }

  @override
  void dispose() {
    AuthService.signedInNotifier.removeListener(_onSignedInChanged);
    _arcs.dispose();
    _spin.dispose();
    super.dispose();
  }

  void _onSignedInChanged() {
    if (!mounted) return;
    if (AuthService.isSignedIn && widget.onComplete != null) {
      _complete();
    } else {
      setState(() => _waitingForGoogle = false);
    }
  }

  void _complete() {
    if (_completed) return;
    _completed = true;
    widget.onComplete?.call();
  }

  Future<void> _continueWithGoogle() async {
    setState(() {
      _waitingForGoogle = true;
      _openFailed = false;
    });
    try {
      await AuthService.signInWithGoogle();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _waitingForGoogle = false;
        _openFailed = true;
      });
    }
  }

  void _continueAsGuest() {
    if (widget.onComplete != null) {
      _complete();
    } else {
      Navigator.of(context).maybePop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final signedIn = AuthService.isSignedIn;
    return Scaffold(
      backgroundColor: Default_Theme.themeColor,
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color(0xFF1B0A14),
              Default_Theme.themeColor,
              Color(0xFF07040B),
            ],
          ),
        ),
        child: Stack(
          children: [
            // Soft coral glow behind the logo, flat — no cards.
            Positioned(
              top: -120,
              left: 0,
              right: 0,
              child: Center(
                child: Container(
                  width: 340,
                  height: 340,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Default_Theme.accentColor2.withValues(alpha: 0.16),
                  ),
                ),
              ),
            ),
            SafeArea(
              child: Center(
                child: SingleChildScrollView(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 28, vertical: 36),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 440),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(
                          child: Semantics(
                            button: true,
                            label: 'Imishong Tunes',
                            child: GestureDetector(
                              // Logo tap: arcs take a quick spin.
                              onTap: () => _spin.forward(from: 0),
                              child: AnimatedBuilder(
                                animation: Listenable.merge([_arcs, _spin]),
                                builder: (_, __) => CustomPaint(
                                  size: const Size(132, 132),
                                  painter: _CoralArcsPainter(
                                    _arcs.value +
                                        Curves.easeOutCubic
                                            .transform(_spin.value),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 26),
                        const Text(
                          'Imishong Tunes',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: Default_Theme.primaryColor1,
                            fontFamily: 'Fjalla',
                            fontSize: 38,
                            letterSpacing: 0.5,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          l10n?.loginTagline ?? 'Built for Music. Made for You.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: Default_Theme.primaryColor1
                                .withValues(alpha: 0.72),
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 34),
                        _FeatureLine(
                          icon: Icons.sync_rounded,
                          text: l10n?.loginFeatureSync ??
                              'Sync your taste and library',
                        ),
                        _FeatureLine(
                          icon: Icons.auto_awesome_rounded,
                          text: l10n?.loginFeatureFeed ??
                              'A feed that learns from your listening',
                        ),
                        _FeatureLine(
                          icon: Icons.person_outline_rounded,
                          text: l10n?.loginFeatureGuest ??
                              'Guest mode needs no account',
                        ),
                        const SizedBox(height: 34),
                        if (signedIn) ...[
                          Text(
                            AuthService.email != null
                                ? (l10n?.loginSignedInAs(AuthService.email!) ??
                                    'Signed in as ${AuthService.email}')
                                : (l10n?.loginSignedIn ?? 'Signed in'),
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Default_Theme.primaryColor1,
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 18),
                          OutlinedButton.icon(
                            onPressed: () async {
                              await AuthService.signOut();
                              if (mounted) setState(() {});
                            },
                            icon: const Icon(Icons.logout_rounded),
                            label: Text(l10n?.loginSignOut ?? 'Sign out'),
                            style: _guestButtonStyle(),
                          ),
                          const SizedBox(height: 12),
                          TextButton(
                            onPressed: _continueAsGuest,
                            child: Text(
                              l10n?.loginBack ?? 'Back',
                              style: const TextStyle(
                                color: Default_Theme.primaryColor1,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ] else ...[
                          FilledButton.icon(
                            onPressed: _continueWithGoogle,
                            icon: const Icon(Icons.login_rounded),
                            label: Text(
                              l10n?.loginContinueGoogle ??
                                  'Continue with Google',
                            ),
                            style: FilledButton.styleFrom(
                              backgroundColor: Colors.white,
                              foregroundColor: const Color(0xFF1B0A14),
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              textStyle: const TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w800,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(28),
                              ),
                            ),
                          ),
                          const SizedBox(height: 14),
                          OutlinedButton(
                            onPressed: _continueAsGuest,
                            style: _guestButtonStyle(),
                            child: Text(
                              l10n?.loginContinueGuest ?? 'Continue as Guest',
                            ),
                          ),
                          if (_waitingForGoogle) ...[
                            const SizedBox(height: 18),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Default_Theme.accentColor2,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Flexible(
                                  child: Text(
                                    l10n?.loginWaitingGoogle ??
                                        'Finish signing in in your browser, then come back here.',
                                    style: TextStyle(
                                      color: Default_Theme.primaryColor1
                                          .withValues(alpha: 0.75),
                                      fontSize: 14,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                          if (_openFailed) ...[
                            const SizedBox(height: 18),
                            Text(
                              l10n?.loginOpenFailed ??
                                  'Could not open Google sign-in. Check your connection and try again, or continue as guest.',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Default_Theme.accentColor2,
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                          const SizedBox(height: 22),
                          Text(
                            l10n?.loginLaterHint ??
                                'You can sign in later from Settings.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Default_Theme.primaryColor1
                                  .withValues(alpha: 0.55),
                              fontSize: 13.5,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  ButtonStyle _guestButtonStyle() {
    return OutlinedButton.styleFrom(
      foregroundColor: Default_Theme.primaryColor1,
      side: BorderSide(
        color: Default_Theme.primaryColor1.withValues(alpha: 0.35),
      ),
      padding: const EdgeInsets.symmetric(vertical: 16),
      textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(28),
      ),
    );
  }
}

class _FeatureLine extends StatelessWidget {
  final IconData icon;
  final String text;

  const _FeatureLine({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          Icon(icon, size: 22, color: Default_Theme.accentColor2),
          const SizedBox(width: 14),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: Default_Theme.primaryColor1.withValues(alpha: 0.88),
                fontSize: 15.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// I Coral Arcs symbol only — the app name is text below the artwork,
/// never inside it. Same arcs as the splash, slow alternating spin.
class _CoralArcsPainter extends CustomPainter {
  final double t;

  const _CoralArcsPainter(this.t);

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final bg = Paint()..color = const Color(0xFFFF3B5C);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Offset.zero & size,
        Radius.circular(size.width * 0.24),
      ),
      bg,
    );
    const radii = [0.16, 0.28, 0.40];
    for (var i = 0; i < radii.length; i++) {
      final direction = i.isEven ? 1 : -1;
      final start = direction * t * 2 * math.pi + i * 0.9;
      final paint = Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = size.width * 0.075
        ..strokeCap = StrokeCap.butt;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: size.width * radii[i]),
        start,
        math.pi * 1.25,
        false,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_CoralArcsPainter old) => old.t != t;
}

/// Gate wrapper used by main before onboarding: own MaterialApp
/// (theme + stored language), like OnboardingOverlay.
class LoginGate extends StatefulWidget {
  final VoidCallback onComplete;

  const LoginGate({super.key, required this.onComplete});

  @override
  State<LoginGate> createState() => _LoginGateState();
}

class _LoginGateState extends State<LoginGate> {
  Locale? _locale;

  @override
  void initState() {
    super.initState();
    _loadLocale();
  }

  Future<void> _loadLocale() async {
    try {
      final code = await SettingsDAO(DBProvider.db)
              .getSettingStr(SettingKeys.languageCode) ??
          '';
      if (!mounted) return;
      setState(() => _locale = localeForLanguageCode(code));
    } catch (_) {
      // System language until onboarding picks one.
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: Default_Theme().defaultThemeData,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: _locale,
      home: LoginScreen(onComplete: widget.onComplete),
    );
  }
}
