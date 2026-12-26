import 'package:Bloomee/l10n/app_localizations.dart';

/// Never show raw technical errors (WASM/HTTP/URL/key) to users.
///
/// Pass [l10n] wherever a BuildContext is available so the message follows
/// the selected language. Without it (no-context callers) the English
/// default text is used -- never a hardcoded non-English string.
String friendlyError(Object? error, [AppLocalizations? l10n]) {
  final s = error.toString().toLowerCase();
  if (s.contains('http') ||
      s.contains('network') ||
      s.contains('socket') ||
      s.contains('wasm')) {
    return l10n?.errorNoInternetTryAgain ??
        'No internet connection. Please try again.';
  }
  if (s.contains('timeout')) {
    return l10n?.errorTimeoutTryAgain ??
        'This is taking too long. Please try again.';
  }
  return l10n?.errorGenericTryAgain ??
      'Something went wrong. Please try again.';
}
