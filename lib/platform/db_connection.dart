// The till opens its SQLite file through ffi; the browser runs SQLite as
// WebAssembly and keeps the database in the browser's own storage.
export 'db_connection_native.dart'
    if (dart.library.js_interop) 'db_connection_web.dart';
