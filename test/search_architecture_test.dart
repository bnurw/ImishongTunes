import 'package:Bloomee/core/search/fuzzy_index.dart';
import 'package:Bloomee/core/search/provider_router.dart';
import 'package:Bloomee/core/search/search_logic.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('typo suggestion trigger', () {
    test('20 low-relevance results still trigger Did you mean', () {
      expect(
        shouldSuggestTypo(resultCount: 20, topTextMatch: 0.5),
        isTrue,
      );
      final suggestion =
          FuzzyIndex(['Arijit Singh', 'Shreya Ghoshal']).suggest('arijit sing');
      expect(suggestion, 'Arijit Singh');
    });

    test('good top result does not trigger', () {
      expect(shouldSuggestTypo(resultCount: 20, topTextMatch: 1), isFalse);
    });

    test('few results trigger regardless of relevance', () {
      expect(shouldSuggestTypo(resultCount: 2, topTextMatch: 1), isTrue);
    });
  });

  group('circuit breaker', () {
    setUp(ProviderRouter.resetAll);

    test('3 empty results: no cooldown', () {
      final router = ProviderRouter(['ytmusic', 'ytvideo']);
      for (var i = 0; i < 3; i++) {
        router.recordEmpty('ytmusic');
      }
      expect(router.isAvailable('ytmusic'), isTrue);
      expect(router.allInCooldown, isFalse);
    });

    test('3 timeouts/exceptions: cooldown', () {
      final router = ProviderRouter(['ytmusic', 'ytvideo']);
      for (var i = 0; i < 3; i++) {
        router.recordFailure('ytmusic');
      }
      expect(router.isAvailable('ytmusic'), isFalse);
      expect(router.isAvailable('ytvideo'), isTrue);
    });

    test('all in cooldown: half-open probe of primary, success clears', () {
      final router = ProviderRouter(['ytmusic', 'ytvideo']);
      for (var i = 0; i < 3; i++) {
        router.recordFailure('ytmusic');
        router.recordFailure('ytvideo');
      }
      expect(router.allInCooldown, isTrue);
      expect(router.probeCandidate(), 'ytmusic');
      router.recordSuccess('ytmusic');
      expect(router.isAvailable('ytmusic'), isTrue);
      expect(router.allInCooldown, isFalse);
    });
  });

  group('fallback latency', () {
    test('fallback timeout is shorter than primary', () {
      expect(timeoutForProvider(0), const Duration(seconds: 4));
      expect(timeoutForProvider(1),
          lessThan(timeoutForProvider(0)));
    });
  });

  group('chart stale-while-revalidate', () {
    test('all chart plugins fail: cached chart returned', () async {
      final result = await staleWhileRevalidate<List<String>>(
        cached: const ['Top 100', 'Trending'],
        fetch: () async => throw Exception('plugin down'),
      );
      expect(result, ['Top 100', 'Trending']);
    });

    test('fresh chart wins over cache', () async {
      final result = await staleWhileRevalidate<List<String>>(
        cached: const ['Old'],
        fetch: () async => const ['New'],
      );
      expect(result, ['New']);
    });

    test('no cache and failure rethrows', () async {
      expect(
        () => staleWhileRevalidate<List<String>>(
          cached: null,
          fetch: () async => throw Exception('plugin down'),
        ),
        throwsException,
      );
    });
  });

  test('did-you-mean tap searches only the name, not the label', () {
    expect(cleanSuggestionQuery('Did you mean: Arijit Singh?'), 'Arijit Singh');
    expect(cleanSuggestionQuery('Arijit Singh'), 'Arijit Singh');
  });
}
