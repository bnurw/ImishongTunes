import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:Bloomee/core/feed/tunes_sync.dart';
import 'package:Bloomee/services/auth_service.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  @override
  Widget build(BuildContext context) {
    final signedIn = AuthService.isSignedIn;
    return Scaffold(
      backgroundColor: const Color(0xFFFF3B5C),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('Imishong Tunes',
                style: TextStyle(
                    color: Colors.white,
                    fontSize: 28,
                    fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            const Text('Built for Music. Made for You.',
                style: TextStyle(color: Colors.white70)),
            const SizedBox(height: 32),
            if (signedIn) ...[
              Text('Signed in${AuthService.email != null ? ' as ${AuthService.email}' : ''}',
                  style: const TextStyle(color: Colors.white),
                  textAlign: TextAlign.center),
              const SizedBox(height: 16),
              ElevatedButton.icon(
                onPressed: () async {
                  await AuthService.signOut();
                  if (mounted) setState(() {});
                },
                icon: const Icon(Icons.logout),
                label: const Text('Sign out'),
              ),
            ] else
              ElevatedButton.icon(
                onPressed: () => launchUrl(
                    Uri.parse(TunesSync.googleLoginUrl),
                    mode: LaunchMode.externalApplication),
                icon: const Icon(Icons.login),
                label: const Text('Continue with Google'),
              ),
            const SizedBox(height: 12),
            TextButton(
              onPressed: () => Navigator.of(context).maybePop(),
              child: Text(signedIn ? 'Back' : 'Continue as Guest',
                  style: const TextStyle(color: Colors.white)),
            ),
          ]),
        ),
      ),
    );
  }
}
