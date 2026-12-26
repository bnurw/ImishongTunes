import 'package:Bloomee/blocs/settings_cubit/cubit/settings_cubit.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('auto-save lyrics defaults ON for new users', () {
    expect(SettingsInitial().autoSaveLyrics, isTrue);
  });
}
