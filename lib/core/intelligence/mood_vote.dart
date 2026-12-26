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
    // Winner rule (Step 7): at least 5 votes AND at least 50% share
    // AND a strict lead — an exact 50/50 tie is undecided, not a
    // winner picked by sort order.
    if (top.value / total < 0.5) return null;
    if (sorted.length > 1 && sorted[1].value >= top.value) return null;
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

/// Custom category typed by a user, matched to a known mood when close,
/// otherwise kept as a new category candidate.
String normalizeCategory(String raw) =>
    raw.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

SongMood? matchCategory(String raw) {
  final c = normalizeCategory(raw);
  for (final m in SongMood.values) {
    if (c == m.name || c.contains(m.name)) return m;
  }
  if (c.contains('dukkho') || c.contains('kosto')) return SongMood.sad;
  if (c.contains('prem') || c.contains('bhalobasha')) return SongMood.romantic;
  if (c.contains('nach') || c.contains('dance')) return SongMood.party;
  return null; // new category candidate
}
