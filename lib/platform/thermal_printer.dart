// The package's main library pulls in its Windows (ffi) backend, which cannot
// compile for the browser; the web build gets a printer-less stand-in.
export 'thermal_printer_native.dart'
    if (dart.library.js_interop) 'thermal_printer_web.dart';
