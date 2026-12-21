import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:Bloomee/core/feed/tunes_sync.dart';

class LoginScreen extends StatelessWidget {
  const LoginScreen({super.key});
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFFF3B5C),
      body: Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Imishong Tunes',
              style: TextStyle(color: Colors.white, fontSize: 28, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          const Text('Built for Music. Made for You.',
              style: TextStyle(color: Colors.white70)),
          const SizedBox(height: 32),
          ElevatedButton.icon(
            onPressed: () => launchUrl(Uri.parse(TunesSync.googleLoginUrl),
                mode: LaunchMode.externalApplication),
            icon: const Icon(Icons.login),
            label: const Text('Continue with Google'),
          ),
          const SizedBox(height: 12),
          TextButton(
            onPressed: () => Navigator.of(context).maybePop(),
            child: const Text('Continue as Guest',
                style: TextStyle(color: Colors.white)),
          ),
        ]),
      ),
    );
  }
}
