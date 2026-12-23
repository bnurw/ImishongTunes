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
  String? _customSelected;
  final _custom = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadExisting();
  }

  Future<void> _loadExisting() async {
    try {
      final votes = await MoodVoteService.loadVotes();
      final existing = votes[widget.songId];
      if (!mounted || existing == null) return;
      setState(() {
        if (existing.startsWith('custom:')) {
          _customSelected = existing.substring('custom:'.length);
        } else {
          for (final m in SongMood.values) {
            if (m.name == existing) _selected = m;
          }
        }
      });
    } catch (_) {
      // A failed vote lookup must never break the song menu.
    }
  }

  @override
  void dispose() {
    _custom.dispose();
    super.dispose();
  }

  Future<void> _vote(SongMood mood) async {
    setState(() {
      _selected = mood;
      _customSelected = null;
    });
    try {
      await MoodVoteService.vote(
        songId: widget.songId,
        title: widget.title,
        artist: widget.artist,
        mood: mood,
      );
    } catch (_) {
      // Vote storage failure stays inside this card.
    }
  }

  Future<void> _voteCustom(String value) async {
    final normalized = normalizeCategory(value);
    if (normalized.isEmpty) return;
    setState(() {
      _selected = null;
      _customSelected = normalized;
    });
    try {
      await MoodVoteService.voteCustom(
        songId: widget.songId,
        title: widget.title,
        artist: widget.artist,
        category: normalized,
      );
    } catch (_) {
      // Vote storage failure stays inside this card.
    }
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
        if (_customSelected != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Chip(
              label: Text(_customSelected!),
              avatar: const Icon(Icons.check, size: 16),
            ),
          ),
        TextField(
          controller: _custom,
          decoration: const InputDecoration(
            hintText: 'Or write a category…',
          ),
          onSubmitted: (value) {
            final matched = matchCategory(value);
            if (matched != null) {
              _vote(matched);
            } else {
              // Unmatched category is saved as a new candidate,
              // never silently dropped.
              _voteCustom(value);
            }
          },
        ),
      ],
    );
  }
}
