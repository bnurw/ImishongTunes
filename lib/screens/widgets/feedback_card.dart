import 'package:Bloomee/services/feedback_prompt_service.dart';
import 'package:flutter/material.dart';

/// Doubt-driven 👍/👎 card. Renders nothing unless the
/// [FeedbackPromptGate] allows it: uncertain results only, 2-day
/// per-context cooldown, max 2 prompts per session.
class FeedbackCard extends StatefulWidget {
  final String contextKey;
  final String songId;
  final bool uncertain;
  final String question;
  const FeedbackCard({
    super.key,
    required this.contextKey,
    required this.songId,
    required this.uncertain,
    this.question = 'Is this the right song?',
  });

  @override
  State<FeedbackCard> createState() => _FeedbackCardState();
}

class _FeedbackCardState extends State<FeedbackCard> {
  bool _visible = false;
  bool? _answer;

  @override
  void initState() {
    super.initState();
    _claim();
  }

  Future<void> _claim() async {
    final allowed = await FeedbackPromptService.claimPrompt(
      context: widget.contextKey,
      uncertain: widget.uncertain,
    );
    if (mounted && allowed) setState(() => _visible = true);
  }

  Future<void> _answerWith(bool positive) async {
    setState(() => _answer = positive);
    await FeedbackPromptService.recordAnswer(
      context: widget.contextKey,
      songId: widget.songId,
      positive: positive,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return const SizedBox.shrink();
    return Row(
      children: [
        Expanded(child: Text(widget.question)),
        IconButton(
          icon: Icon(
            _answer == true ? Icons.thumb_up : Icons.thumb_up_outlined,
          ),
          onPressed: _answer == null ? () => _answerWith(true) : null,
        ),
        IconButton(
          icon: Icon(
            _answer == false ? Icons.thumb_down : Icons.thumb_down_outlined,
          ),
          onPressed: _answer == null ? () => _answerWith(false) : null,
        ),
      ],
    );
  }
}
