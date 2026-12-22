import 'package:flutter_test/flutter_test.dart';
import 'package:Bloomee/core/intelligence/mood_vote.dart';

void main() {
  test('clear winner becomes permanent mood', () {
    const tally = MoodVoteTally({SongMood.sad: 8, SongMood.happy: 2});
    expect(tally.winner, SongMood.sad);
  });
  test('few votes undecided', () {
    const tally = MoodVoteTally({SongMood.sad: 2});
    expect(tally.winner, isNull);
  });
  test('split votes undecided', () {
    const tally = MoodVoteTally({SongMood.sad: 4, SongMood.happy: 4, SongMood.funk: 2});
    expect(tally.winner, isNull);
  });
  test('suggested moods put likely first', () {
    expect(suggestedMoods('Sad Love Song', 'X').first, SongMood.sad);
  });
}
