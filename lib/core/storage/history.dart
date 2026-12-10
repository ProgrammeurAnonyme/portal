import 'package:sqflite/sqflite.dart';

enum Direction { sent, received }

class HistoryEntry {
  HistoryEntry({
    this.id,
    required this.transferId,
    required this.date,
    required this.direction,
    required this.deviceName,
    required this.deviceId,
    required this.fileName,
    required this.size,
    required this.state,
    this.path,
  });

  final int? id;
  final String transferId;
  final DateTime date;
  final Direction direction;
  final String deviceName;
  final String deviceId;
  final String fileName;
  final int size;
  final String state; // TransferState.name / OutgoingPhase.name
  final String? path; // local file (received) or source (sent)

  Map<String, Object?> toRow() => {
        'transfer_id': transferId,
        'date': date.millisecondsSinceEpoch,
        'direction': direction.name,
        'device_name': deviceName,
        'device_id': deviceId,
        'file_name': fileName,
        'size': size,
        'state': state,
        'path': path,
      };

  static HistoryEntry fromRow(Map<String, Object?> r) => HistoryEntry(
        id: r['id'] as int,
        transferId: r['transfer_id'] as String,
        date: DateTime.fromMillisecondsSinceEpoch(r['date'] as int),
        direction: Direction.values.byName(r['direction'] as String),
        deviceName: r['device_name'] as String,
        deviceId: r['device_id'] as String,
        fileName: r['file_name'] as String,
        size: r['size'] as int,
        state: r['state'] as String,
        path: r['path'] as String?,
      );
}

/// Local SQLite history (F06). Clearing it never deletes the files.
class HistoryRepository {
  HistoryRepository(this._db);
  final Database _db;

  static Future<HistoryRepository> open(String path, {DatabaseFactory? factory}) async {
    final f = factory ?? databaseFactory;
    final db = await f.openDatabase(path,
        options: OpenDatabaseOptions(
          version: 1,
          onCreate: (db, _) async {
            await db.execute('''
              CREATE TABLE history(
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                transfer_id TEXT NOT NULL,
                date INTEGER NOT NULL,
                direction TEXT NOT NULL,
                device_name TEXT NOT NULL,
                device_id TEXT NOT NULL,
                file_name TEXT NOT NULL,
                size INTEGER NOT NULL,
                state TEXT NOT NULL,
                path TEXT
              )''');
            await db.execute('CREATE INDEX history_date ON history(date DESC)');
          },
        ));
    return HistoryRepository(db);
  }

  Future<int> add(HistoryEntry e) => _db.insert('history', e.toRow());

  Future<List<HistoryEntry>> list({String? search, int limit = 500}) async {
    final rows = await _db.query(
      'history',
      where: search == null || search.isEmpty ? null : 'file_name LIKE ?',
      whereArgs: search == null || search.isEmpty ? null : ['%$search%'],
      orderBy: 'date DESC',
      limit: limit,
    );
    return rows.map(HistoryEntry.fromRow).toList();
  }

  Future<void> clear() => _db.delete('history');

  Future<void> close() => _db.close();
}
