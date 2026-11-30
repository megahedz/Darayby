/// Native builds (APK/EXE) are already installed apps — no browser prompt.
bool get platformCanPrompt => false;
bool get platformIsInstalled => true;
Future<bool> promptInstall() async => false;
