// 事件（routine）：文化模块的新单位。
//
// 原来的推荐单位是「一条视频」，但人纠结的是「现在干什么」，不是「看哪条视频」。
// 所以单位改成事件（运动 / 短剧 / 手游 / 学习），内容退化成事件里的素材。
// 每个事件带三样东西：时间窗、结束条件、每日配额——这三样是抖音给不了的东西。
//
// 工具包 = 事件的执行脚本，有版本号；执行记录决定下一版怎么改。

import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import 'routine_tool.dart';

/// 事件类型。用「耗电 / 回电」而不是「学习 / 娱乐」，
/// 因为这两个词能直接对上「前额叶电量」，不会出现「累的时候被推深蹲」。
enum RoutineKind { drain, charge, neutral }

RoutineKind kindOf(String s) {
  switch (s) {
    case 'drain':
      return RoutineKind.drain;
    case 'charge':
      return RoutineKind.charge;
    default:
      return RoutineKind.neutral;
  }
}

/// 时间模板：「上班 08:30–17:30」这种，用户自己攒。
///
/// 内置的四档只是个起点——真实作息里「上班」不在 9 点整开始，
/// 所以模板必须能改、能加、能删。存 ui_states，不占表。
class TimePreset {
  final String label;
  final int start; // 从 0:00 起的分钟数
  final int end;
  const TimePreset(this.label, this.start, this.end);

  Map<String, dynamic> toJson() => {'label': label, 'start': start, 'end': end};

  static TimePreset? fromJson(dynamic m) {
    if (m is! Map) return null;
    final label = '${m['label'] ?? ''}'.trim();
    final s = (m['start'] as num?)?.toInt();
    final e = (m['end'] as num?)?.toInt();
    if (label.isEmpty || s == null || e == null) return null;
    if (s < 0 || s > 1439 || e < 0 || e > 1439) return null;
    return TimePreset(label, s, e);
  }
}

String hhmm(int minutes) {
  final m = minutes % 1440;
  final h = (m ~/ 60).toString().padLeft(2, '0');
  return '$h:${(m % 60).toString().padLeft(2, '0')}';
}

const List<TimePreset> kDefaultTimePresets = [
  TimePreset('早上', 7 * 60, 10 * 60),
  TimePreset('白天', 9 * 60, 18 * 60),
  TimePreset('上班', 8 * 60 + 30, 17 * 60 + 30),
  TimePreset('晚上', 19 * 60, 23 * 60),
  TimePreset('睡前', 21 * 60 + 30, 30),
];

/// 给新存的模板起个名。认得出来的给中文，认不出来就退回「08:30–17:30」。
String suggestPresetName(int start, int end) {
  bool near(int v, int t, int tol) => (v - t).abs() <= tol;
  if (near(start, 8 * 60 + 30, 40) && near(end, 17 * 60 + 30, 40)) return '上班';
  if (start >= 11 * 60 && start < 13 * 60 && end <= 15 * 60) return '午休';
  if (start >= 6 * 60 && start < 9 * 60 && end <= 11 * 60) return '早上';
  if (start >= 9 * 60 && start < 12 * 60 && end >= 17 * 60 && end <= 19 * 60) {
    return '白天';
  }
  if (start >= 21 * 60 && end <= 2 * 60) return '睡前';
  if (start >= 18 * 60 && start < 22 * 60 && end <= 24 * 60) return '晚上';
  return '${hhmm(start)}–${hhmm(end)}';
}

class RoutineStep {
  final String text;
  final int secs;
  final int counts;
  final String ref;
  const RoutineStep(this.text, {this.secs = 0, this.counts = 0, this.ref = ''});

  Map<String, dynamic> toJson() =>
      {'text': text, 'secs': secs, 'counts': counts, 'ref': ref};

  static RoutineStep fromJson(Map m) => RoutineStep(
        '${m['text'] ?? ''}',
        secs: (m['secs'] as num?)?.toInt() ?? 0,
        counts: (m['counts'] as num?)?.toInt() ?? 0,
        ref: '${m['ref'] ?? ''}',
      );

  String get detail =>
      secs > 0 ? '$secs 秒' : (counts > 0 ? '$counts 个' : '');
}

class RoutineVersion {
  final int routineId;
  final int version;
  final List<RoutineStep> steps;
  final String source;
  final String note;
  final String createdAt;
  const RoutineVersion({
    required this.routineId,
    required this.version,
    required this.steps,
    this.source = 'seed',
    this.note = '',
    this.createdAt = '',
  });
}

class RoutineDef {
  final int id;
  final String name;
  final String kind; // drain / charge / neutral
  final String icon;
  final int windowStart; // 从 0:00 起的分钟数
  final int windowEnd;
  final String weekdays; // '' = 每天；'1,2,3' = 周一至周三（1=周一）
  final String endCondition;
  final int minEnergy; // 0 累 / 1 一般 / 2 清醒
  final int quotaPerDay;
  final String mode; // steps / open
  final String openPackage;
  final String openAppName; // 给人看的名字（「蓝色星原：旅谣」），包名只给系统
  final String openUrl;
  final int activeVersion;
  final String material; // '' / 'culture'：这条事件要不要从文化库里取素材
  final bool enabled; // 关掉只是不推，历史还在
  final List<RoutineStep> quickSteps; // 2 分钟版：累的时候只做这几步

  const RoutineDef({
    required this.id,
    required this.name,
    required this.kind,
    required this.icon,
    required this.windowStart,
    required this.windowEnd,
    required this.weekdays,
    required this.endCondition,
    required this.minEnergy,
    required this.quotaPerDay,
    required this.mode,
    required this.openPackage,
    this.openAppName = '',
    required this.openUrl,
    required this.activeVersion,
    required this.material,
    this.enabled = true,
    this.quickSteps = const [],
  });

  RoutineKind get k => kindOf(kind);
  bool get isOpen => mode == 'open';
  bool get hasQuick => !isOpen && quickSteps.isNotEmpty;

  /// 时间窗。start > end 表示跨零点（睡前那种）。
  bool inWindow(DateTime now) {
    if (weekdays.trim().isNotEmpty) {
      final wd = now.weekday.toString();
      if (!weekdays.split(',').map((e) => e.trim()).contains(wd)) {
        return false;
      }
    }
    final m = now.hour * 60 + now.minute;
    if (windowStart == windowEnd) return true;
    if (windowStart < windowEnd) return m >= windowStart && m < windowEnd;
    return m >= windowStart || m < windowEnd;
  }

  /// 距离窗口关闭还有多少分钟（跨零点时按当天剩余算）。
  int minutesLeft(DateTime now) {
    final m = now.hour * 60 + now.minute;
    if (windowStart == windowEnd) return 24 * 60;
    if (windowStart < windowEnd) return (windowEnd - m).clamp(0, 24 * 60);
    if (m >= windowStart) return (24 * 60 - m) + windowEnd;
    return (windowEnd - m).clamp(0, 24 * 60);
  }

  String get windowLabel =>
      '${_hm(windowStart)}–${_hm(windowEnd)}';

  static String _hm(int minutes) {
    final m = minutes % (24 * 60);
    final h = m ~/ 60;
    final mi = m % 60;
    return '${h.toString().padLeft(2, '0')}:${mi.toString().padLeft(2, '0')}';
  }

  String get kindLabel {
    switch (k) {
      case RoutineKind.drain:
        return '耗电';
      case RoutineKind.charge:
        return '回电';
      default:
        return '中性';
    }
  }

  /// '1,2,3' → '周一、周二、周三'；空 → '每天'。
  String get weekdaysLabel {
    final raw = weekdays.trim();
    if (raw.isEmpty) return '每天';
    const names = ['一', '二', '三', '四', '五', '六', '日'];
    final ds = <String>[];
    for (final p in raw.split(',')) {
      final v = int.tryParse(p.trim());
      if (v != null && v >= 1 && v <= 7) ds.add('周${names[v - 1]}');
    }
    return ds.isEmpty ? '每天' : ds.join('、');
  }
}

class RoutineRun {
  final int id;
  final int routineId;
  final int version;
  final String date;
  final String startedAt;
  final String endedAt;
  final int doneSteps;
  final int totalSteps;
  final int abortedAt; // 0 = 没中断
  final int feel; // -1 没打分 / 0 太简单 / 1 刚好 / 2 太难
  final bool completed;

  const RoutineRun({
    required this.id,
    required this.routineId,
    required this.version,
    required this.date,
    required this.startedAt,
    this.endedAt = '',
    this.doneSteps = 0,
    this.totalSteps = 0,
    this.abortedAt = 0,
    this.feel = -1,
    this.completed = false,
  });

  static RoutineRun fromRow(Map row) => RoutineRun(
        id: (row['id'] as num?)?.toInt() ?? 0,
        routineId: (row['routine_id'] as num?)?.toInt() ?? 0,
        version: (row['version'] as num?)?.toInt() ?? 1,
        date: '${row['date'] ?? ''}',
        startedAt: '${row['started_at'] ?? ''}',
        endedAt: '${row['ended_at'] ?? ''}',
        doneSteps: (row['done_steps'] as num?)?.toInt() ?? 0,
        totalSteps: (row['total_steps'] as num?)?.toInt() ?? 0,
        abortedAt: (row['aborted_at'] as num?)?.toInt() ?? 0,
        feel: (row['feel'] as num?)?.toInt() ?? -1,
        completed: (row['completed'] as num?)?.toInt() == 1,
      );
}

/// 一条推荐结果。只给一条——这是「消除选择」的全部实现。
class RoutinePick {
  final RoutineDef routine;
  final RoutineVersion version;
  final String reason;
  final List<RoutineDef> others;

  const RoutinePick({
    required this.routine,
    required this.version,
    required this.reason,
    this.others = const [],
  });
}

/// 存完的结果：改了步骤就会升版本，界面用它告诉用户「现在是 v3」。
class RoutineSaveResult {
  final int id;
  final int version;
  const RoutineSaveResult({required this.id, required this.version});
}

String _dateKey(DateTime t) =>
    '${t.year.toString().padLeft(4, '0')}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

/// 没手动选过电量时，按时间段猜一个。
/// 100 分制没人测得准，三档才是人真实的感受粒度。
int guessEnergy(DateTime now) {
  final h = now.hour;
  if (h >= 6 && h < 11) return 2; // 早上：清醒
  if (h >= 11 && h < 19) return 1; // 白天：一般
  if (h >= 19 && h < 23) return 1; // 晚上：一般（够运动，不够攻坚）
  return 0; // 深夜：累
}

/// 挑一条。返回 null 表示这个点没有安排。
RoutinePick? pickRoutine({
  required List<RoutineDef> all,
  required Map<int, RoutineVersion> versions,
  required List<RoutineRun> runsToday,
  required int energy,
  required DateTime now,
}) {
  final candidates = <RoutineDef>[];
  final scores = <int, double>{};
  final reasons = <int, String>{};

  for (final r in all) {
    if (!r.enabled) continue;
    if (!r.inWindow(now)) continue;
    if (energy < r.minEnergy) continue;
    final used =
        runsToday.where((x) => x.routineId == r.id && x.completed).length;
    if (used >= r.quotaPerDay) continue;

    var s = 100.0;
    switch (r.k) {
      case RoutineKind.drain:
        // 耗电的事要在还有余力的时候做；累的时候直接不候选。
        s += energy >= 2 ? 30 : 12;
        break;
      case RoutineKind.charge:
        // 回电的事越累越该做；清醒时让位给正事。
        s += energy == 0 ? 34 : (energy == 1 ? 8 : -8);
        break;
      case RoutineKind.neutral:
        s += 4;
        break;
    }
    if (used == 0) s += 8;
    if (r.minutesLeft(now) <= 90) s += 12; // 窗口快关了，加急

    final bits = <String>[];
    bits.add('${r.windowLabel} 这一档');
    if (used == 0) {
      bits.add('今天还没做');
    } else {
      bits.add('今天第 ${used + 1} 次（上限 ${r.quotaPerDay}）');
    }
    if (r.k == RoutineKind.charge && energy == 0) {
      bits.add('你现在电量低，只适合回电');
    }
    if (r.minutesLeft(now) <= 90) {
      bits.add('还剩 ${r.minutesLeft(now)} 分钟窗口');
    }
    reasons[r.id] = bits.join(' · ');
    scores[r.id] = s;
    candidates.add(r);
  }

  if (candidates.isEmpty) return null;
  candidates.sort((a, b) => (scores[b.id] ?? 0).compareTo(scores[a.id] ?? 0));
  final top = candidates.first;
  return RoutinePick(
    routine: top,
    version: versions[top.id] ??
        RoutineVersion(routineId: top.id, version: 1, steps: const []),
    reason: reasons[top.id] ?? '',
    others: candidates.skip(1).toList(),
  );
}

// ==================== 存取 ====================

class RoutineDb {
  static Future<void> ensureTables(Database db) async {
    await db.execute('''CREATE TABLE IF NOT EXISTS routines (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      name TEXT NOT NULL,
      kind TEXT DEFAULT 'neutral',
      icon TEXT DEFAULT '',
      window_start INTEGER DEFAULT 0,
      window_end INTEGER DEFAULT 0,
      weekdays TEXT DEFAULT '',
      end_condition TEXT DEFAULT '',
      min_energy INTEGER DEFAULT 0,
      quota_per_day INTEGER DEFAULT 1,
      mode TEXT DEFAULT 'steps',
      open_package TEXT DEFAULT '',
      open_url TEXT DEFAULT '',
      material TEXT DEFAULT '',
      sort_order INTEGER DEFAULT 0,
      active_version INTEGER DEFAULT 1,
      created_at TEXT NOT NULL
    )''');
    await db.execute('''CREATE TABLE IF NOT EXISTS routine_versions (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      routine_id INTEGER NOT NULL,
      version INTEGER NOT NULL,
      steps_json TEXT NOT NULL,
      source TEXT DEFAULT 'seed',
      note TEXT DEFAULT '',
      created_at TEXT NOT NULL,
      UNIQUE(routine_id, version)
    )''');
    await db.execute('''CREATE TABLE IF NOT EXISTS routine_runs (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      routine_id INTEGER NOT NULL,
      version INTEGER DEFAULT 1,
      date TEXT NOT NULL,
      started_at TEXT NOT NULL,
      ended_at TEXT DEFAULT '',
      done_steps INTEGER DEFAULT 0,
      total_steps INTEGER DEFAULT 0,
      aborted_at INTEGER DEFAULT 0,
      feel INTEGER DEFAULT -1,
      completed INTEGER DEFAULT 0,
      note TEXT DEFAULT ''
    )''');
    await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_runs_date ON routine_runs(date)');
    // v18：事件要能编辑——停用开关 + 2 分钟版脚本。
    await _ensureColumn(db, 'routines', 'enabled', 'INTEGER DEFAULT 1');
    await _ensureColumn(db, 'routines', 'quick_json', "TEXT DEFAULT ''");
    // v19：包名之外再存一个显示名，列表里不该出现「com.xxx.yyy」。
    await _ensureColumn(db, 'routines', 'open_app_name', "TEXT DEFAULT ''");
    // v20：事件下面挂一个工具库（链接 / 文本 / 别的 App / 图片）。
    await ToolDb.ensureTables(db);
  }

  static Future<void> _ensureColumn(
      Database db, String table, String column, String def) async {
    try {
      final info = await db.rawQuery('PRAGMA table_info($table)');
      if (info.any((r) => '${r['name']}' == column)) return;
      await db.execute('ALTER TABLE $table ADD COLUMN $column $def');
    } catch (_) {}
  }

  /// 首次进来落四条种子事件。只在「一条都没有」的时候插，之后用户删了也不会复活。
  static Future<void> seed(Database db) async {
    final c = Sqflite.firstIntValue(
            await db.rawQuery('SELECT COUNT(*) FROM routines')) ??
        0;
    if (c > 0) return;
    final now = DateTime.now().toIso8601String();

    Future<void> add({
      required String name,
      required String kind,
      required String icon,
      required int ws,
      required int we,
      required String end,
      required int minEnergy,
      required int quota,
      required String mode,
      String pkg = '',
      String url = '',
      String material = '',
      List<RoutineStep> steps = const [],
      List<RoutineStep> quick = const [],
    }) async {
      final id = await db.insert('routines', {
        'name': name,
        'kind': kind,
        'icon': icon,
        'window_start': ws,
        'window_end': we,
        'weekdays': '',
        'end_condition': end,
        'min_energy': minEnergy,
        'quota_per_day': quota,
        'mode': mode,
        'open_package': pkg,
        'open_url': url,
        'material': material,
        'sort_order': 0,
        'active_version': 1,
        'enabled': 1,
        'quick_json': jsonEncode(quick.map((e) => e.toJson()).toList()),
        'created_at': now,
      });
      await db.insert('routine_versions', {
        'routine_id': id,
        'version': 1,
        'steps_json': jsonEncode(steps.map((e) => e.toJson()).toList()),
        'source': 'seed',
        'note': '第一版：先跑一次，再改',
        'created_at': now,
      });
    }

    // 耗电类：晚上运动
    await add(
      name: '晚上·运动',
      kind: 'drain',
      icon: '🏋️',
      ws: 19 * 60,
      we: 23 * 60,
      end: '做完 3 轮',
      minEnergy: 1,
      quota: 1,
      mode: 'steps',
      steps: const [
        RoutineStep('开合跳 1 分钟', secs: 60),
        RoutineStep('深蹲 15 个', counts: 15),
        RoutineStep('卷腹 15 个', counts: 15),
        RoutineStep('平板支撑 40 秒', secs: 40),
      ],
      quick: const [
        RoutineStep('深蹲 10 个', counts: 10),
        RoutineStep('平板 20 秒', secs: 20),
      ],
    );

    // 回电类：睡前短剧（跨零点窗口）
    await add(
      name: '睡前·短剧',
      kind: 'charge',
      icon: '📺',
      ws: 21 * 60 + 30,
      we: 30,
      end: '看完 2 集就停',
      minEnergy: 0,
      quota: 1,
      mode: 'open',
      pkg: 'com.phoenix.read',
      url: 'https://www.douyin.com',
    );

    // 回电类：工作间隙手游
    await add(
      name: '工作间隙·手游',
      kind: 'charge',
      icon: '🎮',
      ws: 9 * 60,
      we: 18 * 60,
      end: '玩完 1 局就停',
      minEnergy: 0,
      quota: 2,
      mode: 'open',
    );

    // 耗电类：早上学习，素材从文化库里取
    await add(
      name: '早上·学习',
      kind: 'drain',
      icon: '📖',
      ws: 7 * 60,
      we: 10 * 60,
      end: '看 1 条 + 写 3 行',
      minEnergy: 2,
      quota: 1,
      mode: 'steps',
      material: 'culture',
      steps: const [
        RoutineStep('打开今天推的那条，看完', ref: 'culture'),
        RoutineStep('写 3 行：学到什么 / 不同意什么 / 要改什么'),
        RoutineStep('挑一句记到「今日」'),
      ],
      quick: const [
        RoutineStep('读 1 段，写 1 行', ref: 'culture'),
      ],
    );
  }

  static Future<List<RoutineDef>> load(Database db) async {
    final rows = await db.query('routines', orderBy: 'sort_order ASC, id ASC');
    return rows
        .map((r) => RoutineDef(
              id: (r['id'] as num?)?.toInt() ?? 0,
              name: '${r['name'] ?? ''}',
              kind: '${r['kind'] ?? 'neutral'}',
              icon: '${r['icon'] ?? ''}',
              windowStart: (r['window_start'] as num?)?.toInt() ?? 0,
              windowEnd: (r['window_end'] as num?)?.toInt() ?? 0,
              weekdays: '${r['weekdays'] ?? ''}',
              endCondition: '${r['end_condition'] ?? ''}',
              minEnergy: (r['min_energy'] as num?)?.toInt() ?? 0,
              quotaPerDay: (r['quota_per_day'] as num?)?.toInt() ?? 1,
              mode: '${r['mode'] ?? 'steps'}',
              openPackage: '${r['open_package'] ?? ''}',
              openAppName: '${r['open_app_name'] ?? ''}',
              openUrl: '${r['open_url'] ?? ''}',
              activeVersion: (r['active_version'] as num?)?.toInt() ?? 1,
              material: '${r['material'] ?? ''}',
              enabled: (r['enabled'] as num?)?.toInt() != 0,
              quickSteps: _parseSteps('${r['quick_json'] ?? ''}'),
            ))
        .toList();
  }

  static List<RoutineStep> _parseSteps(String raw) {
    if (raw.trim().isEmpty) return const [];
    try {
      final d = jsonDecode(raw);
      if (d is List) {
        return d
            .whereType<Map>()
            .map((e) => RoutineStep.fromJson(e))
            .toList();
      }
    } catch (_) {}
    return const [];
  }

  /// 新装时给内置事件补一个 2 分钟版；只补空着的，不覆盖用户改过的。
  static Future<void> fillQuickDefaults(Database db) async {
    final rows = await db.query('routines',
        where: "quick_json IS NULL OR quick_json = ''");
    for (final r in rows) {
      final name = '${r['name'] ?? ''}';
      List<RoutineStep>? q;
      if (name.contains('运动')) {
        q = const [
          RoutineStep('深蹲 10 个', counts: 10),
          RoutineStep('平板 20 秒', secs: 20),
        ];
      } else if (name.contains('学习')) {
        q = const [RoutineStep('读 1 段，写 1 行', ref: 'culture')];
      }
      if (q == null) continue;
      await db.update('routines',
          {'quick_json': jsonEncode(q.map((e) => e.toJson()).toList())},
          where: 'id = ?', whereArgs: [r['id']]);
    }
  }

  static Future<Map<int, RoutineVersion>> loadVersions(
      Database db, List<RoutineDef> defs) async {
    final out = <int, RoutineVersion>{};
    for (final d in defs) {
      final rows = await db.query('routine_versions',
          where: 'routine_id = ? AND version = ?',
          whereArgs: [d.id, d.activeVersion],
          limit: 1);
      if (rows.isEmpty) {
        out[d.id] =
            RoutineVersion(routineId: d.id, version: d.activeVersion, steps: const []);
        continue;
      }
      final r = rows.first;
      List<RoutineStep> steps = const [];
      try {
        final raw = jsonDecode('${r['steps_json'] ?? '[]'}');
        if (raw is List) {
          steps = raw
              .whereType<Map>()
              .map((e) => RoutineStep.fromJson(e))
              .toList();
        }
      } catch (_) {}
      out[d.id] = RoutineVersion(
        routineId: d.id,
        version: (r['version'] as num?)?.toInt() ?? 1,
        steps: steps,
        source: '${r['source'] ?? ''}',
        note: '${r['note'] ?? ''}',
      );
    }
    return out;
  }

  /// 存一件事件（新建或改）。步骤变了就自动升一个版本，旧版本留着可回溯。
  static Future<RoutineSaveResult> save(
    Database db, {
    required RoutineDef def,
    required List<RoutineStep> steps,
    required List<RoutineStep> quickSteps,
    String note = '',
  }) async {
    final now = DateTime.now().toIso8601String();
    final stepsJson = jsonEncode(steps.map((e) => e.toJson()).toList());
    final quickJson = jsonEncode(quickSteps.map((e) => e.toJson()).toList());

    var id = def.id;
    var version = def.activeVersion;
    if (id <= 0) {
      final maxRow = await db
          .rawQuery('SELECT COALESCE(MAX(sort_order), 0) m FROM routines');
      final sort = ((maxRow.isEmpty ? 0 : maxRow.first['m']) as num?)?.toInt() ?? 0;
      id = await db.insert('routines', {
        'name': def.name,
        'kind': def.kind,
        'icon': def.icon,
        'window_start': def.windowStart,
        'window_end': def.windowEnd,
        'weekdays': def.weekdays,
        'end_condition': def.endCondition,
        'min_energy': def.minEnergy,
        'quota_per_day': def.quotaPerDay,
        'mode': def.mode,
        'open_package': def.openPackage,
        'open_app_name': def.openAppName,
        'open_url': def.openUrl,
        'material': def.material,
        'sort_order': sort + 1,
        'active_version': 1,
        'enabled': def.enabled ? 1 : 0,
        'quick_json': quickJson,
        'created_at': now,
      });
      version = 1;
      await db.insert('routine_versions', {
        'routine_id': id,
        'version': 1,
        'steps_json': stepsJson,
        'source': 'manual',
        'note': note.isEmpty ? '第一版' : note,
        'created_at': now,
      });
    } else {
      final cur = await db.query('routine_versions',
          where: 'routine_id = ? AND version = ?',
          whereArgs: [id, version],
          limit: 1);
      final oldJson = cur.isEmpty ? '' : '${cur.first['steps_json'] ?? ''}';
      final row = await db.query('routines',
          columns: ['quick_json'], where: 'id = ?', whereArgs: [id], limit: 1);
      final oldQuick = row.isEmpty ? '' : '${row.first['quick_json'] ?? ''}';
      if (oldJson != stepsJson || oldQuick != quickJson) {
        version = version + 1;
        await db.insert('routine_versions', {
          'routine_id': id,
          'version': version,
          'steps_json': stepsJson,
          'source': 'manual',
          'note': note.isEmpty ? '手动改了一版' : note,
          'created_at': now,
        });
      }
      await db.update(
          'routines',
          {
            'name': def.name,
            'kind': def.kind,
            'icon': def.icon,
            'window_start': def.windowStart,
            'window_end': def.windowEnd,
            'weekdays': def.weekdays,
            'end_condition': def.endCondition,
            'min_energy': def.minEnergy,
            'quota_per_day': def.quotaPerDay,
            'mode': def.mode,
            'open_package': def.openPackage,
            'open_app_name': def.openAppName,
            'open_url': def.openUrl,
            'material': def.material,
            'active_version': version,
            'enabled': def.enabled ? 1 : 0,
            'quick_json': quickJson,
          },
          where: 'id = ?',
          whereArgs: [id]);
    }
    return RoutineSaveResult(id: id, version: version);
  }

  static Future<void> setEnabled(Database db, int id, bool on) async {
    await db.update('routines', {'enabled': on ? 1 : 0},
        where: 'id = ?', whereArgs: [id]);
  }

  static Future<void> remove(Database db, int id) async {
    await ToolDb.removeAllOf(db, id);
    await db.delete('routine_versions', where: 'routine_id = ?', whereArgs: [id]);
    await db.delete('routine_runs', where: 'routine_id = ?', whereArgs: [id]);
    await db.delete('routines', where: 'id = ?', whereArgs: [id]);
  }

  /// 一件事件的所有版本，新的在前。给「版本记录」用。
  static Future<List<RoutineVersion>> versionsOf(Database db, int id) async {
    final rows = await db.query('routine_versions',
        where: 'routine_id = ?', whereArgs: [id], orderBy: 'version DESC');
    return rows
        .map((r) => RoutineVersion(
              routineId: id,
              version: (r['version'] as num?)?.toInt() ?? 1,
              steps: _parseSteps('${r['steps_json'] ?? ''}'),
              source: '${r['source'] ?? ''}',
              note: '${r['note'] ?? ''}',
              createdAt: '${r['created_at'] ?? ''}',
            ))
        .toList();
  }

  static Future<List<RoutineRun>> runsToday(Database db, DateTime now) async {
    final rows = await db.query('routine_runs',
        where: 'date = ?', whereArgs: [_dateKey(now)], orderBy: 'id DESC');
    return rows.map(RoutineRun.fromRow).toList();
  }

  static Future<List<RoutineRun>> recentRuns(Database db, {int days = 7}) async {
    final since = _dateKey(DateTime.now().subtract(Duration(days: days)));
    final rows = await db.query('routine_runs',
        where: 'date >= ?', whereArgs: [since], orderBy: 'id DESC');
    return rows.map(RoutineRun.fromRow).toList();
  }

  static Future<int> startRun(Database db, RoutineDef r, int totalSteps) async {
    return db.insert('routine_runs', {
      'routine_id': r.id,
      'version': r.activeVersion,
      'date': _dateKey(DateTime.now()),
      'started_at': DateTime.now().toIso8601String(),
      'total_steps': totalSteps,
      'feel': -1,
      'completed': 0,
    });
  }

  static Future<void> finishRun(
    Database db,
    int id, {
    required int doneSteps,
    required int totalSteps,
    required bool completed,
    int abortedAt = 0,
    int feel = -1,
  }) async {
    await db.update(
        'routine_runs',
        {
          'ended_at': DateTime.now().toIso8601String(),
          'done_steps': doneSteps,
          'total_steps': totalSteps,
          'aborted_at': abortedAt,
          'feel': feel,
          'completed': completed ? 1 : 0,
        },
        where: 'id = ?',
        whereArgs: [id]);
  }

  // ---- 时间模板 ----
  static const String _presetKey = 'routine_time_presets';

  /// 返回 null 表示「从没存过」，交给调用方塞默认值；
  /// 返回空列表表示用户自己把模板全删了，不要再塞回去。
  static Future<List<TimePreset>?> loadPresets(Database db) async {
    try {
      final raw = await getState(db, _presetKey);
      if (raw == null || raw.trim().isEmpty) return null;
      final d = jsonDecode(raw);
      if (d is! List) return null;
      return d.map(TimePreset.fromJson).whereType<TimePreset>().toList();
    } catch (_) {
      return null;
    }
  }

  static Future<void> savePresets(Database db, List<TimePreset> list) async {
    await setState(
        db, _presetKey, jsonEncode(list.map((e) => e.toJson()).toList()));
  }

  static Future<String?> getState(Database db, String key) async {    final rows = await db.query('ui_states',
        where: 'state_key = ?', whereArgs: [key], limit: 1);
    if (rows.isEmpty) return null;
    return '${rows.first['state_val'] ?? ''}';
  }

  static Future<void> setState(Database db, String key, String val) async {
    await db.insert('ui_states', {'state_key': key, 'state_val': val},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// 手动选的电量只管 90 分钟，过期就回到按时间猜。
  static Future<int> energy(Database db, DateTime now) async {
    try {
      final v = await getState(db, 'routine_energy');
      final ts = await getState(db, 'routine_energy_ts');
      if (v != null && v.isNotEmpty && ts != null && ts.isNotEmpty) {
        final t = DateTime.tryParse(ts);
        if (t != null && now.difference(t).inMinutes < 90) {
          return int.tryParse(v) ?? guessEnergy(now);
        }
      }
    } catch (_) {}
    return guessEnergy(now);
  }

  static Future<void> setEnergy(Database db, int v, DateTime now) async {
    await setState(db, 'routine_energy', '$v');
    await setState(db, 'routine_energy_ts', now.toIso8601String());
  }
}
