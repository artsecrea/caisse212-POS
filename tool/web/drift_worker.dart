// Source of web/drift_worker.js, the web worker that hosts the demo's SQLite
// database. Rebuild it after upgrading drift:
//   dart compile js -O4 -o web/drift_worker.js tool/web/drift_worker.dart
import 'package:drift/wasm.dart';

void main() => WasmDatabase.workerMainForOpen();
