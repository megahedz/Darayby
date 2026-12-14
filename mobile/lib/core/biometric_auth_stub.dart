/// تنفيذ المتصفح (الويب): مفيش بصمة ولا Face ID في المتصفح، فكل الدوال
/// بترجع «مش مدعوم». وبكده زر الدخول السريع ما بيظهرش على الويب وشاشة
/// القفل ما بتشتغلش خالص — الويب بيفضل زي ما هو.
library;

Future<bool> platformBiometricsAvailable() async => false;

Future<String?> platformBiometricLabel() async => null;

Future<bool> platformAuthenticateBiometric({required String reason}) async =>
    false;
