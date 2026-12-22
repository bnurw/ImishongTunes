class FuzzyIndex {
  final List<String> _terms;
  FuzzyIndex(this._terms);
  String? suggest(String query) {
    String? best; var bestDist = 3;
    for (final t in _terms) {
      final d = _levenshtein(query.toLowerCase(), t.toLowerCase());
      if (d < bestDist) { bestDist = d; best = t; }
    }
    return bestDist <= 2 ? best : null;
  }
  int _levenshtein(String a, String b) {
    final dp = List.generate(a.length + 1, (i) => List.filled(b.length + 1, 0));
    for (var i = 0; i <= a.length; i++) dp[i][0] = i;
    for (var j = 0; j <= b.length; j++) dp[0][j] = j;
    for (var i = 1; i <= a.length; i++) {
      for (var j = 1; j <= b.length; j++) {
        dp[i][j] = [dp[i-1][j]+1, dp[i][j-1]+1, dp[i-1][j-1]+(a[i-1]==b[j-1]?0:1)]
            .reduce((x,y)=>x<y?x:y);
      }
    }
    return dp[a.length][b.length];
  }
}
