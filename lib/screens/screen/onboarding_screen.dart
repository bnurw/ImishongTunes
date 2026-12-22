import 'package:flutter/material.dart';
import 'package:Bloomee/core/feed/feed_engine.dart';
import 'package:Bloomee/core/feed/taste_profile.dart';
import 'package:Bloomee/services/auth_service.dart';

class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});
  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final _selected = <String>{};
  bool _loginStep = false;
  static const _languages = ['Bangla', 'Hindi', 'English', 'Urdu', 'Korean', 'Arabic'];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFFF3B5C),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('আপনার পছন্দ বলুন',
                style: TextStyle(color: Colors.white, fontSize: 26, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            const Text('কোন ভাষার গান শোনেন?',
                style: TextStyle(color: Colors.white70)),
            const SizedBox(height: 20),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final lang in _languages)
                ChoiceChip(
                  label: Text(lang),
                  selected: _selected.contains(lang),
                  onSelected: (v) => setState(
                      () => v ? _selected.add(lang) : _selected.remove(lang)),
                ),
            ]),
            const Spacer(),
            if (_loginStep) ...[
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () => AuthService.signInWithGoogle(),
                  child: const Text('Sign in with Google'),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  child: const Text('Continue as guest',
                      style: TextStyle(color: Colors.white)),
                ),
              ),
            ] else
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () async {
                    for (final lang in _selected) {
                      FeedEngine.instance.signal(SignalType.search, lang, lang);
                    }
                    setState(() => _loginStep = true);
                  },
                  child: const Text('Next'),
                ),
              ),
            Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).maybePop(),
                child: const Text('Skip', style: TextStyle(color: Colors.white)),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
