import 'package:daily_tracker/focus_board.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  const first = '2026-12-23';
  const next = '2026-12-24';
  late Database db;

  Future<int> add(String title, String step, {int? after}) async {
    await FocusBoardDb.save(
      db,
      date: first,
      title: title,
      step: step,
      criteria: '',
      multiplier: 1.05,
      prerequisite: after,
    );
    return (await FocusBoardDb.tasks(db, first)).last['id'] as int;
  }

  setUp(() async {
    sqfliteFfiInit();
    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    await db.execute('''
      CREATE TABLE focus_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT, date TEXT NOT NULL,
        title TEXT NOT NULL, next_step TEXT DEFAULT '',
        done_criteria TEXT DEFAULT '', multiplier REAL DEFAULT 1.0,
        done INTEGER DEFAULT 0, note TEXT DEFAULT '', rolled INTEGER DEFAULT 0,
        sort_order INTEGER DEFAULT 0, created_at TEXT NOT NULL,
        UNIQUE(date, title, next_step)
      )
    ''');
  });

  tearDown(() async => db.close());

  test('旧维度自动进入目录，顺序和颜色编号独立于任务', () async {
    await db.insert('focus_items', {
      'date': first,
      'title': '健康',
      'created_at': first,
    });
    await FocusBoardDb.migrate(db);
    await FocusBoardDb.migrate(db);
    final health = (await FocusBoardDb.catalog(db)).single;
    final book = await add('阅读', '选书');
    await add('阅读', '读一章');
    await db.delete('focus_items', where: 'id = ?', whereArgs: [book]);
    await FocusBoardDb.moveDimension(db, '阅读', '健康');
    final catalog = await FocusBoardDb.catalog(db);
    expect(catalog.map((row) => row['name']), ['阅读', '健康']);
    expect(catalog.last['id'], health['id']);
  });

  test('同一维度按上下顺序形成前置，顺延后仍然成立', () async {
    await FocusBoardDb.migrate(db);
    await add('写作', '列提纲');
    await add('写作', '写开头');
    final day = await FocusBoardDb.tasks(db, first);
    expect(day.length, 2);
    expect(day.first['prerequisite_id'], isNull);
    expect(day.last['prerequisite_id'], day.first['id']);
    expect(day.last['predecessor_step'], '列提纲');
    expect(day.last['predecessor_done'], 0);
    await FocusBoardDb.carryOver(db, next);
    await FocusBoardDb.carryOver(db, next);
    final today = await FocusBoardDb.tasks(db, next);
    expect(today.length, 2);
    expect(today.last['prerequisite_id'], today.first['id']);
    expect(today.last['predecessor_step'], '列提纲');
    await FocusBoardDb.sortTasks(db, next, [
      today.last['id'] as int,
      today.first['id'] as int,
    ]);
    final sorted = await FocusBoardDb.tasks(db, next);
    expect(sorted.first['next_step'], '写开头');
    expect(sorted.first['prerequisite_id'], isNull);
    expect(sorted.last['prerequisite_id'], sorted.first['id']);
  });

  test('旧跨维度前置不再生效，只按同维度顺序判断', () async {
    await FocusBoardDb.migrate(db);
    final prepare = await add('准备', '列提纲');
    await add('写作', '写开头', after: prepare);
    final tasks = await FocusBoardDb.tasks(db, first);
    expect(tasks.first['prerequisite_id'], isNull);
    expect(tasks.last['prerequisite_id'], isNull);
  });

  test('编辑时换维度会排到新维度的最后', () async {
    await FocusBoardDb.migrate(db);
    final prepare = await add('准备', '列提纲');
    final write = await add('写作', '写开头');
    final revise = await add('写作', '改稿');
    await FocusBoardDb.save(
      db,
      date: first,
      title: '写作',
      step: '列提纲',
      criteria: '',
      multiplier: 1.05,
      prerequisite: null,
      id: prepare,
    );
    final tasks = await FocusBoardDb.tasks(db, first);
    expect(tasks.map((row) => row['id']), [write, revise, prepare]);
    expect(tasks.last['prerequisite_id'], revise);
    expect(tasks.last['predecessor_step'], '改稿');
  });

  test('拒绝循环依赖，保留现有关系', () async {
    await FocusBoardDb.migrate(db);
    final prepare = await add('准备', '列提纲');
    final write = await add('写作', '写开头', after: prepare);
    await expectLater(
      FocusBoardDb.save(
        db,
        date: first,
        title: '准备',
        step: '列提纲',
        criteria: '',
        multiplier: 1,
        id: prepare,
        prerequisite: write,
      ),
      throwsA(isA<FocusEditException>()),
    );
    final raw = await db.query('focus_items', orderBy: 'id');
    expect(raw.first['prerequisite_id'], isNull);
    expect(raw.last['prerequisite_id'], prepare);
    final tasks = await FocusBoardDb.tasks(db, first);
    expect(tasks.last['prerequisite_id'], isNull);
  });

  test('维度预设可手动增减，移除预设不删任务', () async {
    await FocusBoardDb.migrate(db);
    await FocusBoardDb.addPreset(db, '写作');
    await FocusBoardDb.addPreset(db, '健康');
    await FocusBoardDb.addPreset(db, '写作');
    expect(
      (await FocusBoardDb.presets(db)).map((row) => row['name']),
      ['写作', '健康'],
    );
    await add('写作', '写开头');
    await FocusBoardDb.removePreset(db, '写作');
    expect((await FocusBoardDb.presets(db)).map((row) => row['name']), ['健康']);
    final tasks = await FocusBoardDb.tasks(db, first);
    expect(tasks.single['next_step'], '写开头');
    await FocusBoardDb.addPreset(db, '写作');
    expect((await FocusBoardDb.presets(db)).length, 2);
    await FocusBoardDb.removePreset(db, '写作');
    await add('写作', '写下一段');
    expect(
      (await FocusBoardDb.presets(db)).map((row) => row['name']),
      contains('写作'),
    );
  });

  test('老库缺 hidden 列时 migrate 补齐，保存与删预设不再报错', () async {
    // 模拟 V6.24.13 老库：focus_dimensions 已存在但没有 hidden 列。
    await db.execute('DROP TABLE IF EXISTS focus_dimensions');
    await db.execute('''
      CREATE TABLE focus_dimensions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL UNIQUE,
        sort_order INTEGER NOT NULL
      )
    ''');
    await db.insert('focus_dimensions', {'name': '写作', 'sort_order': 0});
    await db.insert('focus_items',
        {'date': first, 'title': '写作', 'created_at': first});

    await FocusBoardDb.migrate(db);
    final cols = await db.rawQuery('PRAGMA table_info(focus_dimensions)');
    expect(cols.any((c) => c['name'] == 'hidden'), isTrue);

    await add('写作', '写开头');
    await FocusBoardDb.removePreset(db, '写作');
    expect((await FocusBoardDb.presets(db)).isEmpty, isTrue);
  });
}
