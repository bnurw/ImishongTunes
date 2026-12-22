import 'package:flutter/material.dart';
import 'package:Bloomee/core/feed/feed_engine.dart';
import 'package:Bloomee/core/feed/taste_profile.dart';

class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});
  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final _selected = <String>{};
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
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: () async {
                  for (final lang in _selected) {
                    await FeedEngine.instance
                        .signal(SignalType.search, lang, lang);
                  }
                  if (mounted) Navigator.of(context).maybePop();
                },
                child: const Text('Start'),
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
