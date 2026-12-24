abstract final class Env {
  static const appName = 'SJ E-Learning';

  /// Shown in Settings. A test checks it matches the version in pubspec.yaml.
  static const appVersion = '0.1.2+10';
  static const storeUrl =
      'https://play.google.com/store/apps/details?id=in.sjacademy.quiz_arena';
  static const privacyUrl = 'https://sj-academy-hazel.vercel.app/privacy';
  static const supabaseUrl = String.fromEnvironment('SUPABASE_URL');
  static const supabaseKey = String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY');
  static const googleWebClientId = String.fromEnvironment(
    'GOOGLE_WEB_CLIENT_ID',
  );
  static const googleIosClientId = String.fromEnvironment(
    'GOOGLE_IOS_CLIENT_ID',
  );
  static const redirectUrl = String.fromEnvironment(
    'AUTH_REDIRECT_URL',
    defaultValue: 'com.sjelearning.quiz://login-callback/',
  );
  static const environment = String.fromEnvironment(
    'APP_ENV',
    defaultValue: 'dev',
  );
  static bool get configured =>
      supabaseUrl.isNotEmpty && supabaseKey.isNotEmpty;
}
