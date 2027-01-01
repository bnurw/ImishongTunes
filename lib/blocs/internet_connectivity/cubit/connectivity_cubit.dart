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
/// Second round (Nur, 2027-01-01): the signboard came back. With the
/// first fix in place that can only mean a measurement really did
/// return `[none]` — e.g. the initial check ran while the network
/// was still coming up / switching — and then no stream event ever
/// corrected it, because the stream is not guaranteed to fire on
/// every device/ROM. A single measurement plus a maybe-stream can
/// still pin the app on a stale `disconnected` forever. So while
/// the state is not connected, the cubit now re-measures on a slow
/// timer, and [refresh] lets the UI (Search Retry) force a fresh
/// measurement immediately.
///
/// Fail-open: if the platform check or the stream errors, the state
/// stays/goes [ConnectivityState.unknown] instead of claiming the
/// user is offline. The real network call then succeeds, or fails
/// with its own honest error.
class ConnectivityCubit extends Cubit<ConnectivityState> {
  StreamSubscription<List<ConnectivityResult>>? _subscription;
  Timer? _recheckTimer;
  int _streamEventCount = 0;
  bool _measuring = false;

  final ConnectivityCheck _check;

  /// How often to re-measure while not connected. A platform call
  /// every few seconds only while offline/unknown; cancelled as
  /// soon as a measurement or stream event says connected.
  final Duration recheckInterval;

  ConnectivityCubit({
    ConnectivityCheck? check,
    ConnectivityChanges? changes,
    this.recheckInterval = const Duration(seconds: 8),
  })  : _check = check ?? (() => Connectivity().checkConnectivity()),
        super(ConnectivityState.unknown) {
    final connectivity = Connectivity();
    _subscription =
        (changes ?? () => connectivity.onConnectivityChanged)().listen(
      (event) {
        _streamEventCount++;
        _apply(event);
      },
      onError: (Object e) {
        log('Connectivity stream error: $e', name: 'ConnectivityCubit');
        // The stream is dead, so the last measured state can no
        // longer be trusted either way. Unknown fails open instead
        // of pinning the app on a stale "disconnected", and the
        // recheck timer keeps measuring without the stream.
        if (!isClosed && state != ConnectivityState.unknown) {
          emit(ConnectivityState.unknown);
        }
        _scheduleRecheck();
      },
    );
    unawaited(refresh());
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

  /// Force a fresh platform measurement now (Search Retry button,
  /// recheck timer, initial check). A stream event that arrives
  /// while the measurement is in flight is newer, so the stale
  /// result never overwrites it. Concurrent calls collapse into
  /// the one already running.
  Future<void> refresh() async {
    if (_measuring || isClosed) return;
    _measuring = true;
    final eventsAtStart = _streamEventCount;
    try {
      final results = await _check();
      if (_streamEventCount != eventsAtStart) return;
      _apply(results);
    } catch (e) {
      log('Connectivity check failed: $e', name: 'ConnectivityCubit');
      // Stay/go unknown (fail open); do not claim "no internet".
      // Keep re-measuring: a later check may succeed.
      _scheduleRecheck();
    } finally {
      _measuring = false;
    }
  }

  void _apply(List<ConnectivityResult> results) {
    if (isClosed) return;
    final next = stateFor(results);
    log('Connectivity: $results -> $next', name: 'ConnectivityCubit');
    if (next != state) emit(next);
    if (next == ConnectivityState.connected) {
      _recheckTimer?.cancel();
      _recheckTimer = null;
    } else {
      // Disconnected (or empty/unknown): never trust this forever.
      // If the stream misses the reconnect, the timer catches it.
      _scheduleRecheck();
    }
  }

  void _scheduleRecheck() {
    if (isClosed) return;
    _recheckTimer?.cancel();
    _recheckTimer = Timer(recheckInterval, () => unawaited(refresh()));
  }

  @override
  Future<void> close() {
    _recheckTimer?.cancel();
    _subscription?.cancel();
    return super.close();
  }
}
