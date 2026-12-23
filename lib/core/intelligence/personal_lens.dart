/// Personal Lens dynamic blend: cold-start leans on global/chart signals,
/// regular users gradually lean on their own taste/history/time.
class PersonalLens {
  /// (wGlobal, wPersonal) from how much listening history exists.
  static (double, double) weights({required int historyCount}) {
    // 0 history -> 0.80/0.20; ~200 plays -> 0.40/0.60, smooth in between.
    final t = (historyCount / 200).clamp(0.0, 1.0);
    final wGlobal = 0.80 - 0.40 * t;
    return (wGlobal, 1 - wGlobal);
  }

  static double finalScore({
    required double relevance,
    required double global,
    required double personal,
    required int historyCount,
  }) {
    final (wGlobal, wPersonal) = weights(historyCount: historyCount);
    return relevance + wGlobal * global + wPersonal * personal;
  }

  /// Three-profile blend (Step 2): long-term taste is the base,
  /// short-term interest tilts it, session interest tilts it most
  /// for right now — without rewriting long-term taste.
  static double blendedAffinity({
    required double longTerm,
    required double shortTerm,
    required double session,
  }) =>
      longTerm + 0.5 * shortTerm + 0.75 * session;

  /// Time-of-day mood hint: night slow, morning energetic (0..1 energy).
  static double energyForHour(int hour) {
    if (hour >= 22 || hour < 5) return 0.25;
    if (hour >= 5 && hour < 11) return 0.8;
    if (hour >= 11 && hour < 17) return 0.65;
    return 0.5;
  }
}
