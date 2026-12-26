import 'dart:async';
import 'dart:developer';
import 'package:bloc/bloc.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
part 'connectivity_state.dart';

typedef ConnectivityCheck = Future<List<ConnectivityResult>> Function();
typedef ConnectivityChanges = Stream<List<ConnectivityResult>> Function();

/// Tracks whether the device has a network connection.
///
/// The state starts [ConnectivityState.unknown] and is measured right
/// away with `checkConnectivity()`, then kept current by the change
/// stream. It used to start `disconnected` and rely on the stream
/// alone: `onConnectivityChanged` only fires when connectivity
/// *changes*, so on a phone whose network never changed after launch
/// no event ever arrived and Search stayed on "No Internet
/// Connection!" for the whole session (Nur, 2026-12-27) even though
/// Home was loading songs fine. Downloads were blocked the same way.
///
/// Fail-open: if the platform check or the stream errors, the state
/// stays/goes [ConnectivityState.unknown] instead of claiming the
/// user is offline. The real network call then succeeds, or fails
/// with its own honest error.
class ConnectivityCubit extends Cubit<ConnectivityState> {
  StreamSubscription<List<ConnectivityResult>>? _subscription;
  bool _sawStreamEvent = false;

  ConnectivityCubit({ConnectivityCheck? check, ConnectivityChanges? changes})
      : super(ConnectivityState.unknown) {
    final connectivity = Connectivity();
    _subscription =
        (changes ?? () => connectivity.onConnectivityChanged)().listen(
      (event) {
        _sawStreamEvent = true;
        _apply(event);
      },
      onError: (Object e) {
        log('Connectivity stream error: $e', name: 'ConnectivityCubit');
        // The stream is dead, so the last measured state can no
        // longer be trusted either way. Unknown fails open instead
        // of pinning the app on a stale "disconnected".
        if (!isClosed && state != ConnectivityState.unknown) {
          emit(ConnectivityState.unknown);
        }
      },
    );
    unawaited(_checkInitial(check ?? connectivity.checkConnectivity));
  }

  /// Any transport other than `none` counts as connected (wifi,
  /// mobile, ethernet, vpn, bluetooth, other, ...), matching
  /// `AnnouncementDelivery._isOnline`. An empty result carries no
  /// information, so it stays [ConnectivityState.unknown].
  static ConnectivityState stateFor(List<ConnectivityResult> results) {
    if (results.isEmpty) return ConnectivityState.unknown;
    return results.any((r) => r != ConnectivityResult.none)
        ? ConnectivityState.connected
        : ConnectivityState.disconnected;
  }

  Future<void> _checkInitial(ConnectivityCheck check) async {
    try {
      final results = await check();
      // A stream event that arrived while the check was in flight is
      // newer than the check result; never let the stale initial
      // result overwrite it.
      if (_sawStreamEvent) return;
      _apply(results);
    } catch (e) {
      log('Connectivity initial check failed: $e',
          name: 'ConnectivityCubit');
      // Stay unknown (fail open); do not claim "no internet".
    }
  }

  void _apply(List<ConnectivityResult> results) {
    if (isClosed) return;
    final next = stateFor(results);
    log('Connectivity: $results -> $next', name: 'ConnectivityCubit');
    if (next != state) emit(next);
  }

  @override
  Future<void> close() {
    _subscription?.cancel();
    return super.close();
  }
}
