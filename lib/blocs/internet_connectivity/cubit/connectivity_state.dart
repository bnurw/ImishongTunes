part of 'connectivity_cubit.dart';

/// [unknown] means "not measured yet" (or the platform check failed).
/// It must never be shown to the user as "no internet": consumers gate
/// only on [disconnected], which is a measured offline result.
enum ConnectivityState { unknown, connected, disconnected }
