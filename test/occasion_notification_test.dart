import 'package:Bloomee/services/occasion_messages.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final newYear = occasions.firstWhere((o) => o.id == 'new-year');

  test('Dec 31 eve greeting greets the coming year, Music-style', () {
    final (title, body, isEve) = occasionMessageFor(
        newYear, DateTime(2027, 1, 1), DateTime(2026, 12, 31, 10, 53));
    expect(isEve, isTrue);
    expect(title, contains("Make Tonight's Greeting"));
    expect(body, contains('start 2027 with'));
  });

  test('Jan 1 day message, no placeholder left', () {
    final (title, body, isEve) = occasionMessageFor(
        newYear, DateTime(2027, 1, 1), DateTime(2027, 1, 1, 9));
    expect(isEve, isFalse);
    expect(title, contains('Happy New Year 2027'));
    expect(body, isNot(contains('{year}')));
  });

  test('eve greeting never fires early on Dec 30', () {
    expect(
        occasionMessageTooEarly(
            newYear, DateTime(2027, 1, 1), DateTime(2026, 12, 30, 10)),
        isTrue);
    expect(
        occasionMessageTooEarly(
            newYear, DateTime(2027, 1, 1), DateTime(2026, 12, 31, 10)),
        isFalse);
  });

  test('upcoming occasions include New Year for scheduling', () {
    final upcoming = upcomingOccasions(DateTime(2026, 12, 27));
    expect(upcoming.first.$1.id, 'new-year');
    expect(upcoming.first.$2, DateTime(2027, 1, 1));
  });
}
