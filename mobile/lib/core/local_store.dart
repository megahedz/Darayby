/// Local store facade — picks the right implementation per platform:
///
///   * native  → SQLite via sqflite  (`local_store_io.dart`)
///   * browser → localStorage        (`local_store_web.dart`)
///
/// Both expose the identical API, so `LocalStore.instance` is used unchanged
/// everywhere: the read cache that lets screens open offline, and the queue of
/// writes made with no connection that is uploaded once the network returns.
library;

export 'local_store_types.dart';
export 'local_store_io.dart'
    if (dart.library.js_interop) 'local_store_web.dart';
