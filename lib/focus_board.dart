import 'package:flutter/painting.dart' show Color, HSLColor;

import 'package:sqflite/sqflite.dart';

typedef FocusRow = Map<String, Object?>;

/// 聚焦乘数在界面上按「百分比增幅」输入与展示：
/// 倍率 1.0 → 0%，1.03 → 3%；库里仍存倍率，帝国乘数逻辑与旧数据不受影响。
double focusMultiplierToPercent(num multiplier) =>
    (multiplier.toDouble() - 1) * 100;

/// 百分比输入换算回乘数：0 → 1.0，3 → 1.03。
double focusPercentToMultiplier(num percent) => 1 + percent.toDouble() / 100;

/// 乘数对应的百分比数字（不带 %，最多两位小数，去掉多余 0）。
String focusPercentNumber(num multiplier) {
  final percent = focusMultiplierToPercent(multiplier);
  if (!percent.isFinite) return '0';
  final rounded = (percent * 100).round() / 100;
  if (rounded == 0) return '0';
  if (rounded == rounded.roundToDouble()) return rounded.round().toString();
  var s = rounded.toStringAsFixed(2);
  if (s.contains('.')) {
    s = s.replaceFirst(RegExp(r'0+$'), '');
    if (s.endsWith('.')) s = s.substring(0, s.length - 1);
  }
  return s;
}

/// 带 % 的乘数展示文案：0%，3%，3.09%。
String formatFocusPercent(num multiplier) => '${focusPercentNumber(multiplier)}%';

/// 维度颜色只用来标归属：编号稳定，和聚焦页一致。
Color focusDimensionColor(num seed) =>
    HSLColor.fromAHSL(1, (seed * 137.508 + 192) % 360, .58, .36).toColor();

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
    final dimensionColumns = await db.rawQuery(
      'PRAGMA table_info(focus_dimensions)',
    );
    if (!dimensionColumns.any((column) => column['name'] == 'hidden')) {
      await db.execute(
        'ALTER TABLE focus_dimensions ADD COLUMN hidden INTEGER NOT NULL DEFAULT 0',
      );
    }
    await catalog(db);
  }

  static Future<void> _register(DatabaseExecutor db, String name) async {
    final restored = await db.rawUpdate(
      'UPDATE focus_dimensions SET hidden = 0 WHERE name = ?',
      [name],
    );
    if (restored > 0) return;
    await db.rawInsert(
      '''
      INSERT OR IGNORE INTO focus_dimensions (name, sort_order, hidden)
      SELECT ?, COALESCE(MAX(sort_order), 0) + 1, 0 FROM focus_dimensions
    ''',
      [name],
    );
  }

  /// 预设列表：只返回用户保留的维度，隐藏的旧维度仍留在目录里保住顺序和颜色。
  static Future<List<FocusRow>> presets(DatabaseExecutor db) async {
    final rows = await catalog(db);
    return rows.where((row) => ((row['hidden'] as int?) ?? 0) == 0).toList();
  }

  /// 手动新增/恢复一个维度预设。
  static Future<void> addPreset(DatabaseExecutor db, String name) async {
    final clean = name.trim();
    if (clean.isEmpty) return;
    await _register(db, clean);
  }

  /// 手动移除一个维度预设：只从可选列表里隐藏，已有任务不删。
  static Future<void> removePreset(DatabaseExecutor db, String name) async {
    await db.update(
      'focus_dimensions',
      {'hidden': 1},
      where: 'name = ?',
      whereArgs: [name],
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

  /// 同一维度内，上下顺序就是前置关系：排在前面且还没突破的最近一条，
  /// 就是当前这条要等的任务。旧的跨维度 prerequisite_id 不再参与判断，
  /// 这里统一按当天顺序覆盖成有效的前置信息（done 的行为空）。
  static Future<List<FocusRow>> tasks(
    DatabaseExecutor db,
    String date,
  ) async {
    final rows = await db.query(
      'focus_items',
      where: 'date = ?',
      whereArgs: [date],
      orderBy: 'sort_order, id',
    );
    final lastPending = <String, FocusRow>{};
    final result = <FocusRow>[];
    for (final row in rows) {
      final dim = dimension(row['title']);
      final done = ((row['done'] as int?) ?? 0) == 1;
      final previous = done ? null : lastPending[dim];
      final item = Map<String, Object?>.from(row);
      item['prerequisite_id'] = previous?['id'];
      item['predecessor_dimension'] =
          previous == null ? null : dimension(previous['title']);
      item['predecessor_step'] = previous?['next_step'];
      item['predecessor_done'] =
          previous == null ? null : ((previous['done'] as int?) ?? 0);
      result.add(item);
      if (!done) lastPending[dim] = row;
    }
    return result;
  }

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
  }) =>
      db.transaction((txn) async {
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
          // 换到别的维度时排到那个维度的最后一条，避免旧 sort_order 插进中间。
          final oldRows = await txn.query(
            'focus_items',
            columns: ['title'],
            where: 'id = ?',
            whereArgs: [target],
            limit: 1,
          );
          if (oldRows.isNotEmpty &&
              dimension(oldRows.first['title']) != title) {
            patch['sort_order'] = await _nextOrder(txn, date);
          }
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
      final dimensions =
          (await catalog(txn)).map((row) => row['name'] as String).toList();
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
