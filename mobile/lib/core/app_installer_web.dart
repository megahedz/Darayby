import 'dart:js_interop';

/// Browser side of the PWA install prompt.
///
/// `mobile/web/index.html` captures the `beforeinstallprompt` event and exposes
/// three globals, so the Flutter UI can show a real "تثبيت" button instead of
/// asking the user to dig through the browser menu.
@JS('daraybyCanInstall')
external bool _canInstall();

@JS('daraybyIsInstalled')
external bool _isInstalled();

@JS('daraybyInstall')
external JSPromise<JSBoolean> _install();

bool get platformCanPrompt => _canInstall();
bool get platformIsInstalled => _isInstalled();

Future<bool> promptInstall() async {
  if (!_canInstall()) return false;
  try {
    final result = await _install().toDart;
    return result.toDart;
  } catch (_) {
    return false;
  }
}
