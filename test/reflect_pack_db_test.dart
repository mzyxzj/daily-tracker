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
    expect(pack.text, contains('其余 1 个事件无异常：推 1 次 · 完 0 次'));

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

  test('结局判定：只有明确点过按钮才算中断，其余归未结算/误触', () {
    expect(RoutineDb.endStateOf({'completed': 1}), 'done');
    // 新版显式写了结局，原样返回
    expect(RoutineDb.endStateOf({'end_state': 'unset', 'completed': 0}), 'unset');
    // 旧版 dispose 写的「自动收掉」不算中断
    expect(
        RoutineDb.endStateOf({
          'completed': 0,
          'abort_reason': '离开太久自动收掉',
          'aborted_at': 3,
          'feel': -1,
        }),
        'unset');
    // 旧版「太难了，先停」：有 aborted_at 且体感=2
    expect(
        RoutineDb.endStateOf({
          'completed': 0,
          'abort_reason': '',
          'aborted_at': 2,
          'feel': 2,
        }),
        'aborted');
    // 旧版 dispose 补记：只有 aborted_at，没有体感
    expect(
        RoutineDb.endStateOf({
          'completed': 0,
          'abort_reason': '',
          'aborted_at': 2,
          'feel': -1,
        }),
        'unset');
    // 还没结束
    expect(RoutineDb.endStateOf({'completed': 0, 'started_at': 'x'}), '');
  });

  test('老数据回填：秒退归误触，自动收掉归未结算', () async {
    final db = await _memDb();
    final rid = await db.insert('routines', {
      'name': '听音乐',
      'kind': 'charge',
      'icon': 'ev_music',
      'window_start': 0,
      'window_end': 1440,
      'weekdays': '',
      'end_condition': '听完',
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
    final idDiscard = await db.insert('routine_runs', {
      'routine_id': rid,
      'version': 1,
      'date': '2026-12-22',
      'started_at': '2026-12-22T13:56:00.000',
      'ended_at': '2026-12-22T13:56:01.000',
      'done_steps': 0,
      'total_steps': 1,
      'aborted_at': 1,
      'feel': -1,
      'completed': 0,
      'abort_reason': '',
      'step_log': '',
    });
    final idUnset = await db.insert('routine_runs', {
      'routine_id': rid,
      'version': 1,
      'date': '2026-12-22',
      'started_at': '2026-12-22T09:14:00.000',
      'ended_at': '2026-12-22T11:08:00.000',
      'done_steps': 0,
      'total_steps': 1,
      'aborted_at': 1,
      'feel': -1,
      'completed': 0,
      'abort_reason': '离开太久自动收掉',
      'step_log': '',
    });
    await RoutineDb.backfillEndState(db);
    final a = await db.query('routine_runs', where: 'id = ?', whereArgs: [idDiscard]);
    final b = await db.query('routine_runs', where: 'id = ?', whereArgs: [idUnset]);
    expect('${a.first['end_state']}', 'discard');
    expect('${b.first['end_state']}', 'unset');

    // 补结算：做完了 / 没做 / 误点
    await RoutineDb.resolveUnsettled(db, idUnset, kEndDone);
    final c = await db.query('routine_runs', where: 'id = ?', whereArgs: [idUnset]);
    expect('${c.first['end_state']}', 'done');
    expect('${c.first['completed']}', '1');
    await db.close();
  });

  test('证据包：误触折叠不占行，未结算不写成中断，中断才有断点', () async {
    final db = await _memDb();
    final rid = await db.insert('routines', {
      'name': '听音乐',
      'kind': 'charge',
      'icon': 'ev_music',
      'window_start': 0,
      'window_end': 1440,
      'weekdays': '',
      'end_condition': '听完',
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
      'steps_json': '[{"text":"打开网易云音乐","secs":0}]',
      'created_at': '2026-12-01T00:00:00.000',
    });
    Future<void> add(String start, String end, String state,
        {int abortedAt = 0, String reason = '', int feel = -1}) async {
      await db.insert('routine_runs', {
        'routine_id': rid,
        'version': 1,
        'date': '2026-12-23',
        'started_at': '2026-12-23T$start:00.000',
        'ended_at': '2026-12-23T$end:00.000',
        'done_steps': 0,
        'total_steps': 1,
        'aborted_at': abortedAt,
        'feel': feel,
        'completed': 0,
        'abort_reason': reason,
        'step_log': '',
        'quick': 0,
        'source': 'pick',
        'start_tier': 1,
        'end_state': state,
      });
    }

    await add('13:56', '13:56', 'discard');
    await add('13:57', '13:57', 'discard');
    await add('09:14', '11:08', 'unset');
    await add('15:00', '15:05', 'aborted',
        abortedAt: 1, reason: '太累了', feel: 2);

    final pack = await buildReviewPack(db,
        date: '2026-12-23', now: DateTime(2026, 12, 23, 16));
    expect(pack.text, contains('另有 2 次点开又立刻退出（误触，未计入任何统计）'));
    expect(pack.text, contains('未结算（没点按钮就离开，不代表没做）'));
    expect(pack.text, contains('中途停下（点了「这次不做了」'));
    // 只有那一条真正的中断才有断点，且断点不会把误触算进去
    expect(pack.text, isNot(contains('第 1 步 ×2')));
    await db.close();
  });

  test('V6.18 反馈上下文：拒绝连点合并、电量来路、曝光节流、完成来源', () async {
    final db = await _memDb();
    final t0 = DateTime(2026, 12, 23, 10, 0);
    await BatteryDb.set(db, 0, source: 'home', at: t0);

    // 三次连点（10 秒内）算一次滑走；from_id 只在第一条上留。
    await RoutineDb.recordReject(db, 7, now: t0.add(const Duration(seconds: 10)));
    await RoutineDb.recordReject(db, 7, fromId: 3, now: t0.add(const Duration(seconds: 20)));
    await RoutineDb.recordReject(db, 7, now: t0.add(const Duration(seconds: 30)));
    // 过了合并窗口（3 分钟后）再拒一次：单独记一行。
    await RoutineDb.recordReject(db, 7, now: t0.add(const Duration(minutes: 3)));
    // 5 小时后：电量已过期，只能算推测。
    await RoutineDb.recordReject(db, 7, now: DateTime(2026, 12, 23, 15, 0));

    var rows = await db.query('routine_feedback',
        where: 'signal = ?', whereArgs: [kFbRejected], orderBy: 'id ASC');
    expect(rows.length, 3);
    expect(rows[0]['rej_n'], 3);
    expect(rows[1]['rej_n'], 1);
    expect(rows[0]['tier_src'], kTierManual);
    expect(rows[2]['tier_src'], kTierGuessed);

    // 曝光：30 分钟内不重复计，超过才算新的一次。
    await RoutineDb.recordShown(db, 7, now: t0);
    await RoutineDb.recordShown(db, 7, now: t0.add(const Duration(minutes: 10)));
    await RoutineDb.recordShown(db, 7, now: t0.add(const Duration(minutes: 45)));
    final shown = await db.query('routine_feedback',
        where: 'signal = ?', whereArgs: [kFbShown]);
    expect(shown.length, 2);

    await RoutineDb.recordFeedback(db, 7, kFbDone, now: t0.add(const Duration(hours: 1)), via: 'choose');
    final done = await db.query('routine_feedback',
        where: 'signal = ?', whereArgs: [kFbDone], limit: 1);
    expect(done.first['via'], 'choose');

    // 库里 3 条拒绝（4 下点击）+ 2 条曝光 + 1 次完成 = 6 行；
    // 学习分去掉同天重复曝光、把 3 分钟内的两次拒当一轮 → 只剩 4 条样本。
    final learnRows = await db.query('routine_feedback',
        columns: ['routine_id', 'signal', 'energy', 'slot', 'at'],
        where: 'at >= ?', whereArgs: ['2026-12-22']);
    expect(learnRows.length, 6);
    final score = computeLearnScores(learnRows, 0, 0)[7];
    expect(score, isNotNull);
    expect(score!.n, 4);
    await db.close();
  });

  test('学习分：同一天连拒只罚一次，曝光按天只算一次', () async {
    List<Map<String, dynamic>> rowsFor(int rejectGapMin, int shownCount) => [
          for (var i = 0; i < 4; i++)
            {
              'routine_id': 1,
              'signal': kFbRejected,
              'energy': 1,
              'slot': 0,
              'at': '2026-12-23T10:${(i * rejectGapMin).toString().padLeft(2, '0')}:00.000',
            },
          for (var i = 0; i < shownCount; i++)
            {
              'routine_id': 1,
              'signal': kFbShown,
              'energy': 1,
              'slot': 0,
              'at': '2026-12-23T11:0$i:00.000',
            },
          for (var i = 0; i < 3; i++)
            {
              'routine_id': 1,
              'signal': kFbDone,
              'energy': 1,
              'slot': 0,
              'at': '2026-12-0${i + 1}T09:00:00.000',
            },
        ];

    // 4 次拒在 2 分钟内 → 折成 1 次；5 条曝光同一天 → 折成 1 次。
    final burst = computeLearnScores(rowsFor(2, 5), 1, 0)[1]!;
    expect(burst.n, 1 + 1 + 3);
    // 4 次拒散在 4 天 → 各算 1 次。
    final spread = rowsFor(2, 5);
    for (var i = 0; i < 4; i++) {
      spread[i]['at'] = '2026-12-2${i}T10:00:00.000';
    }
    final spreadScore = computeLearnScores(spread, 1, 0)[1]!;
    expect(spreadScore.n, greaterThan(burst.n));
  });

  test('V6.18 今日推荐与反应：口径分开、带连点与拒后去向', () async {
    final db = await _memDb();
    const date = '2026-12-23';
    final a = await db.insert('routines', {
      'name': '接水喝',
      'created_at': '2026-12-01T00:00:00.000',
    });
    final b = await db.insert('routines', {
      'name': '听音乐',
      'created_at': '2026-12-01T00:00:00.000',
    });
    await BatteryDb.set(db, 1, source: 'home', at: DateTime(2026, 12, 23, 9, 50));

    await RoutineDb.recordShown(db, a, now: DateTime(2026, 12, 23, 10, 0));
    await RoutineDb.recordShown(db, a, now: DateTime(2026, 12, 23, 11, 0));
    await RoutineDb.recordReject(db, a, now: DateTime(2026, 12, 23, 10, 1));
    await RoutineDb.recordReject(db, a, now: DateTime(2026, 12, 23, 10, 1, 5));
    await RoutineDb.recordReject(db, a, now: DateTime(2026, 12, 23, 10, 1, 10));
    await db.insert('routine_runs', {
      'routine_id': b,
      'version': 1,
      'date': date,
      'started_at': '2026-12-23T10:01:20.000',
      'ended_at': '2026-12-23T10:05:00.000',
      'done_steps': 1,
      'total_steps': 1,
      'feel': 0,
      'completed': 1,
      'source': 'reject',
      'end_state': kEndDone,
    });
    await RoutineDb.recordFeedback(db, a, kFbDone,
        energy: 1, now: DateTime(2026, 12, 23, 14, 0), via: 'pick');
    await RoutineDb.recordFeedback(db, a, kFbDone,
        energy: 1, now: DateTime(2026, 12, 23, 15, 0), via: 'choose');

    final pack =
        await buildReviewPack(db, date: date, now: DateTime(2026, 12, 23, 16));
    expect(pack.text, contains('接水喝｜推 2 · 拒 1 · 完 2（推荐 1 · 自己挑 1）'));
    expect(pack.text,
        contains('拒 10:01｜一般（手记），连点 3 次 → 20 秒后开始「听音乐」'));
    await db.close();
  });

  test('V6.18 老反馈：升级前连点的多条拒绝，读出来也折成一次', () async {
    final db = await _memDb();
    const date = '2026-12-23';
    final a = await db.insert('routines', {
      'name': '接水喝',
      'created_at': '2026-12-01T00:00:00.000',
    });
    await BatteryDb.set(db, 1, source: 'home', at: DateTime(2026, 12, 23, 9, 0));
    // 旧版写入：没有 tier_src / rej_n，点三下就是三条。
    for (final s in ['10', '25', '40']) {
      await db.insert('routine_feedback', {
        'routine_id': a,
        'at': '2026-12-23T09:10:$s.000',
        'signal': kFbRejected,
        'energy': 1,
        'slot': 0,
        'note': '',
      });
    }
    // 旧版完成反馈同样没记 via：要靠当天 14:00 那条执行记录（自己挑的）补出来。
    await db.insert('routine_runs', {
      'routine_id': a,
      'version': 1,
      'date': date,
      'started_at': '2026-12-23T14:00:00.000',
      'ended_at': '2026-12-23T14:05:00.000',
      'done_steps': 2,
      'total_steps': 2,
      'feel': 0,
      'completed': 1,
      'source': 'choose',
      'end_state': kEndDone,
    });
    await db.insert('routine_feedback', {
      'routine_id': a,
      'at': '2026-12-23T14:05:10.000',
      'signal': kFbDone,
      'energy': 1,
      'slot': 1,
      'note': '',
    });
    final pack =
        await buildReviewPack(db, date: date, now: DateTime(2026, 12, 23, 16));
    expect(pack.text, contains('接水喝｜拒 1 · 完 1（自己挑 1）'));
    expect(pack.text,
        contains('拒 09:10｜一般（推测），连点 3 次 → 之后 10 分钟没开始任何事'));
    await db.close();
  });

  test('V6.19 需关注：推按轮次、0推浮出、异常排序、正常折叠', () async {
    final db = await _memDb();
    const date = '2026-12-23';
    final now = DateTime(2026, 12, 23, 16, 0);

    Future<int> addRoutine(String name, {int ws = 0, int we = 0}) {
      return db.insert('routines', {
        'name': name,
        'kind': 'neutral',
        'icon': 'ev_test',
        'window_start': ws,
        'window_end': we,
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
    }

    // 接水喝：同一天连露 3 次（中间没动作）只算 1 轮；拒后重推才算新的一轮。
    final a = await addRoutine('接水喝');
    for (final hm in [[9, 0], [9, 10], [9, 20], [9, 30], [10, 0]]) {
      await RoutineDb.recordShown(db, a,
          now: DateTime(2026, 12, 23, hm[0], hm[1]));
    }
    for (final hm in [[9, 21], [9, 31], [10, 1]]) {
      await RoutineDb.recordFeedback(db, a, kFbRejected,
          now: DateTime(2026, 12, 23, hm[0], hm[1]));
    }
    // 两次自己挑的完成。
    for (final d in [22, 23]) {
      await db.insert('routine_runs', {
        'routine_id': a,
        'version': 1,
        'date': '2026-12-$d',
        'started_at': '2026-12-$d' 'T14:00:00.000',
        'ended_at': '2026-12-$d' 'T14:05:00.000',
        'done_steps': 1,
        'total_steps': 1,
        'feel': 1,
        'completed': 1,
        'source': 'choose',
        'end_state': kEndDone,
      });
    }

    // 拉伸：5 天都推、其中 4 天拒 → 拒/推 80%（样本 ≥5 才写百分比）。
    final b = await addRoutine('拉伸');
    for (final d in [18, 19, 20, 21, 22]) {
      await RoutineDb.recordShown(db, b,
          now: DateTime(2026, 12, d, 9, 0));
      if (d < 22) {
        await RoutineDb.recordFeedback(db, b, kFbRejected,
            now: DateTime(2026, 12, d, 9, 1));
      }
    }

    // 听音乐：时段开着（18:30–23:00，今天还没到点 → 近 6 天），但一次都没被推。
    await addRoutine('听音乐', ws: 18 * 60 + 30, we: 23 * 60);

    // 整理：正常事件，应被折叠。
    final c = await addRoutine('整理');
    for (final d in [21, 22]) {
      await RoutineDb.recordShown(db, c,
          now: DateTime(2026, 12, d, 10, 0));
      await RoutineDb.recordFeedback(db, c, kFbDone,
          now: DateTime(2026, 12, d, 10, 30));
      await db.insert('routine_runs', {
        'routine_id': c,
        'version': 1,
        'date': '2026-12-$d',
        'started_at': '2026-12-$d' 'T10:05:00.000',
        'ended_at': '2026-12-$d' 'T10:30:00.000',
        'done_steps': 1,
        'total_steps': 1,
        'feel': 1,
        'completed': 1,
        'source': 'pick',
        'end_state': kEndDone,
      });
    }

    final pack = await buildReviewPack(db, date: date, now: now);
    final t = pack.text.substring(pack.text.indexOf('近 7 天需关注'));
    expect(t, contains('近 7 天需关注'));
    expect(t, contains('推=轮次'));
    // 接水喝：推 3 轮（1 天），拒 3 次，开始 2 次，完 2 次。
    expect(t, contains('「接水喝」'));
    expect(t, contains('推 3 次（1 天） · 拒 3 次 · 开始 2 次 · 完 2 次'));
    expect(t, contains('异常：拒 3/3 轮（样本少，先看数）'));
    // 拉伸：样本满 5，写百分比。
    expect(t, contains('推 5 次（5 天） · 拒 4 次'));
    expect(t, contains('异常：拒/推 80%（4/5）'));
    // 听音乐：0 推。
    expect(t, contains('「听音乐」'));
    expect(t, contains('异常：时段开着 6 天，一次都没被推过'));
    // 排序：拒/推 80% (4.6) > 0 推 (4.0) > 拒 3/3 样本少 (2.5)。
    expect(t.indexOf('「拉伸」'), lessThan(t.indexOf('「听音乐」')));
    expect(t.indexOf('「听音乐」'), lessThan(t.indexOf('「接水喝」')));
    // 正常事件折叠，不展开。
    expect(t, contains('其余 1 个事件无异常：推 2 次 · 完 2 次'));
    expect(t, isNot(contains('「整理」')));
    await db.close();
  });

  test('V6.19 需关注：中断+断点合并，样本少不写百分比', () async {
    final db = await _memDb();
    const date = '2026-12-23';
    final now = DateTime(2026, 12, 23, 23, 50);

    final r = await db.insert('routines', {
      'name': '听音乐',
      'kind': 'charge',
      'icon': 'ev_test',
      'window_start': 18 * 60 + 30,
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
      'routine_id': r,
      'version': 1,
      'steps_json': '[{"text":"打开"},{"text":"选歌"}]',
      'created_at': '2026-12-01T00:00:00.000',
    });
    // 3 次开始：2 次都断在第 2 步「选歌」，1 次做完。
    for (final d in [21, 22, 23]) {
      await db.insert('routine_runs', {
        'routine_id': r,
        'version': 1,
        'date': '2026-12-$d',
        'started_at': '2026-12-$d' 'T19:00:00.000',
        'ended_at': '2026-12-$d' 'T19:05:00.000',
        'done_steps': d == 23 ? 2 : 1,
        'total_steps': 2,
        'feel': -1,
        'completed': d == 23 ? 1 : 0,
        'source': 'choose',
        'end_state': d == 23 ? kEndDone : kEndAborted,
        'aborted_at': d == 23 ? 0 : 2,
        'abort_reason': d == 23 ? '' : 'hard',
      });
    }

    final pack = await buildReviewPack(db, date: date, now: now);
    final t = pack.text;
    expect(t, contains('开始 3 次 · 完 1 次 · 中断 2 次'));
    expect(t, contains('异常：'));
    expect(t, contains('中断 2/3（样本少，先看数）'));
    expect(t, contains('断点集中在第 2 步「选歌」×2'));
    // 样本不到 5 不写 67%。
    expect(t, isNot(contains('67%')));
    await db.close();
  });

  test('V6.20 事件能挂到规划目标：保存读取 plan_goal', () async {
    final db = await _memDb();
    final def = RoutineDef(
      id: 0,
      name: '接水喝',
      kind: 'neutral',
      icon: 'ev_test',
      windowStart: 0,
      windowEnd: 0,
      weekdays: '',
      endCondition: '做完',
      minEnergy: 0,
      quotaPerDay: 1,
      mode: 'steps',
      openPackage: '',
      openUrl: '',
      activeVersion: 1,
      material: '',
      planGoal: '科技树 › 健康 › 体重减到105斤',
    );
    final res = await RoutineDb.save(
      db,
      def: def,
      steps: const [RoutineStep('喝一杯水')],
      quickSteps: const [],
    );
    final loaded = await RoutineDb.load(db);
    final r = loaded.firstWhere((x) => x.id == res.id);
    expect(r.planGoal, '科技树 › 健康 › 体重减到105斤');
    await db.close();
  });

  test('V6.20 今日目标对照：按目标聚合，规划外单列', () async {
    final db = await _memDb();
    const date = '2026-12-23';
    final now = DateTime(2026, 12, 23, 22, 0);
    Future<int> addRoutine(String name, String goal) {
      return db.insert('routines', {
        'name': name,
        'kind': 'neutral',
        'icon': 'ev_test',
        'window_start': 0,
        'window_end': 0,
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
        'plan_goal': goal,
      });
    }

    final a = await addRoutine('接水喝', '科技树 › 健康 › 体重减到105斤');
    final b = await addRoutine('听音乐', '');
    final c = await addRoutine('称体重', '科技树 › 健康 › 体重减到105斤');
    final d = await addRoutine('未做的目标事件', '医疗 › 预防 › 戒短视频');
    // 今天：接水喝做完、听音乐做完、称体重中断；戒短视频相关没动。
    for (final e in [
      [a, 'done', 1],
      [b, 'done', 1],
      [c, 'aborted', 1],
    ]) {
      final rid = e[0] as int;
      final st = e[1] as String;
      final done = (e[2] as int) == 1 && st == 'done';
      await db.insert('routine_runs', {
        'routine_id': rid,
        'version': 1,
        'date': date,
        'started_at': '2026-12-23T10:00:00.000',
        'ended_at': '2026-12-23T10:05:00.000',
        'done_steps': done ? 1 : 1,
        'total_steps': 1,
        'feel': st == 'done' ? 1 : 2,
        'completed': done ? 1 : 0,
        'source': 'choose',
        'end_state': st,
        'aborted_at': st == 'aborted' ? 1 : 0,
      });
    }

    final pack = await buildReviewPack(db, date: date, now: now);
    final t = pack.text;
    expect(t, contains('今日目标对照'));
    expect(t,
        contains('科技树 › 健康 › 体重减到105斤：接水喝、称体重（2 件，完成 1）'));
    expect(t, contains('今天没动：医疗 › 预防 › 戒短视频'));
    expect(t, contains('规划外（没挂目标）：听音乐（共 1 件）'));
    await db.close();
  });

  test('V6.24.1 到点提醒完成：来源显示「到点提醒」而不是「来源不详」', () async {
    final db = await _memDb();
    const date = '2026-12-23';
    final a = await db.insert('routines', {
      'name': '接水喝',
      'created_at': '2026-12-01T00:00:00.000',
    });
    await BatteryDb.set(db, 1, source: 'home', at: DateTime(2026, 12, 23, 9, 50));
    await RoutineDb.recordFeedback(db, a, kFbDone,
        energy: 1, now: DateTime(2026, 12, 23, 10, 0), via: 'reminder');

    final pack =
        await buildReviewPack(db, date: date, now: DateTime(2026, 12, 23, 16));
    expect(pack.text, contains('接水喝｜完 1（到点提醒 1）'));
    expect(pack.text, isNot(contains('来源不详')));
    await db.close();
  });

  test('步骤计时完成：来源显示「步骤计时」而不是「来源不详」', () async {
    final db = await _memDb();
    const date = '2026-12-23';
    final a = await db.insert('routines', {
      'name': '拉伸',
      'created_at': '2026-12-01T00:00:00.000',
    });
    await BatteryDb.set(db, 1, source: 'home', at: DateTime(2026, 12, 23, 9, 50));
    await RoutineDb.recordFeedback(db, a, kFbDone,
        energy: 1, now: DateTime(2026, 12, 23, 10, 0), via: 'timer');

    final pack =
        await buildReviewPack(db, date: date, now: DateTime(2026, 12, 23, 16));
    expect(pack.text, contains('拉伸｜完 1（步骤计时 1）'));
    expect(pack.text, isNot(contains('来源不详')));
    await db.close();
  });
}
