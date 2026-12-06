/// Native builds (APK/EXE) are already installed apps — no browser prompt.
bool get platformCanPrompt => false;
bool get platformIsInstalled => true;
bool get platformInstallSnoozed => false;
bool get platformIsIosSafari => false;
void snoozeInstall(int days) {}
Future<bool> promptInstall() async => false;
