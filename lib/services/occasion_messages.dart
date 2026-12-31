/// All-around special occasions: religious festivals for everyone
/// (Christmas, Eid, Durga Puja, Diwali, Holi), national days, and
/// family/love days (Father's Day, Mother's Day, Valentine's).
///
/// Movable festival dates are approximate (moon sighting / calendar);
/// update yearly, or override any occasion with a server announcement.
class Occasion {
  final String id;
  final String title;
  final String body;

  /// Eve-of-occasion greeting (the day before), e.g. New Year's Eve:
  /// "Make Tonight's Greeting — who do you want to start {year} with?"
  /// `{year}` is replaced with the occasion year. Null = no eve message.
  final String? eveTitle;
  final String? eveBody;

  /// Keywords to find a matching song in the user's taste feed.
  final List<String> songKeywords;

  /// Fixed month/day, or exact dates for movable festivals.
  final int? month;
  final int? day;
  final List<DateTime> exactDates;

  /// How many days before the occasion the message may arrive.
  final int windowDays;

  const Occasion({
    required this.id,
    required this.title,
    required this.body,
    this.eveTitle,
    this.eveBody,
    this.songKeywords = const [],
    this.month,
    this.day,
    this.exactDates = const [],
    this.windowDays = 3,
  });

  /// The occasion date relevant to [now], if inside the window.
  DateTime? activeDate(DateTime now) {
    final candidates = <DateTime>[
      if (month != null && day != null) ...[
        DateTime(now.year, month!, day!),
        DateTime(now.year + 1, month!, day!),
      ],
      ...exactDates,
    ];
    for (final date in candidates) {
      final start = date.subtract(Duration(days: windowDays));
      final end = date.add(const Duration(days: 1));
      if (!now.isBefore(start) && now.isBefore(end)) return date;
    }
    return null;
  }
}

const occasions = <Occasion>[
  // ── Christmas / New Year ──
  Occasion(
    id: 'christmas',
    month: 12,
    day: 25,
    title: '🎄 Merry Christmas!',
    body: 'Christmas songs picked for your taste are waiting. '
        'Celebrate the season with music.',
    eveTitle: '🎄 Make Tonight\'s Greeting',
    eveBody: 'Who do you want to wish first this Christmas? '
        'Send them a song and tell them.',
    songKeywords: ['christmas', 'jingle', 'silent night', 'carol', 'santa'],
  ),
  Occasion(
    id: 'new-year',
    month: 1,
    day: 1,
    windowDays: 2,
    title: '🎆 Happy New Year {year}!',
    body: 'Start {year} with songs you love — your fresh mix is ready.',
    eveTitle: '🎆 Make Tonight\'s Greeting',
    eveBody: 'Who do you want to start {year} with? '
        'Send them a song and tell them.',
    songKeywords: ['new year', 'happy new year'],
  ),
  // ── Eid / Ramadan (approximate, moon sighting) ──
  Occasion(
    id: 'eid-fitr',
    exactDates: [],
    title: '🌙 Eid Mubarak!',
    body: 'Eid songs and nasheeds picked for you. Celebrate with music.',
    songKeywords: ['eid', 'nasheed', 'ramadan'],
  ),
  Occasion(
    id: 'eid-adha',
    title: '🌙 Eid al-Adha Mubarak!',
    body: 'Blessed Eid songs picked for your taste are waiting.',
    songKeywords: ['eid', 'nasheed', 'qurbani'],
  ),
  Occasion(
    id: 'ramadan',
    title: '🌙 Ramadan Mubarak',
    body: 'Peaceful nasheeds and recitations for this blessed month.',
    songKeywords: ['ramadan', 'nasheed', 'quran'],
  ),
  // ── Hindu festivals (approximate) ──
  Occasion(
    id: 'durga-puja',
    title: '🪔 Shubho Durga Puja!',
    body: 'Puja songs picked for your taste are waiting. Enjoy the festival.',
    songKeywords: ['durga', 'puja', 'agomoni', 'dhak'],
  ),
  Occasion(
    id: 'diwali',
    title: '🪔 Happy Diwali!',
    body: 'Festival of lights, festival of songs — your mix is ready.',
    songKeywords: ['diwali', 'deepavali', 'laxmi'],
  ),
  Occasion(
    id: 'holi',
    title: '🎨 Happy Holi!',
    body: 'Colourful Holi songs picked for you. Press play and celebrate.',
    songKeywords: ['holi', 'rang', 'balam'],
  ),
  // ── Bangladesh / Bangla ──
  Occasion(
    id: 'pohela-boishakh',
    month: 4,
    day: 14,
    title: '🌸 Shubho Noboborsho!',
    body: 'Pohela Boishakh songs picked for your taste are waiting.',
    songKeywords: ['boishakh', 'noboborsho', 'rabindra', 'baul'],
  ),
  Occasion(
    id: 'language-day',
    month: 2,
    day: 21,
    windowDays: 1,
    title: '🖤 21 February',
    body: 'Songs of our language and martyrs, picked with respect.',
    songKeywords: ['ekushey', 'amar bhaiyer', 'bangla'],
  ),
  Occasion(
    id: 'independence-bd',
    month: 3,
    day: 26,
    windowDays: 1,
    title: '🇧🇩 Independence Day',
    body: 'Patriotic songs picked for your taste are waiting.',
    songKeywords: ['desh', 'bangladesh', 'shonar bangla'],
  ),
  Occasion(
    id: 'victory-bd',
    month: 12,
    day: 16,
    windowDays: 1,
    title: '🇧🇩 Victory Day',
    body: 'Celebrate Bijoy Dibosh with songs of our victory.',
    songKeywords: ['bijoy', 'desh', 'bangladesh'],
  ),
  // ── Family / love / friendship ──
  Occasion(
    id: 'valentine',
    month: 2,
    day: 14,
    windowDays: 2,
    title: '💝 Happy Valentine\'s Day!',
    body: 'Love songs picked for your taste — share one with someone special.',
    songKeywords: ['love', 'valobasha', 'premer', 'romantic'],
  ),
  Occasion(
    id: 'mothers-day',
    title: '💐 Happy Mother\'s Day!',
    body: 'Songs for Maa, picked for you. Send her one today.',
    songKeywords: ['maa', 'mother', 'mom'],
  ),
  Occasion(
    id: 'fathers-day',
    title: '👨 Happy Father\'s Day!',
    body: 'Songs for Baba, picked for you. Send him one today.',
    songKeywords: ['baba', 'father', 'dad'],
  ),
  Occasion(
    id: 'friendship-day',
    title: '🤝 Happy Friendship Day!',
    body: 'Songs for your best friend — share your favourite.',
    songKeywords: ['friend', 'bondhu', 'dost'],
  ),
];

/// Movable dates by occasion id (approximate; update yearly).
final _movableDates = <String, List<DateTime>>{
  'eid-fitr': [DateTime(2026, 3, 20), DateTime(2027, 3, 10)],
  'eid-adha': [DateTime(2026, 5, 27), DateTime(2027, 5, 17)],
  'ramadan': [DateTime(2026, 2, 18), DateTime(2027, 2, 8)],
  'durga-puja': [DateTime(2026, 10, 17), DateTime(2027, 10, 6)],
  'diwali': [DateTime(2026, 11, 8), DateTime(2027, 10, 28)],
  'holi': [DateTime(2026, 3, 4), DateTime(2027, 3, 22)],
  // Mother's Day: 2nd Sunday of May. Father's Day: 3rd Sunday of June.
  // Friendship Day: 1st Sunday of August.
  'mothers-day': [DateTime(2026, 5, 10), DateTime(2027, 5, 9)],
  'fathers-day': [DateTime(2026, 6, 21), DateTime(2027, 6, 20)],
  'friendship-day': [DateTime(2026, 8, 2), DateTime(2027, 8, 1)],
};

/// The occasion active right now, if any.
(Occasion, DateTime)? activeOccasion(DateTime now) {
  for (final occasion in occasions) {
    final withDates = Occasion(
      id: occasion.id,
      title: occasion.title,
      body: occasion.body,
      eveTitle: occasion.eveTitle,
      eveBody: occasion.eveBody,
      songKeywords: occasion.songKeywords,
      month: occasion.month,
      day: occasion.day,
      exactDates: _movableDates[occasion.id] ?? const [],
      windowDays: occasion.windowDays,
    );
    final date = withDates.activeDate(now);
    if (date != null) return (occasion, date);
  }
  return null;
}

/// The message to show for [occasion] on [date] at [now]:
/// (title, body, isEve). On the eve day the greeting variant wins;
/// `{year}` becomes the occasion year (New Year's Eve 2026 greets 2027).
(String, String, bool) occasionMessageFor(
    Occasion occasion, DateTime date, DateTime now) {
  final eveDay = DateTime(date.year, date.month, date.day)
      .subtract(const Duration(days: 1));
  final isEveDay = now.year == eveDay.year &&
      now.month == eveDay.month &&
      now.day == eveDay.day;
  String fill(String text) => text.replaceAll('{year}', '${date.year}');
  if (isEveDay && occasion.eveTitle != null && occasion.eveBody != null) {
    return (fill(occasion.eveTitle!), fill(occasion.eveBody!), true);
  }
  return (fill(occasion.title), fill(occasion.body), false);
}

/// True when [now] is inside the occasion window but before its eve
/// day — the greeting must not fire early ("tonight" on Dec 30 is
/// wrong); the scheduled eve notification covers it.
bool occasionMessageTooEarly(
    Occasion occasion, DateTime date, DateTime now) {
  if (occasion.eveTitle == null) return false;
  final eveStart = DateTime(date.year, date.month, date.day)
      .subtract(const Duration(days: 1));
  return now.isBefore(eveStart);
}

/// Next [count] upcoming occasions (date at/after today), soonest
/// first — used to schedule notifications ahead so they arrive even
/// if the app is not opened on the day.
List<(Occasion, DateTime)> upcomingOccasions(DateTime now,
    {int count = 3}) {
  final today = DateTime(now.year, now.month, now.day);
  final all = <(Occasion, DateTime)>[];
  for (final occasion in occasions) {
    final dates = <DateTime>[
      if (occasion.month != null && occasion.day != null) ...[
        DateTime(now.year, occasion.month!, occasion.day!),
        DateTime(now.year + 1, occasion.month!, occasion.day!),
      ],
      ...?_movableDates[occasion.id],
    ];
    for (final date in dates) {
      if (!date.isBefore(today)) all.add((occasion, date));
    }
  }
  all.sort((a, b) => a.$2.compareTo(b.$2));
  // One entry per occasion (its nearest date).
  final seen = <String>{};
  return [
    for (final entry in all)
      if (seen.add(entry.$1.id)) entry,
  ].take(count).toList();
}
