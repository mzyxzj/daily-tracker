import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:daily_tracker/battery.dart';
import 'package:daily_tracker/reflect_pack.dart';
import 'package:daily_tracker/routine.dart';

Future<Database> _memDb() async {
  sqfliteFfiInit();
  final db = await databaseFactoryFfi.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(
      version: 1,
      onCreate: (db, v) async {
        await RoutineDb.ensureTables(db);
        await BatteryDb.ensureTables(db);
        await db.execute('CREATE TABLE status_items (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, type TEXT NOT NULL, allow_inherit INTEGER DEFAULT 1, sort_order INTEGER DEFAULT 0)');
        await db.execute('CREATE TABLE status_records (id INTEGER PRIMARY KEY AUTOINCREMENT, item_id INTEGER NOT NULL, date TEXT NOT NULL, value TEXT DEFAULT "", UNIQUE(item_id, date))');
        await db.execute('CREATE TABLE status_images (id INTEGER PRIMARY KEY AUTOINCREMENT, record_id INTEGER NOT NULL, file_path TEXT NOT NULL, sort_order INTEGER DEFAULT 0)');
        await db.execute('CREATE TABLE schedule_items (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, plan_info TEXT DEFAULT "", parent_id INTEGER, sort_order INTEGER DEFAULT 0)');
        await db.execute('CREATE TABLE schedule_records (id INTEGER PRIMARY KEY AUTOINCREMENT, item_id INTEGER NOT NULL, date TEXT NOT NULL, done INTEGER DEFAULT 0, UNIQUE(item_id, date))');
        await db.execute("CREATE TABLE focus_items (id INTEGER PRIMARY KEY AUTOINCREMENT, date TEXT NOT NULL, title TEXT NOT NULL, next_step TEXT DEFAULT '', done_criteria TEXT DEFAULT '', multiplier REAL DEFAULT 1.0, done INTEGER DEFAULT 0, note TEXT DEFAULT '', rolled INTEGER DEFAULT 0, sort_order INTEGER DEFAULT 0, created_at TEXT NOT NULL)");
        await db.execute('CREATE TABLE ui_states (state_key TEXT PRIMARY KEY, state_val TEXT NOT NULL)');
        await db.execute('CREATE TABLE medical_logs (id INTEGER PRIMARY KEY AUTOINCREMENT, date TEXT NOT NULL, battery INTEGER NOT NULL DEFAULT 0, note TEXT DEFAULT "", created_at TEXT DEFAULT "")');
        await ReflectDb.ensureTables(db);
      },
    ),
  );
  return db;
}

void main() {
  test('证据包能带上：打断原因 / 2 分钟版 / 沿用标记 / 未记录', () async {
    final db = await _memDb();
    const date = '2026-12-23';
    final now = DateTime(2026, 12, 23, 15, 0);

    // 事件 + 版本
    final rid = await db.insert('routines', {
      'name': '睡前拉伸',
      'kind': 'charge',
      'icon': 'ev_sport',
      'window_start': 20 * 60,
      'window_end': 23 * 60,
      'weekdays': '',
      'end_condition': '做完',
      'min_energy': 0,
      'quota_per_day': 1,
      'mode': 'steps',
      'open_package': '',
      'open_url': '',
      'material': '',
      'sort_order': 0,
      'active_version': 1,
      'created_at': '2026-12-01T00:00:00.000',
      'enabled': 1,
    });
    await db.insert('routine_versions', {
      'routine_id': rid,
      'version': 1,
      'steps_json': '[{"text":"铺开垫子"},{"text":"拉伸 5 分钟"},{"text":"收垫子"}]',
      'source': 'seed',
      'note': '',
      'created_at': '2026-12-01T00:00:00.000',
    });
    // 一次中断：停在「拉伸 5 分钟」，原因太累，2 分钟版？这里用完整版
    await db.insert('routine_runs', {
      'routine_id': rid,
      'version': 1,
      'date': date,
      'started_at': '2026-12-23T21:40:00.000',
      'ended_at': '2026-12-23T21:43:00.000',
      'done_steps': 1,
      'total_steps': 3,
      'aborted_at': 2,
      'feel': 2,
      'completed': 0,
      'quick': 0,
      'source': 'pick',
      'abort_reason': '太累 / 没电了',
      'step_log': '[{"i":1,"at":"2026-12-23T21:41:00.000"}]',
    });
    await db.insert('routine_feedback', {
      'routine_id': rid,
      'at': '2026-12-23T21:39:00.000',
      'signal': kFbShown,
      'energy': 1,
      'slot': 2,
      'note': '',
    });
    await db.insert('routine_feedback', {
      'routine_id': rid,
      'at': '2026-12-23T21:40:00.000',
      'signal': kFbQuit,
      'energy': 1,
      'slot': 2,
      'note': '',
    });
    // 电量：21:40 记成 累（0）
    await BatteryDb.set(db, 0, source: 'home', at: DateTime(2026, 12, 23, 21, 40));

    // 状态项：体重今天没填但昨天填了（应标沿用）；状态今天填了（带记录时间）
    final wId = await db.insert('status_items', {'name': '体重', 'type': 'number', 'allow_inherit': 1});
    await db.insert('status_records', {'item_id': wId, 'date': '2026-12-22', 'value': '70.2', 'recorded_at': '2026-12-22T08:00:00.000'});
    final sId = await db.insert('status_items', {'name': '精力感受', 'type': 'text', 'allow_inherit': 0});
    await db.insert('status_records', {'item_id': sId, 'date': date, 'value': '下午头沉', 'recorded_at': '2026-12-23T14:20:00.000'});
    await db.insert('status_items', {'name': '睡眠', 'type': 'text', 'allow_inherit': 1});
    // 睡眠什么都不填 -> 应进「未填写」

    final pack = await buildReviewPack(db, date: date, now: now);
    expect(pack.text, contains('中断在第 2 步（“拉伸 5 分钟”）'));
    expect(pack.text, contains('停下原因：太累 / 没电了'));
    expect(pack.text, contains('沿用自 2026-12-22，不是今天的新情况'));
    expect(pack.text, contains('记录于 14:20'));
    expect(pack.text, contains('今日未填写'));
    expect(pack.text, contains('睡眠'));
    expect(pack.text, contains('中途退出 1 次'));
    expect(pack.text, contains('断点集中在：第 2 步 ×1（“拉伸 5 分钟”）'));

    final quick = await buildQuickPack(db, date: date, now: now, contextLine: '正在做「睡前拉伸」第 2/3 步');
    expect(quick.text, contains('此刻场景：正在做「睡前拉伸」第 2/3 步'));
    expect(quick.text, contains('睡前拉伸'));
    await db.close();
  });

  test('实验台账：添加 → 读取 → 结算', () async {
    final db = await _memDb();
    final id = await ReflectDb.addExperiment(
      db,
      date: '2026-12-23',
      hypothesis: '早上先做难的',
      action: '9:30 前写 20 分钟',
      whenText: '明天上午',
      criteria: '9:30 前开始',
      checkDays: 2,
      now: DateTime(2026, 12, 23, 22, 0),
    );
    expect(id, greaterThan(0));
    var active = await ReflectDb.activeExperiments(db);
    expect(active.length, 1);
    expect(active.first.dueDate, '2026-12-25');
    await ReflectDb.settleExperiment(db, id, status: 'done');
    active = await ReflectDb.activeExperiments(db);
    expect(active, isEmpty);
    final recent = await ReflectDb.recentExperiments(db);
    expect(recent.first.status, 'done');
    expect(recent.first.statusLabel, '有效');
    await db.close();
  });

  test('同一分钟多条电量的老数据：证据包只留最后一档', () async {
    final db = await _memDb();
    await db.insert('battery_logs',
        {'at': '2026-12-23T15:08:00.000', 'tier': 1, 'source': 'home'});
    await db.insert('battery_logs',
        {'at': '2026-12-23T15:08:20.000', 'tier': 2, 'source': 'home'});
    await db.insert('battery_logs',
        {'at': '2026-12-23T15:08:40.000', 'tier': 0, 'source': 'home'});
    final pack = await buildReviewPack(db,
        date: '2026-12-23', now: DateTime(2026, 12, 23, 15, 20));
    final lines = pack.text.split('\n').where((l) => l.contains('电量记成')).toList();
    expect(lines.length, 1);
    expect(lines.first, contains('累'));
    expect(lines.first, contains('15:08'));
    await db.close();
  });

  test('电量分档统计：按开始时的档位分组，未记录的旧执行单列', () async {
    final db = await _memDb();
    final rid = await db.insert('routines', {
      'name': '写 20 分钟',
      'kind': 'charge',
      'icon': 'ev_write',
      'window_start': 480,
      'window_end': 720,
      'weekdays': '',
      'end_condition': '做完',
      'min_energy': 0,
      'quota_per_day': 1,
      'mode': 'steps',
      'open_package': '',
      'open_url': '',
      'material': '',
      'sort_order': 0,
      'active_version': 1,
      'created_at': '2026-12-01T00:00:00.000',
      'enabled': 1,
    });
    Future<void> addRun(String date, int tier, bool done) async {
      await db.insert('routine_runs', {
        'routine_id': rid,
        'version': 1,
        'date': date,
        'started_at': '${date}T10:00:00.000',
        'ended_at': '${date}T10:05:00.000',
        'done_steps': done ? 2 : 1,
        'total_steps': 2,
        'aborted_at': 0,
        'feel': 1,
        'completed': done ? 1 : 0,
        'quick': 0,
        'source': 'pick',
        'abort_reason': '',
        'step_log': '',
        'start_tier': tier,
      });
    }

    await addRun('2026-12-20', 0, false);
    await addRun('2026-12-21', 0, true);
    await addRun('2026-12-22', 0, false);
    await addRun('2026-12-21', 2, true);
    await addRun('2026-12-22', 2, true);
    await addRun('2026-12-22', -1, false);

    final stats = await batteryTierStats(db, now: DateTime(2026, 12, 23, 12));
    expect(stats.map((s) => s.label).toList(), ['未记录', '累', '清醒']);
    final lei = stats.firstWhere((s) => s.label == '累');
    expect(lei.started, 3);
    expect(lei.done, 1);
    expect(lei.rate, 33);
    final xing = stats.firstWhere((s) => s.label == '清醒');
    expect(xing.rate, 100);
    expect(xing.weak, isTrue); // 只有 2 次

    final pack = await buildReviewPack(db,
        date: '2026-12-23', now: DateTime(2026, 12, 23, 12));
    expect(pack.text, contains('累：开始 3 次，完成 1 次（33%）'));
    expect(pack.text, contains('清醒：开始 2 次，完成 2 次（100%）（样本少）'));
    await db.close();
  });
}
