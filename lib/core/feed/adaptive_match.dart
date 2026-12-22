/// Self-learning match weights: user picks a replacement -> weights shift
/// toward signals that predicted the pick. Bounded, never self-modifying code.
class AdaptiveMatch {
  double titleWeight = 0.34;
  double artistWeight = 0.38;
  double durationWeight = 0.13;
  int picks = 0;

  void learn({required double titleSim, required double artistSim, required double durationSim}) {
    picks++;
    final rate = 0.05;
    titleWeight = (titleWeight + rate * (titleSim - titleWeight)).clamp(0.20, 0.50);
    artistWeight = (artistWeight + rate * (artistSim - artistWeight)).clamp(0.20, 0.50);
    durationWeight = (durationWeight + rate * (durationSim - durationWeight)).clamp(0.05, 0.25);
  }

  double score(double titleSim, double artistSim, double durationSim) {
    var s = titleSim * titleWeight + artistSim * artistWeight + durationSim * durationWeight;
    if (artistSim < 0.30 || titleSim < 0.40) s = s > 0.50 ? 0.50 : s;
    return s.clamp(0.0, 1.0);
  }
}
