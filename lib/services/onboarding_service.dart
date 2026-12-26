import 'package:Bloomee/core/constants/setting_keys.dart';
import 'package:Bloomee/services/db/dao/settings_dao.dart';

class OnboardingService {
  static bool _onboardingDone = false;
  static bool _loginGateDone = false;

  static bool get onboardingDone => _onboardingDone;

  /// First-interface login page answered (sign-in or guest).
  static bool get loginGateDone => _loginGateDone;

  static Future<void> checkAndCacheDone(SettingsDAO settingsDao) async {
    _onboardingDone =
        await settingsDao.getSettingBool(SettingKeys.appSetupCompleted) ??
            false;
  }

  static Future<void> checkAndCacheLoginGate(SettingsDAO settingsDao) async {
    _loginGateDone =
        await settingsDao.getSettingBool(SettingKeys.loginGateCompleted) ??
            false;
  }

  static Future<void> markLoginGateDone(SettingsDAO settingsDao) async {
    await settingsDao.putSettingBool(SettingKeys.loginGateCompleted, true);
    _loginGateDone = true;
  }

  static Future<void> markDone(SettingsDAO settingsDao) async {
    await settingsDao.putSettingBool(SettingKeys.appSetupCompleted, true);
    _onboardingDone = true;
  }
}
