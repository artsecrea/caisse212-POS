import 'dart:io' show File;

import 'package:drift/drift.dart';
import 'package:drift/wasm.dart';
import 'package:web/web.dart' as web;

import '../utils/pos_log.dart';

/// localStorage key (outside SharedPreferences' "flutter." namespace, so a
/// settings wipe keeps it) holding the demo database's generation.
const demoDatabaseGenerationKey = 'caisse212_demo_db_generation';

int _generation() =>
    int.tryParse(web.window.localStorage.getItem(demoDatabaseGenerationKey) ??
            '') ??
        0;

/// Makes the next launch open a brand-new, empty demo database. Rows cannot
/// simply be deleted: closed-Z orders are locked by triggers, by design.
void startFreshDemoDatabase() => web.window.localStorage
    .setItem(demoDatabaseGenerationKey, '${_generation() + 1}');

/// Opens the demo database inside the browser (OPFS or IndexedDB, whichever
/// the browser offers), so each visitor gets a private copy that survives a
/// reload. sqlite3.wasm and drift_worker.js are served from web/.
QueryExecutor openAppConnection(String dbName, void Function(File) onOpened) {
  return LazyDatabase(() async {
    final sqlite3Uri = Uri.parse('sqlite3.wasm');
    final driftWorkerUri = Uri.parse('drift_worker.js');
    final generation = _generation();
    final name = 'caisse212_demo_$generation';

    // The database a reset left behind: free the browser storage it holds.
    if (generation > 0) {
      try {
        final stale = 'caisse212_demo_${generation - 1}';
        final probe = await WasmDatabase.probe(
          sqlite3Uri: sqlite3Uri,
          driftWorkerUri: driftWorkerUri,
          databaseName: stale,
        );
        for (final existing in probe.existingDatabases) {
          if (existing.$2 == stale) await probe.deleteDatabase(existing);
        }
      } catch (e) {
        posLog('Web demo: could not delete the previous database: $e');
      }
    }

    final result = await WasmDatabase.open(
      databaseName: name,
      sqlite3Uri: sqlite3Uri,
      driftWorkerUri: driftWorkerUri,
    );
    posLog('Web database $name: ${result.chosenImplementation} '
        '(missing: ${result.missingFeatures})');
    return result.resolvedExecutor;
  });
}

QueryExecutor openMemoryConnection() =>
    throw UnsupportedError('In-memory sandbox database is not available on web');
