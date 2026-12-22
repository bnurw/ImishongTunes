import 'dart:math';
class Reranker {
  static double historyBoost(int playCount, double recencyDecay) =>
      min(1.0, log(1 + playCount) / 3) * recencyDecay;
  static double finalScore({required double textMatch, required double taste,
      required double history, required double langBoost}) =>
      0.50 * textMatch + 0.20 * taste + 0.15 * history + 0.15 * langBoost;
}
