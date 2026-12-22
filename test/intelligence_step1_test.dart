import 'package:Bloomee/core/intelligence/content_classifier.dart';
import 'package:Bloomee/core/intelligence/event_queue.dart';
import 'package:Bloomee/core/intelligence/global_config.dart';
import 'package:Bloomee/core/intelligence/personal_lens.dart';
import 'package:Bloomee/core/intelligence/not_interested.dart';
import 'package:Bloomee/core/intelligence/feedback_prompt.dart';
import 'package:Bloomee/core/intelligence/parsed_track.dart';
import 'package:Bloomee/core/intelligence/title_cleaner.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('golden classifier', () {
    test('FOMO Dhanush verified split', () {
      final p = ContentClassifier.classify(
          title: 'FOMO - Dhanush', durationSec: 210, knownArtists: ['Dhanush']);
      expect(p.cleanTitle, 'FOMO');
      expect(p.artists, ['Dhanush']);
      expect(p.contentType, ContentType.track);
    });
    test('Tum Hi Ho movie extracted', () {
      final p = ContentClassifier.classify(
          title: 'Tum Hi Ho (From "Aashiqui 2") Official Video', durationSec: 262);
      expect(p.movie, 'Aashiqui 2');
      expect(p.cleanTitle.contains('Official'), isFalse);
    });
    test('45 min jukebox suppressible', () {
      final p = ContentClassifier.classify(
          title: 'Non-Stop Jukebox 2024', durationSec: 2700);
      expect(p.contentType, ContentType.jukebox);
      expect(p.canSuppress, isTrue);
    });
    test('long qawwali not suppressed (confidence gate)', () {
      final p = ContentClassifier.classify(
          title: 'Qawwali Live Mehfil', durationSec: 20 * 60);
      expect(p.canSuppress, isFalse);
    });
    test('short under 45s', () {
      expect(ContentClassifier.classify(title: 'clip', durationSec: 30).contentType,
          ContentType.short);
    });
    test('Topic channel high confidence track + artist', () {
      final p = ContentClassifier.classify(
          title: 'Some Song', channel: 'Arijit Singh - Topic', durationSec: 2000);
      expect(p.contentType, ContentType.track);
      expect(p.artists, ['Arijit Singh']);
      expect(p.confidence, greaterThan(0.9));
    });
    test('unverified split not trusted', () {
      final p = ContentClassifier.classify(
          title: 'Unknown - Thing', durationSec: 200);
      expect(p.artists, isEmpty);
    });
    test('versions detected', () {
      expect(TitleCleaner.clean('Song Slowed + Reverb').version, TrackVersion.slowed);
      expect(TitleCleaner.clean('Song Lofi').version, TrackVersion.lofi);
      expect(TitleCleaner.clean('Song Remix').version, TrackVersion.remix);
    });
    test('Bangla language', () {
      expect(TitleCleaner.detectLanguage('ভালোবাসা'), 'bn');
    });
  });

  group('event queue', () {
    test('opt-out queues nothing', () {
      final q = EventQueue(enabled: false);
      q.add(LearningEvent(type: 'search_click'));
      expect(q.length, 0);
    });
    test('90-day retention prunes old', () {
      final q = EventQueue();
      q.add(LearningEvent(
          type: 'early_skip',
          timestamp: DateTime.now().subtract(const Duration(days: 91))));
      expect(q.length, 0);
    });
    test('FIFO cap', () {
      final q = EventQueue();
      for (var i = 0; i < EventQueue.maxEvents + 5; i++) {
        q.add(LearningEvent(type: 'search_click', selectedId: '$i'));
      }
      expect(q.length, EventQueue.maxEvents);
      expect(q.events.first.selectedId, '5');
    });
    test('no PII fields, round trip', () {
      final q = EventQueue();
      q.add(LearningEvent(type: 'did_you_mean_tap', normalizedQuery: 'arijit sing'));
      final raw = q.encode();
      expect(raw.contains('user'), isFalse);
      expect(EventQueue.decode(raw).length, 1);
      expect(EventQueue.decode('not json').length, 0);
    });
  });

  group('global config', () {
    test('schema mismatch rejected, keep last known good', () {
      expect(GlobalConfig.tryParse({'schemaVersion': 99}), isNull);
      final good = GlobalConfig.tryParse(
          {'schemaVersion': 1, 'version': 3, 'unknownField': true});
      expect(good?.version, 3);
    });
    test('killSwitch stops learning, safe default', () {
      final killed = GlobalConfig.tryParse(
          {'schemaVersion': 1, 'version': 4, 'killSwitch': true})!;
      expect(killed.learningEnabled, isFalse);
      expect(GlobalConfig.resolve(killed, const GlobalConfig(version: 3)),
          GlobalConfig.safeDefault);
    });
  });

  group('personal lens + graph config', () {
    test('cold start global-heavy, regular personal-heavy', () {
      final (g0, p0) = PersonalLens.weights(historyCount: 0);
      expect(g0, closeTo(0.8, 0.001));
      expect(p0, closeTo(0.2, 0.001));
      final (g, p) = PersonalLens.weights(historyCount: 500);
      expect(g, closeTo(0.4, 0.001));
      expect(p, closeTo(0.6, 0.001));
    });
    test('night slow morning energetic', () {
      expect(PersonalLens.energyForHour(23), lessThan(0.5));
      expect(PersonalLens.energyForHour(8), greaterThan(0.5));
    });
    test('live performance classified live, original kept', () {
      final parsed = ContentClassifier.classify(
          title: 'Song Live Performance Official Video', durationSec: 300);
      expect(parsed.contentType, ContentType.live);
      expect(parsed.originalTitle, contains('Official Video'));
      expect(parsed.canSuppress, isFalse);
    });
    test('graph fields parse, unknown ignored', () {
      final c = GlobalConfig.tryParse({
        'schemaVersion': 1,
        'version': 2,
        'trendingTerms': ['FOMO'],
        'coPlayEdges': {'a': ['b']},
        'relatedArtists': {'x': ['y']},
        'nonMusicChannelIds': ['c1'],
        'futureField': 123,
      })!;
      expect(c.trendingTerms, ['FOMO']);
      expect(c.coPlayEdges['a'], ['b']);
      expect(c.relatedArtists['x'], ['y']);
    });
  });

  group('not interested + feedback', () {
    test('three scopes, artist soft only', () {
      final store = NotInterestedStore();
      store.add(const HiddenItem(NotInterestedScope.video, 'v1', 'Song'));
      store.add(HiddenItem(NotInterestedScope.song,
          NotInterestedStore.signature('FOMO', 'Dhanush'), 'FOMO'));
      store.add(const HiddenItem(
          NotInterestedScope.artist, 'dhanush', 'Dhanush'));
      expect(store.isHidden(videoId: 'v1', cleanTitle: 'X', primaryArtist: 'Y'), isTrue);
      expect(store.isHidden(videoId: 'v2', cleanTitle: 'FOMO', primaryArtist: 'Dhanush'), isTrue);
      expect(store.isHidden(videoId: 'v3', cleanTitle: 'Other', primaryArtist: 'Dhanush'), isFalse);
      expect(store.artistPenalty('Dhanush'), 0.25);
      final restored = NotInterestedStore.decode(store.encode());
      expect(restored.items.length, 3);
    });
    test('feedback gate doubt-driven, per-context cooldown', () {
      final gate = FeedbackPromptGate();
      // Confident result: never ask.
      expect(gate.shouldShow(context: 'search', uncertain: false), isFalse);
      // Uncertain: ask, then same context cools down...
      expect(gate.shouldShow(context: 'did_you_mean', uncertain: true), isTrue);
      gate.markShown('did_you_mean');
      expect(gate.shouldShow(context: 'did_you_mean', uncertain: true), isFalse);
      // ...but a different doubt may still ask.
      expect(gate.shouldShow(context: 'smart_replace', uncertain: true), isTrue);
    });
  });
}
