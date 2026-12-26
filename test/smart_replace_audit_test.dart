// Written 2026-12-26, NOT RUN (Nur tests himself).
//
// Smart Replace identity gates, owner decision 2026-12-26 ("B"):
// an 80% candidate is NOT automatically safe. Auto acceptance needs
// identity+version verification; suspect identity alone is
// insufficient without exact normalized title+artist and the same
// version tag set; duration unknown/mismatch blocks auto-persist
// and early accept (both need strong identity). Manual dialog pick
// is unchanged (user choice, different version labelled) and is not
// covered here -- it has no gate to test.
import 'package:Bloomee/core/feed/track_candidate.dart';
import 'package:Bloomee/services/meta_resolver/smart_track_replacement_service.dart';
import 'package:flutter_test/flutter_test.dart';

int _seq = 0;

/// Distinct track ids by default: duplicateMatch treats a shared
/// track id as strong identity, which would mask the duration
/// rules under test. Pass [id] only to exercise that path.
TrackCandidate c(
  String title, {
  int? sec,
  String artist = 'Bobby Helms',
  String? id,
}) =>
    TrackCandidate(
      trackId: id ?? 't${_seq++}',
      title: title,
      primaryArtist: artist,
      duration: sec == null ? null : Duration(seconds: sec),
    );

bool auto(double confidence, DuplicateMatch identity,
        {bool verified = false}) =>
    SmartTrackReplacementService.isAutoAcceptable(
      confidence: confidence,
      identity: identity,
      exactIdentityVerified: verified,
    );

bool early(double confidence, DuplicateMatch identity) =>
    SmartTrackReplacementService.isEarlyAcceptable(
      confidence: confidence,
      identity: identity,
    );

bool persist(double confidence, DuplicateMatch identity) =>
    SmartTrackReplacementService.isPersistable(
      confidence: confidence,
      identity: identity,
    );

void main() {
  group('duplicateMatch identity', () {
    test('remix is distinct from original', () {
      expect(duplicateMatch(c('Jingle Bell Rock', sec: 129),
          c('Jingle Bell Rock (Remix)', sec: 129)), DuplicateMatch.distinct);
    });
    test('live is distinct from original', () {
      expect(duplicateMatch(c('Jingle Bell Rock', sec: 129),
          c('Jingle Bell Rock (Live)', sec: 129)), DuplicateMatch.distinct);
    });
    test('same title/artist/duration is strong', () {
      expect(duplicateMatch(c('Jingle Bell Rock', sec: 129),
          c('Jingle Bell Rock', sec: 130)), DuplicateMatch.strong);
    });
    test('same version on both sides can be strong', () {
      expect(duplicateMatch(c('Jingle Bell Rock (Remix)', sec: 129),
          c('Jingle Bell Rock (Remix)', sec: 129)), DuplicateMatch.strong);
    });
    test('missing duration is suspect, never strong', () {
      expect(duplicateMatch(c('Jingle Bell Rock', sec: 129),
          c('Jingle Bell Rock')), DuplicateMatch.suspect);
    });
    test('duration mismatch is distinct, never strong', () {
      expect(duplicateMatch(c('Jingle Bell Rock', sec: 129),
          c('Jingle Bell Rock', sec: 180)), DuplicateMatch.distinct);
    });
  });

  group('hasExactIdentity (additional verification for suspect)', () {
    bool exact(TrackCandidate a, TrackCandidate b) =>
        SmartTrackReplacementService.hasExactIdentity(a, b);

    test('exact normalized title+artist, plain version both sides', () {
      expect(exact(c('Jingle Bell Rock'), c('jingle bell rock!')), isTrue);
    });
    test('official-video label is not a version difference', () {
      expect(
          exact(c('Jingle Bell Rock'),
              c('Jingle Bell Rock (Official Video)')),
          isTrue);
    });
    test('same version tag set verifies', () {
      expect(
          exact(c('Jingle Bell Rock (Remix)'),
              c('Jingle Bell Rock - Remix')),
          isTrue);
    });
    test('plain vs remix never verifies', () {
      expect(exact(c('Jingle Bell Rock'), c('Jingle Bell Rock (Remix)')),
          isFalse);
    });
    test('remix vs live never verifies', () {
      expect(
          exact(c('Jingle Bell Rock (Remix)'),
              c('Jingle Bell Rock (Live)')),
          isFalse);
    });
    test('different title never verifies', () {
      expect(exact(c('Jingle Bell Rock'), c('Jingle Bells')), isFalse);
    });
    test('different artist never verifies', () {
      expect(
          exact(c('Jingle Bell Rock'),
              c('Jingle Bell Rock', artist: 'Someone Else')),
          isFalse);
    });
    test('featured-artist suffix does not change primary artist', () {
      expect(
          exact(c('Jingle Bell Rock'),
              c('Jingle Bell Rock', artist: 'Bobby Helms feat. Guest')),
          isTrue);
    });
    test('empty artist never verifies', () {
      expect(
          exact(c('Jingle Bell Rock', artist: ''),
              c('Jingle Bell Rock', artist: '')),
          isFalse);
    });
  });

  group('isAutoAcceptable: 80% alone is not safe', () {
    test('strong at 80% auto-accepts', () {
      expect(auto(0.80, DuplicateMatch.strong), isTrue);
    });
    test('suspect at 80% with exact verification auto-accepts', () {
      expect(auto(0.80, DuplicateMatch.suspect, verified: true), isTrue);
    });
    test('suspect at 80% without verification does not', () {
      expect(auto(0.80, DuplicateMatch.suspect), isFalse);
    });
    test('suspect at 99% without verification still does not', () {
      expect(auto(0.99, DuplicateMatch.suspect), isFalse);
    });
    test('distinct never auto-accepts, even verified at 99%', () {
      expect(auto(0.99, DuplicateMatch.distinct, verified: true), isFalse);
    });
    test('below 80% never auto-accepts, even strong/verified', () {
      expect(auto(0.79, DuplicateMatch.strong), isFalse);
      expect(auto(0.79, DuplicateMatch.suspect, verified: true), isFalse);
    });
  });

  group('isEarlyAcceptable: 92% only with strong identity', () {
    test('strong at 92% early-accepts (search may stop)', () {
      expect(early(0.92, DuplicateMatch.strong), isTrue);
    });
    test('suspect at 92% does not early-accept (search continues)', () {
      expect(early(0.92, DuplicateMatch.suspect), isFalse);
    });
    test('suspect at 99% still does not early-accept', () {
      expect(early(0.99, DuplicateMatch.suspect), isFalse);
    });
    test('distinct at 99% does not early-accept', () {
      expect(early(0.99, DuplicateMatch.distinct), isFalse);
    });
    test('strong below 92% does not early-accept', () {
      expect(early(0.919, DuplicateMatch.strong), isFalse);
    });
  });

  group('isPersistable: >=90% AND strong identity', () {
    test('strong at 90% persists', () {
      expect(persist(0.90, DuplicateMatch.strong), isTrue);
    });
    test('suspect at 99% never persists (duration unknown blocks)', () {
      expect(persist(0.99, DuplicateMatch.suspect), isFalse);
    });
    test('distinct at 99% never persists', () {
      expect(persist(0.99, DuplicateMatch.distinct), isFalse);
    });
    test('strong below 90% does not persist', () {
      expect(persist(0.899, DuplicateMatch.strong), isFalse);
    });
  });

  group('threshold constants', () {
    test('auto/early/persist thresholds are 80/92/90', () {
      expect(SmartTrackReplacementService.autoMinConfidence, 0.8);
      expect(SmartTrackReplacementService.earlyAcceptMinConfidence, 0.92);
      expect(SmartTrackReplacementService.persistMinConfidence, 0.9);
    });
  });
}
