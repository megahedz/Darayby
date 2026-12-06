import 'dart:js_interop';

/// Browser side of the PWA install prompt.
///
/// `mobile/web/index.html` captures the `beforeinstallprompt` event and exposes
/// globals, so the Flutter UI can show a real "تثبيت" button instead of
/// asking the user to dig through the browser menu. It also persists the
/// "installed" flag and the 7-day "مش دلوقتي" snooze (Patch 9 §2).
@JS('daraybyCanInstall')
external bool _canInstall();

@JS('daraybyIsInstalled')
external bool _isInstalled();

@JS('daraybyInstall')
external JSPromise<JSBoolean> _install();

@JS('daraybyInstallSnoozed')
external bool _installSnoozed();

@JS('daraybySnoozeInstall')
external void _snoozeInstall(int days);

@JS('daraybyIsIosSafari')
external bool _isIosSafari();

bool get platformCanPrompt => _canInstall();

bool get platformIsInstalled {
  try {
    return _isInstalled();
  } catch (_) {
    return false;
  }
}

bool get platformInstallSnoozed {
  try {
    return _installSnoozed();
  } catch (_) {
    return false;
  }
}

bool get platformIsIosSafari {
  try {
    return _isIosSafari();
  } catch (_) {
    return false;
  }
}

void snoozeInstall(int days) {
  try {
    _snoozeInstall(days);
  } catch (_) {}
}

Future<bool> promptInstall() async {
  if (!_canInstall()) return false;
  try {
    final result = await _install().toDart;
    return result.toDart;
  } catch (_) {
    return false;
  }
}
