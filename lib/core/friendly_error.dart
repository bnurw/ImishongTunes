/// Never show raw technical errors (WASM/HTTP/URL/key) to users.
String friendlyError(Object? error) {
  final s = error.toString().toLowerCase();
  if (s.contains('http') || s.contains('network') || s.contains('socket') || s.contains('wasm')) {
    return 'Internet connection নেই। আবার চেষ্টা করুন।';
  }
  if (s.contains('timeout')) return 'সময় বেশি লাগছে। আবার চেষ্টা করুন।';
  return 'কিছু একটা সমস্যা হয়েছে। আবার চেষ্টা করুন।';
}
