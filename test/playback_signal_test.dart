import 'package:Bloomee/core/intelligence/content_classifier.dart';
import 'package:Bloomee/core/intelligence/parsed_track.dart';
import 'package:Bloomee/core/intelligence/playback_signal_tracker.dart';
import 'package:flutter_test/flutter_test.dart';

void listen(PlaybackSignalTracker t, int seconds) {
  for (var i = 0; i < seconds; i++) {
    t.onPlayed(1);
  }
}

void main() {
  test('drag 0:20 to 3:30 is not completePlay', () {
    final t = PlaybackSignalTracker(durationSec: 240);
    listen(t, 20);
    t.onSeekEnd(fromSec: 20, toSec: 210, listenedAfterSec: 30);
    listen(t, 30);
    expect(t.finalize().signal, isNot(PlaybackSignal.completePlay));
  });
  test('intro skip then 2 min is skipIntro not earlySkip', () {
    final t = PlaybackSignalTracker(durationSec: 240);
    t.onSeekEnd(fromSec: 0, toSec: 45, listenedAfterSec: 120);
    listen(t, 120);
    // ratio 0.5: not complete, valid intro skip wins over early skip
    expect(t.finalize().signal, PlaybackSignal.skipIntro);
  });
  test('rewind 2:00 to 1:10 + 20s is rewindReplay', () {
    final t = PlaybackSignalTracker(durationSec: 240);
    listen(t, 60);
    t.onSeekEnd(fromSec: 120, toSec: 70, listenedAfterSec: 20);
    listen(t, 20);
    expect(t.finalize().signal, PlaybackSignal.rewindReplay);
  });
  test('Flute BGM short tune rules', () {
    final parsed = ContentClassifier.classify(title: 'Flute BGM', durationSec: 15);
    expect(parsed.contentType, ContentType.shortTune);
    expect(parsed.canSuppress, isFalse);
    final t = PlaybackSignalTracker(durationSec: 15);
    // 2s seek is NOT micro for a 15s tune (threshold clamps to 2.0, jump 3)
    t.onSeekEnd(fromSec: 1, toSec: 4, listenedAfterSec: 5);
    expect(t.forwardSeekCount, 1);
    listen(t, 12); // 80%: below 85% short complete bar
    expect(t.finalize().signal, isNot(PlaybackSignal.completePlay));
    t.onRepeat();
    final r = t.finalize();
    expect(r.signal, PlaybackSignal.repeatPlay);
    expect(r.weight, 0.95);
  });
  test('2+ forward seeks, 30% listened = scrubAndSkip', () {
    final t = PlaybackSignalTracker(durationSec: 240);
    listen(t, 72);
    t.onSeekEnd(fromSec: 30, toSec: 100, listenedAfterSec: 5);
    t.onSeekEnd(fromSec: 100, toSec: 200, listenedAfterSec: 2);
    expect(t.finalize().signal, PlaybackSignal.scrubAndSkip);
  });
}
