import 'package:Bloomee/core/intelligence/mood_vote.dart';
import 'package:Bloomee/services/mood_vote_service.dart';
import 'package:flutter/material.dart';

/// Mood vote chips for a song card: suggested moods first, custom box last.
class MoodVoteCard extends StatefulWidget {
  final String songId;
  final String title;
  final String artist;
  const MoodVoteCard({
    super.key,
    required this.songId,
    required this.title,
    required this.artist,
  });

  @override
  State<MoodVoteCard> createState() => _MoodVoteCardState();
}

class _MoodVoteCardState extends State<MoodVoteCard> {
  SongMood? _selected;
  final _custom = TextEditingController();

  @override
  void dispose() {
    _custom.dispose();
    super.dispose();
  }

  Future<void> _vote(SongMood mood) async {
    setState(() => _selected = mood);
    await MoodVoteService.vote(
      songId: widget.songId,
      title: widget.title,
      artist: widget.artist,
      mood: mood,
    );
  }

  @override
  Widget build(BuildContext context) {
    final moods = suggestedMoods(widget.title, widget.artist);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('What type is this song?'),
        Wrap(
          spacing: 8,
          children: [
            for (final mood in moods)
              ChoiceChip(
                label: Text(mood.name),
                selected: _selected == mood,
                onSelected: (_) => _vote(mood),
              ),
          ],
        ),
        TextField(
          controller: _custom,
          decoration: const InputDecoration(
            hintText: 'Or write a category…',
          ),
          onSubmitted: (value) {
            final matched = matchCategory(value);
            if (matched != null) _vote(matched);
          },
        ),
      ],
    );
  }
}
