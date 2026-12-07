import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../../domain/models/download_chunk.dart';
import '../../domain/models/download_status.dart';
import '../../domain/models/download_task.dart';

class DatabaseHelper {
  DatabaseHelper._();
  static final DatabaseHelper instance = DatabaseHelper._();

  Database? _database;

  Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await _initDb();
    return _database!;
  }

  Future<Database> _initDb() async {
    final dbPath = await getDatabasesPath();
    final fullPath = p.join(dbPath, 'zaid_dm.db');

    return openDatabase(
      fullPath,
      version: 1,
      onConfigure: (db) async {
        await db.execute('PRAGMA foreign_keys = ON');
      },
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE downloads (
            id TEXT PRIMARY KEY,
            url TEXT NOT NULL,
            file_name TEXT NOT NULL,
            save_directory TEXT NOT NULL,
            total_bytes INTEGER NOT NULL DEFAULT 0,
            downloaded_bytes INTEGER NOT NULL DEFAULT 0,
            chunks_count INTEGER NOT NULL DEFAULT 8,
            supports_range INTEGER NOT NULL DEFAULT 1,
            category TEXT NOT NULL,
            status TEXT NOT NULL,
            error_message TEXT,
            headers_json TEXT,
            created_at INTEGER NOT NULL,
            completed_at INTEGER
          )
        ''');

        await db.execute('''
          CREATE TABLE download_chunks (
            id TEXT PRIMARY KEY,
            download_id TEXT NOT NULL,
            chunk_index INTEGER NOT NULL,
            start_byte INTEGER NOT NULL,
            end_byte INTEGER NOT NULL,
            downloaded_bytes INTEGER NOT NULL DEFAULT 0,
            is_completed INTEGER NOT NULL DEFAULT 0,
            FOREIGN KEY (download_id) REFERENCES downloads (id) ON DELETE CASCADE
          )
        ''');

        await db.execute(
          'CREATE INDEX idx_chunks_download_id ON download_chunks (download_id)',
        );
      },
    );
  }

  /// Loads all saved tasks and recovers any interrupted active tasks to paused state.
  Future<List<DownloadTask>> loadAllTasks() async {
    final db = await database;

    // Recover tasks interrupted by app termination
    await db.update(
      'downloads',
      {'status': DownloadStatus.paused.name},
      where: 'status IN (?, ?, ?)',
      whereArgs: [
        DownloadStatus.downloading.name,
        DownloadStatus.merging.name,
        DownloadStatus.retrying.name,
      ],
    );

    final taskRows = await db.query(
      'downloads',
      orderBy: 'created_at DESC',
    );
    final chunkRows = await db.query(
      'download_chunks',
      orderBy: 'chunk_index ASC',
    );

    final Map<String, List<DownloadChunk>> chunksByDownload = {};
    for (final row in chunkRows) {
      final chunk = DownloadChunk.fromMap(row);
      chunksByDownload.putIfAbsent(chunk.downloadId, () => []).add(chunk);
    }

    return taskRows.map((row) {
      final id = row['id'] as String;
      return DownloadTask.fromMap(
        row,
        chunks: chunksByDownload[id] ?? const [],
      );
    }).toList();
  }

  Future<void> upsertTask(DownloadTask task) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.insert(
        'downloads',
        task.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      for (final chunk in task.chunks) {
        await txn.insert(
          'download_chunks',
          chunk.toMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  Future<void> replaceChunks(
    String downloadId,
    List<DownloadChunk> chunks,
  ) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete(
        'download_chunks',
        where: 'download_id = ?',
        whereArgs: [downloadId],
      );
      for (final chunk in chunks) {
        await txn.insert(
          'download_chunks',
          chunk.toMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  Future<void> updateTaskProgress(DownloadTask task) async {
    final db = await database;
    final batch = db.batch();
    batch.update(
      'downloads',
      {
        'total_bytes': task.totalBytes,
        'downloaded_bytes': task.downloadedBytes,
        'supports_range': task.supportsRange ? 1 : 0,
        'chunks_count': task.chunksCount,
        'status': task.status.name,
        'error_message': task.errorMessage,
        'completed_at': task.completedAt?.millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [task.id],
    );
    for (final chunk in task.chunks) {
      batch.update(
        'download_chunks',
        {
          'downloaded_bytes': chunk.downloadedBytes,
          'is_completed': chunk.isCompleted ? 1 : 0,
        },
        where: 'id = ?',
        whereArgs: [chunk.id],
      );
    }
    await batch.commit(noResult: true);
  }

  Future<void> deleteTask(String id) async {
    final db = await database;
    await db.delete('downloads', where: 'id = ?', whereArgs: [id]);
  }
}
