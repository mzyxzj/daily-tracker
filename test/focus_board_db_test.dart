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

  test('跨维度前置任务会顺延并重新指向当天任务', () async {
    await FocusBoardDb.migrate(db);
    final prepare = await add('准备', '列提纲');
    await add('写作', '写开头', after: prepare);
    await FocusBoardDb.carryOver(db, next);
    await FocusBoardDb.carryOver(db, next);
    final today = await FocusBoardDb.tasks(db, next);
    expect(today.length, 2);
    expect(today.last['prerequisite_id'], today.first['id']);
    expect(today.last['prerequisite_id'], isNot(prepare));
    expect(today.last['predecessor_step'], '列提纲');
    expect(today.last['predecessor_done'], 0);
    await FocusBoardDb.sortTasks(db, next, [
      today.last['id'] as int,
      today.first['id'] as int,
    ]);
    expect((await FocusBoardDb.tasks(db, next)).first['next_step'], '写开头');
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
    final tasks = await FocusBoardDb.tasks(db, first);
    expect(tasks.first['prerequisite_id'], isNull);
    expect(tasks.last['prerequisite_id'], prepare);
  });
}
