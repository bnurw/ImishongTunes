/// Crowd mood identity: users vote a song's type, votes aggregate,
/// winning mood becomes permanent list membership.
enum SongMood { sad, romantic, happy, funk, chill, energetic, devotional, party }

class MoodVoteTally {
  final Map<SongMood, int> votes;
  const MoodVoteTally(this.votes);

  int get total => votes.values.fold(0, (a, b) => a + b);

  /// Winner only with enough votes and clear lead, else null (undecided).
  SongMood? get winner {
    if (total < 5) return null;
    final sorted = votes.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    if (sorted.isEmpty) return null;
    final top = sorted.first;
    if (top.value / total < 0.5) return null;
    return top.key;
  }

  double share(SongMood mood) =>
      total == 0 ? 0 : (votes[mood] ?? 0) / total;
}

/// System-suggested likely moods shown first on the card.
List<SongMood> suggestedMoods(String title, String artist) {
  final t = '${title.toLowerCase()} ${artist.toLowerCase()}';
  final out = <SongMood>[];
  if (RegExp(r'sad|alone|broken|tears|dard|biday').hasMatch(t)) out.add(SongMood.sad);
  if (RegExp(r'love|romantic|prem|bhalobasha').hasMatch(t)) out.add(SongMood.romantic);
  if (RegExp(r'party|dance|funk|dj').hasMatch(t)) out.add(SongMood.funk);
  if (RegExp(r'chill|lofi|calm').hasMatch(t)) out.add(SongMood.chill);
  for (final m in SongMood.values) {
    if (!out.contains(m)) out.add(m);
  }
  return out;
}
