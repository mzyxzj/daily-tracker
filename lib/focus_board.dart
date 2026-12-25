import 'package:sqflite/sqflite.dart';

typedef FocusRow = Map<String, Object?>;

class FocusEditException implements Exception {
  final String message;
  const FocusEditException(this.message);
}

class FocusBoardDb {
  static String dimension(Object? title) {
    final name = (title as String? ?? '').trim();
    return name.isEmpty ? '未分类' : name;
  }

  static String taskName(FocusRow row) {
    final step = (row['next_step'] as String? ?? '').trim();
    return step.isEmpty ? dimension(row['title']) : step;
  }

  static Future<void> migrate(Database db) async {
    final columns = await db.rawQuery('PRAGMA table_info(focus_items)');
    if (!columns.any((column) => column['name'] == 'prerequisite_id')) {
      await db.execute(
        'ALTER TABLE focus_items ADD COLUMN prerequisite_id INTEGER',
      );
    }
    await db.execute('''
      CREATE TABLE IF NOT EXISTS focus_dimensions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL UNIQUE,
        sort_order INTEGER NOT NULL
      )
    ''');
    await catalog(db);
  }

  static Future<void> _register(DatabaseExecutor db, String name) async {
    await db.rawInsert(
      '''
      INSERT OR IGNORE INTO focus_dimensions (name, sort_order)
      SELECT ?, COALESCE(MAX(sort_order), 0) + 1 FROM focus_dimensions
    ''',
      [name],
    );
  }

  static Future<List<FocusRow>> catalog(DatabaseExecutor db) async {
    final existing = await db.query(
      'focus_dimensions',
      orderBy: 'sort_order, id',
    );
    final known = existing.map((row) => row['name']).toSet();
    final historical = await db.rawQuery(
      'SELECT title FROM focus_items GROUP BY title ORDER BY MIN(id)',
    );
    final missing = historical
        .map((row) => dimension(row['title']))
        .where(known.add)
        .toList();
    if (missing.isEmpty) return existing;
    for (final name in missing) {
      await _register(db, name);
    }
    return db.query('focus_dimensions', orderBy: 'sort_order, id');
  }

  static Future<int> _nextOrder(DatabaseExecutor db, String date) async {
    final result = await db.rawQuery(
      'SELECT COALESCE(MAX(sort_order), -1) + 1 FROM focus_items WHERE date = ?',
      [date],
    );
    return Sqflite.firstIntValue(result) ?? 0;
  }

  static Future<void> carryOver(Database db, String date) async {
    await db.transaction((txn) async {
      final pending = await txn.query(
        'focus_items',
        where: 'date < ? AND done = 0 AND rolled = 0',
        whereArgs: [date],
        orderBy: 'date, sort_order, id',
      );
      if (pending.isEmpty) return;
      var next = await _nextOrder(txn, date);
      final replacements = <int, int>{};
      final inserted = <int, int>{};
      for (final row in pending) {
        final oldId = row['id'] as int;
        final same = await txn.query(
          'focus_items',
          columns: ['id'],
          where: 'date = ? AND title = ? AND next_step IS ?',
          whereArgs: [date, row['title'], row['next_step']],
          limit: 1,
        );
        if (same.isNotEmpty) {
          replacements[oldId] = same.first['id'] as int;
        } else {
          final id = await txn.insert('focus_items', {
            'date': date,
            'title': row['title'],
            'next_step': row['next_step'],
            'done_criteria': row['done_criteria'],
            'multiplier': row['multiplier'],
            'prerequisite_id': row['prerequisite_id'],
            'sort_order': next++,
            'created_at': DateTime.now().toIso8601String(),
          });
          replacements[oldId] = id;
          if (row['prerequisite_id'] is int) {
            inserted[id] = row['prerequisite_id'] as int;
          }
        }
        await txn.update(
          'focus_items',
          {'rolled': 1},
          where: 'id = ?',
          whereArgs: [oldId],
        );
      }
      for (final entry in inserted.entries) {
        final replacement = replacements[entry.value];
        if (replacement == null || !await _canLink(txn, entry.key, replacement))
          continue;
        await txn.update(
          'focus_items',
          {'prerequisite_id': replacement},
          where: 'id = ?',
          whereArgs: [entry.key],
        );
      }
    });
  }

  static Future<List<FocusRow>> tasks(DatabaseExecutor db, String date) =>
      db.rawQuery(
        '''
        SELECT item.*, predecessor.title AS predecessor_dimension,
               predecessor.next_step AS predecessor_step,
               predecessor.done AS predecessor_done
        FROM focus_items item
        LEFT JOIN focus_items predecessor ON predecessor.id = item.prerequisite_id
        WHERE item.date = ?
        ORDER BY item.sort_order, item.id
      ''',
        [date],
      );

  static Future<bool> _canLink(
    DatabaseExecutor db,
    int? id,
    int prerequisite,
  ) async {
    final seen = <int>{if (id != null) id};
    int? cursor = prerequisite;
    while (cursor != null) {
      if (!seen.add(cursor)) return false;
      final rows = await db.query(
        'focus_items',
        columns: ['prerequisite_id'],
        where: 'id = ?',
        whereArgs: [cursor],
      );
      if (rows.isEmpty) return true;
      cursor = rows.first['prerequisite_id'] as int?;
    }
    return true;
  }

  /// True when a new submission updates an existing identical task.
  static Future<bool> save(
    Database db, {
    required String date,
    required String title,
    required String step,
    required String criteria,
    required double multiplier,
    required int? prerequisite,
    int? id,
  }) => db.transaction((txn) async {
    final same = await txn.query(
      'focus_items',
      columns: ['id', 'prerequisite_id'],
      where: 'date = ? AND title = ? AND next_step = ?',
      whereArgs: [date, title, step],
    );
    final existingId = same.isEmpty ? null : same.first['id'] as int;
    if (id != null && existingId != null && existingId != id) {
      throw const FocusEditException('同一天已有这条聚焦任务');
    }
    final target = id ?? existingId;
    final predecessor = id == null && same.isNotEmpty
        ? prerequisite ?? same.first['prerequisite_id'] as int?
        : prerequisite;
    if (predecessor != null && !await _canLink(txn, target, predecessor)) {
      throw const FocusEditException('前置任务会形成循环，请另选一条');
    }
    await _register(txn, title);
    final patch = <String, Object?>{
      'title': title,
      'next_step': step,
      'done_criteria': criteria,
      'multiplier': multiplier,
      'prerequisite_id': predecessor,
    };
    if (target == null) {
      await txn.insert('focus_items', {
        ...patch,
        'date': date,
        'sort_order': await _nextOrder(txn, date),
        'created_at': DateTime.now().toIso8601String(),
      });
    } else {
      await txn.update(
        'focus_items',
        patch,
        where: 'id = ?',
        whereArgs: [target],
      );
    }
    return id == null && existingId != null;
  });

  static Future<void> moveDimension(Database db, String from, String to) async {
    await db.transaction((txn) async {
      final dimensions = (await catalog(txn))
          .map((row) => row['name'] as String)
          .toList();
      final index = dimensions.indexOf(to);
      if (index < 0 || !dimensions.remove(from)) return;
      dimensions.insert(index, from);
      final batch = txn.batch();
      for (var order = 0; order < dimensions.length; order++) {
        batch.update(
          'focus_dimensions',
          {'sort_order': order},
          where: 'name = ?',
          whereArgs: [dimensions[order]],
        );
      }
      await batch.commit(noResult: true);
    });
  }

  static Future<void> sortTasks(Database db, String date, List<int> ids) async {
    final batch = db.batch();
    for (var order = 0; order < ids.length; order++) {
      batch.update(
        'focus_items',
        {'sort_order': order},
        where: 'id = ? AND date = ?',
        whereArgs: [ids[order], date],
      );
    }
    await batch.commit(noResult: true);
  }
}

class FocusBoardEntry {
  final String dimension;
  final FocusRow? task;
  const FocusBoardEntry(this.dimension, [this.task]);
}
