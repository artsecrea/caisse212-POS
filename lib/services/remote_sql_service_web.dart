/// Web stand-in for [RemoteSqlService]: the remote console's SQL reader opens
/// the till's database file directly, and a browser has no such file.
class RemoteSqlException implements Exception {
  final String message;
  RemoteSqlException(this.message);
  @override
  String toString() => message;
}

class RemoteSqlService {
  static Future<Map<String, dynamic>> run({
    required String path,
    required String sql,
    List<Object?> params = const [],
    int? maxRows,
    int? timeoutMs,
    required int schemaVersion,
  }) async =>
      throw RemoteSqlException('remote SQL is not available on web');
}
