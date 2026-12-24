import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import '../utils/pos_log.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Opens the till's database file. [onOpened] receives the file actually
/// used, for the remote console's database download.
QueryExecutor openAppConnection(String dbName, void Function(File) onOpened) {
  return LazyDatabase(() async {
    try {
      final dbFolder = await getApplicationDocumentsDirectory();
      final file = File(p.join(dbFolder.path, dbName));

      if (!await dbFolder.exists()) {
        await dbFolder.create(recursive: true);
      }
      posLog(">>>>>>>>${dbFolder.path}");

      onOpened(file);
      return NativeDatabase.createInBackground(file);
    } catch (e) {
      // Fallback: try using executable directory on Windows
      if (Platform.isWindows) {
        final exeDir = File(Platform.resolvedExecutable).parent.path;
        final dataDir = Directory(p.join(exeDir, 'data'));
        if (!await dataDir.exists()) {
          await dataDir.create(recursive: true);
        }
        final file = File(p.join(dataDir.path, dbName));
        onOpened(file);
        return NativeDatabase.createInBackground(file);
      }
      rethrow;
    }
  });
}

/// A throwaway in-memory database (test-mode sandboxes).
QueryExecutor openMemoryConnection() => NativeDatabase.memory();
