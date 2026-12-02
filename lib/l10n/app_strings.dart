import '../services/settings_service.dart';

/// Lightweight bilingual UI helper (`en` default matching WordDown, `fr` optional).
class AppStrings {
  static bool get isFrench => SettingsService().uiLanguage == 'fr';

  static String t(String en, String fr) => isFrench ? fr : en;

  static String countWords(int count) =>
      isFrench ? '$count mot${count > 1 ? 's' : ''}' : '$count word${count == 1 ? '' : 's'}';

  static String reviewDueSubtitle(int dueCount) => isFrench
      ? 'Vous avez $dueCount mot${dueCount > 1 ? 's' : ''} à réviser.'
      : 'You have $dueCount word${dueCount == 1 ? '' : 's'} due for practice.';

  static String learnQueueSubtitle(int count) => isFrench
      ? 'Vous avez $count mot${count > 1 ? 's' : ''} dans votre file.'
      : 'You have $count word${count == 1 ? '' : 's'} in your queue.';
}
