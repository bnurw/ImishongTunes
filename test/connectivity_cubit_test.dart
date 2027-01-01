import 'dart:async';

import 'package:Bloomee/blocs/internet_connectivity/cubit/connectivity_cubit.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';

// Search false "No Internet Connection!" (Nur, 2026-12-27): the cubit
// started disconnected and only listened for changes, so a network
// that never changed after launch never produced an event. Written,
// NOT RUN in the staging round; CI/device proof after push.

Future<void> settle() =>
    Future<void>.delayed(const Duration(milliseconds: 10));

void main() {
  group('ConnectivityCubit.stateFor', () {
    test('any transport other than none is connected', () {
      for (final result in [
        ConnectivityResult.wifi,
        ConnectivityResult.mobile,
        ConnectivityResult.ethernet,
        ConnectivityResult.vpn,
        ConnectivityResult.bluetooth,
        ConnectivityResult.other,
      ]) {
        expect(ConnectivityCubit.stateFor([result]),
            ConnectivityState.connected,
            reason: '$result');
      }
      expect(
          ConnectivityCubit.stateFor(
              [ConnectivityResult.none, ConnectivityResult.wifi]),
          ConnectivityState.connected);
    });

    test('none only is disconnected, empty is unknown', () {
      expect(ConnectivityCubit.stateFor([ConnectivityResult.none]),
          ConnectivityState.disconnected);
      expect(ConnectivityCubit.stateFor(const []),
          ConnectivityState.unknown);
    });
  });

  group('ConnectivityCubit', () {
    late StreamController<List<ConnectivityResult>> changes;

    setUp(() {
      changes = StreamController<List<ConnectivityResult>>();
    });

    tearDown(() async {
      await changes.close();
    });

    ConnectivityCubit build({
      required Future<List<ConnectivityResult>> Function() check,
    }) {
      final cubit =
          ConnectivityCubit(check: check, changes: () => changes.stream);
      addTearDown(cubit.close);
      return cubit;
    }

    test('starts unknown, initial check connects without a stream event',
        () async {
      final cubit = build(check: () async => [ConnectivityResult.wifi]);
      expect(cubit.state, ConnectivityState.unknown);
      await settle();
      expect(cubit.state, ConnectivityState.connected);
    });

    test('initial check offline is disconnected', () async {
      final cubit = build(check: () async => [ConnectivityResult.none]);
      await settle();
      expect(cubit.state, ConnectivityState.disconnected);
    });

    test('initial check failure stays unknown, never claims offline',
        () async {
      final cubit = build(check: () async => throw StateError('no plugin'));
      await settle();
      expect(cubit.state, ConnectivityState.unknown);
    });

    test('stream event wins over a stale initial check result', () async {
      final pending = Completer<List<ConnectivityResult>>();
      final cubit = build(check: () => pending.future);
      changes.add([ConnectivityResult.none]);
      await settle();
      expect(cubit.state, ConnectivityState.disconnected);
      pending.complete([ConnectivityResult.wifi]);
      await settle();
      expect(cubit.state, ConnectivityState.disconnected);
    });

    test('stream reconnect and drop are tracked', () async {
      final cubit = build(check: () async => [ConnectivityResult.none]);
      await settle();
      expect(cubit.state, ConnectivityState.disconnected);
      changes.add([ConnectivityResult.mobile]);
      await settle();
      expect(cubit.state, ConnectivityState.connected);
      changes.add([ConnectivityResult.none]);
      await settle();
      expect(cubit.state, ConnectivityState.disconnected);
    });

    // Second round (Nur, 2027-01-01): a [none] measurement with no
    // correcting stream event must not pin the app offline forever.
    test('refresh recovers after a stale none, no stream event',
        () async {
      var online = false;
      final cubit = build(
          check: () async => online
              ? [ConnectivityResult.wifi]
              : [ConnectivityResult.none]);
      await settle();
      expect(cubit.state, ConnectivityState.disconnected);
      online = true;
      await cubit.refresh();
      expect(cubit.state, ConnectivityState.connected);
    });

    test('auto-recheck recovers while disconnected, no stream event',
        () async {
      var online = false;
      final cubit = ConnectivityCubit(
        check: () async => online
            ? [ConnectivityResult.wifi]
            : [ConnectivityResult.none],
        changes: () => changes.stream,
        recheckInterval: const Duration(milliseconds: 20),
      );
      addTearDown(cubit.close);
      await settle();
      expect(cubit.state, ConnectivityState.disconnected);
      online = true;
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(cubit.state, ConnectivityState.connected);
    });

    test('stream error fails open to unknown', () async {
      final cubit = build(check: () async => [ConnectivityResult.none]);
      await settle();
      expect(cubit.state, ConnectivityState.disconnected);
      changes.addError(StateError('stream died'));
      await settle();
      expect(cubit.state, ConnectivityState.unknown);
    });
  });
}
