import 'package:web/web.dart' as web;

export '../platform/db_connection_web.dart' show startFreshDemoDatabase;

void reloadPage() => web.window.location.reload();

/// Drops the HTML loading splash (web/index.html) once Flutter paints.
void removeHtmlSplash() => web.document.getElementById('boot')?.remove();
