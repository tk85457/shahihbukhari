import 'dart:io';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show rootBundle;
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import '../../core/platform/native_bridge.dart';

/// Production database with asset-copy-on-first-launch pattern.
/// Data tables (chapters, hadiths) come from the pre-built asset.
/// User tables (bookmarks, collections, notes, reading_progress) are created on open.
class AppDatabase {
  static final AppDatabase instance = AppDatabase._init();
  static Database? _database;
  static const String _dbName = 'sahih_bukhari.db';
  static const int _dbVersion = 6;
  static const Set<String> _requiredTables = {'chapters', 'hadiths'};

  AppDatabase._init();

  /// Returns true if the SQLite database is already open and ready in memory.
  bool get isInitialized => _database != null && _database!.isOpen;

  Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await _openDatabase();
    return _database!;
  }

  Future<Database> _openDatabase() async {
    final dbPath = await _getDatabasePath();

    // On web, we build in-memory (asset copy not supported)
    if (kIsWeb) {
      return _openWebDatabase();
    }

    await _ensureNativeDatabaseFile(dbPath);

    return await openDatabase(
      dbPath,
      version: _dbVersion,
      onOpen: _onOpen,
      onUpgrade: _onUpgrade,
    );
  }

  Future<String> _getDatabasePath() async {
    if (kIsWeb) return _dbName;
    final dir = await getApplicationDocumentsDirectory();
    final dbDir = Directory(join(dir.path, 'databases'));
    if (!await dbDir.exists()) await dbDir.create(recursive: true);
    return join(dbDir.path, _dbName);
  }

  /// Copy the pre-built database from assets to the app directory.
  Future<void> _copyFromAssets(String targetPath) async {
    // Write to a temp file and rename: if the app is killed or the disk fills
    // up mid-copy, no half-written database is ever left at the real path.
    final tmpPath = '$targetPath.tmp';
    final tmp = File(tmpPath);
    try {
      if (await tmp.exists()) await tmp.delete();

      // Preferred (Android): stream the asset natively on a background thread
      // in 64 KB chunks. Peak memory ~64 KB instead of holding the whole 27 MB
      // database in RAM (twice) like rootBundle.load() does - that spike is a
      // classic out-of-memory / ANR trigger on low-end phones.
      var copied = await NativeBridge.copyAssetToFile(
        assetKey: 'assets/db/$_dbName',
        targetPath: tmpPath,
      );

      if (!copied) {
        // Fallback (iOS/desktop, or the native call failed).
        final data = await rootBundle.load('assets/db/$_dbName');
        final bytes = data.buffer.asUint8List(
          data.offsetInBytes,
          data.lengthInBytes,
        );
        if (bytes.isEmpty) {
          throw StateError(
            'Bundled database asset assets/db/$_dbName is empty.',
          );
        }
        await tmp.writeAsBytes(bytes, flush: true);
        copied = true;
      }

      if (!await tmp.exists() || await tmp.length() == 0) {
        throw StateError('Copied database file is missing or empty.');
      }
      await tmp.rename(targetPath);
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      rethrow;
    }
  }

  Future<void> _ensureNativeDatabaseFile(String dbPath) async {
    final dbFile = File(dbPath);
    final exists = await dbFile.exists();
    final hasBytes = exists && await dbFile.length() > 0;
    // Fast path (every normal launch): this file was already fully validated
    // once, so skip the extra open/close of the 27 MB database.
    final marker = File('$dbPath.validated');
    if (hasBytes && await marker.exists()) return;

    final hasSchema = hasBytes && await _hasRequiredTables(dbPath);

    if (hasSchema) {
      await _writeValidatedMarker(marker);
      return;
    }

    if (exists) {
      debugPrintError(
        'Database file is missing required tables. Resetting local copy.',
      );
      await dbFile.delete();
    }

    await _copyFromAssets(dbPath);

    final copiedHasSchema =
        await dbFile.exists() &&
        await dbFile.length() > 0 &&
        await _hasRequiredTables(dbPath);
    if (!copiedHasSchema) {
      throw StateError('Failed to initialize the bundled database at $dbPath.');
    }
    await _writeValidatedMarker(marker);
  }

  Future<void> _writeValidatedMarker(File marker) async {
    try {
      await marker.writeAsString('ok', flush: true);
    } catch (_) {
      // Only an optimisation: validation just runs again on the next launch.
    }
  }

  Future<bool> _hasRequiredTables(String dbPath) async {
    Database? probeDb;
    try {
      probeDb = await openDatabase(
        dbPath,
        readOnly: true,
        singleInstance: false,
      );
      final rows = await probeDb.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ('chapters', 'hadiths')",
      );
      final tableNames = rows
          .map((row) => row['name'])
          .whereType<String>()
          .toSet();
      return _requiredTables.every(tableNames.contains);
    } catch (e) {
      debugPrintError('Failed to validate database schema: $e');
      return false;
    } finally {
      await probeDb?.close();
    }
  }

  /// Web full database initialization (loads full 26MB asset)
  Future<Database> _openWebDatabase() async {
    // We use a versioned name on web to force a clean IndexedDB copy
    const webDbName = 'sahih_bukhari_web_v6.db';

    // Check if DB already exists in IndexedDB
    bool exists = await databaseFactory.databaseExists(webDbName);

    if (!exists) {
      debugPrintError(
        'Web database not found. Copying from assets... This may take a moment.',
      );
      try {
        final data = await rootBundle.load('assets/db/$_dbName');
        final bytes = data.buffer.asUint8List(
          data.offsetInBytes,
          data.lengthInBytes,
        );
        await databaseFactory.writeDatabaseBytes(webDbName, bytes);
        debugPrintError('Web database successfully copied from assets.');
      } catch (e) {
        debugPrintError('Failed to copy Web DB from assets: $e');
        // Fallback to empty creation
        return await openDatabase(
          webDbName,
          version: _dbVersion,
          onCreate: _createWebFallback,
          onOpen: _onOpen,
          onUpgrade: _onUpgrade,
        );
      }
    }

    return await openDatabase(
      webDbName,
      version: _dbVersion,
      onOpen: _onOpen,
      onUpgrade: _onUpgrade,
    );
  }

  Future<void> _createWebFallback(Database db, int version) async {
    await _createDataTables(db);
    await _createUserTables(db);
    await _createIndexes(db);
  }

  /// Returns true if the core data table (hadiths) exists.
  Future<bool> _dataTablesExist(Database db) async {
    final result = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name='hadiths'",
    );
    return result.isNotEmpty;
  }

  /// Create user-data tables (these are added on top of the pre-built asset DB)
  Future<void> _onOpen(Database db) async {
    final tablesExist = await _dataTablesExist(db);
    if (!tablesExist) {
      debugPrintError(
        'Data tables not found (asset copy may have failed). '
        'Creating schema from scratch.',
      );
      await _createDataTables(db);
    }
    await _createUserTables(db);
    await _createIndexes(db);
    await db.execute('PRAGMA foreign_keys = ON');
  }

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 5) {
      await _createUserTables(db);
      await _createIndexes(db);
    }
    if (oldVersion < 6) {
      // Add grouping columns for Hadith primary/secondary classification
      try {
        await db.execute(
          'ALTER TABLE hadiths ADD COLUMN is_primary INTEGER DEFAULT 1',
        );
      } catch (_) {} // Column may already exist
      try {
        await db.execute('ALTER TABLE hadiths ADD COLUMN parent_id INTEGER');
      } catch (_) {} // Column may already exist
    }
  }

  Future<void> _createDataTables(Database db) async {
    await db.execute('''
CREATE TABLE IF NOT EXISTS chapters (
  id INTEGER PRIMARY KEY,
  book_number INTEGER NOT NULL,
  title_arabic TEXT NOT NULL,
  title_urdu TEXT NOT NULL,
  title_english TEXT NOT NULL,
  hadith_count INTEGER NOT NULL DEFAULT 0
)''');

    await db.execute('''
CREATE TABLE IF NOT EXISTS hadiths (
  id INTEGER PRIMARY KEY,
  chapter_id INTEGER NOT NULL,
  hadith_number TEXT NOT NULL,
  arabic_text TEXT NOT NULL,
  urdu_text TEXT NOT NULL,
  english_text TEXT NOT NULL,
  FOREIGN KEY (chapter_id) REFERENCES chapters (id)
)''');
  }

  Future<void> _createUserTables(Database db) async {
    await db.execute('''
CREATE TABLE IF NOT EXISTS bookmarks (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  hadith_id INTEGER NOT NULL,
  created_at TEXT NOT NULL,
  FOREIGN KEY (hadith_id) REFERENCES hadiths (id)
)''');

    await db.execute('''
CREATE TABLE IF NOT EXISTS collections (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  name TEXT NOT NULL,
  created_at TEXT NOT NULL
)''');

    await db.execute('''
CREATE TABLE IF NOT EXISTS collection_hadith (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  collection_id INTEGER NOT NULL,
  hadith_id INTEGER NOT NULL,
  FOREIGN KEY (collection_id) REFERENCES collections (id),
  FOREIGN KEY (hadith_id) REFERENCES hadiths (id),
  UNIQUE(collection_id, hadith_id)
)''');

    await db.execute('''
CREATE TABLE IF NOT EXISTS notes (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  hadith_id INTEGER NOT NULL,
  content TEXT NOT NULL,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  FOREIGN KEY (hadith_id) REFERENCES hadiths (id)
)''');

    await db.execute('''
CREATE TABLE IF NOT EXISTS reading_progress (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  chapter_id INTEGER NOT NULL,
  hadith_index INTEGER NOT NULL DEFAULT 0,
  last_read_at TEXT NOT NULL,
  FOREIGN KEY (chapter_id) REFERENCES chapters (id)
)''');
  }

  Future<void> _createIndexes(Database db) async {
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_hadiths_chapter ON hadiths(chapter_id)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_hadiths_number ON hadiths(hadith_number)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_bookmarks_hadith ON bookmarks(hadith_id)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_notes_hadith ON notes(hadith_id)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_progress_chapter ON reading_progress(chapter_id)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_collection_hadith ON collection_hadith(collection_id)',
    );
  }

  /// Delete corrupted DB and re-copy from assets
  Future<void> resetDatabase() async {
    if (kIsWeb) return;
    final path = await _getDatabasePath();
    _database?.close();
    _database = null;
    final file = File(path);
    if (await file.exists()) await file.delete();
    _database = await _openDatabase();
  }

  Future<void> close() async {
    final db = await database;
    await db.close();
    _database = null;
  }
}

void debugPrintError(String msg) {
  // ignore: avoid_print
  assert(() {
    print('[AppDatabase] $msg');
    return true;
  }());
}
