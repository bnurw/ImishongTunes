class LanguageDetector {
  static final _bangla = RegExp(r'[\u0980-\u09FF]');
  static const _banglish = ['gaan','bangla','koster','valobasha','premer','mon','bhalobasha'];
  static bool isBangla(String q) =>
      _bangla.hasMatch(q) || _banglish.any((w) => q.toLowerCase().contains(w));
  static double boost(String query, String title) =>
      isBangla(query) && _bangla.hasMatch(title) ? 0.15 : 0.0;
}
