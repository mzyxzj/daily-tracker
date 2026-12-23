// 反思证据包（V6.15）。
//
// 反思要能辅助决策，前提是 AI 看到的不是「一篇回忆作文」，而是一份
// 带编号、带时间、能追溯的事实清单：
//   - 今天几点电量掉到哪、做了哪件事、做到第几步停、为什么停；
//   - 推荐过几次、被换掉几次、跳过几次（漏斗的每一层都要有分子和分母）；
//   - 昨天填的内容被沿用的，明确标成「非今日填报」；
//   - 没记录就写「未记录」，不让模型把空白当成「没事」。
//
// 本文件只做「查库 + 拼文本 + 台账读写」，不依赖 Flutter，方便单测。

import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import 'battery.dart';
import 'routine.dart';

String _ymd(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

String _hm(String iso) => iso.length >= 16 ? iso.substring(11, 16) : '';

String _tierName(int tier) => tier == kChaosTier ? '混乱' : batteryName(tier);

/// 把同一事件 2 分钟内连点「不是这个」的旧记录折成一次滑走。
///
/// 新数据写入时就合并了（`rej_n`）；这里兜住升级前的老行：同一天里
/// 那 4 条挨在一起的拒绝，读出来也该是「拒 1 次（连点 4 次）」。
List<Map<String, dynamic>> _mergedRejects(
    Iterable<Map<String, dynamic>> rows) {
  final list = rows
      .where((r) => ((r['signal'] as num?)?.toInt() ?? -1) == kFbRejected)
      .map((r) => Map<String, dynamic>.from(r))
      .toList()
    ..sort((a, b) => '${a['at'] ?? ''}'.compareTo('${b['at'] ?? ''}'));
  final out = <Map<String, dynamic>>[];
  for (final r in list) {
    final at = DateTime.tryParse('${r['at'] ?? ''}');
    final n = ((r['rej_n'] as num?)?.toInt() ?? 1).clamp(1, 99);
    if (out.isNotEmpty && at != null) {
      final pat = DateTime.tryParse('${out.last['at'] ?? ''}');
      if (pat != null && at.difference(pat) < kRejectMergeWindow) {
        out.last['rej_n'] =
            ((out.last['rej_n'] as num?)?.toInt() ?? 1) + n;
        continue;
      }
    }
    r['rej_n'] = n;
    out.add(r);
  }
  return out;
}

/// 从一个下载/写入的时间串里取「MM-DD HH:mm」。
String _shortAt(String iso) {
  if (iso.length >= 16) return '${iso.substring(5, 10)} ${iso.substring(11, 16)}';
  return iso;
}

String _durText(String startIso, String endIso) {
  final a = DateTime.tryParse(startIso);
  final b = DateTime.tryParse(endIso);
  if (a == null || b == null) return '';
  final s = b.difference(a).inSeconds;
  if (s <= 0) return '';
  if (s < 60) return '$s 秒';
  final m = s ~/ 60;
  final r = s % 60;
  return r == 0 ? '$m 分钟' : '$m 分 $r 秒';
}

class ReflectPack {
  final String date;

  /// 给人看、也给模型看的全文：`[E1] ...` 一条一行。
  final String text;

  /// 证据编号 → 原文，用于把模型引用还原成人话。
  final Map<String, String> evidence;

  const ReflectPack({
    required this.date,
    required this.text,
    required this.evidence,
  });

  String get ids => evidence.keys.isEmpty ? '无' : evidence.keys.join(', ');
}

/// 「开始时的电量档」分组的完成率（近 N 天）。
///
/// 电量不是事件的结果，所以只做条件不做结果：这里回答的是
/// 「累的时候开始的事，是不是更不容易做完」，不是「做完有没有回血」。
class TierStat {
  final String label;
  final int started;
  final int done;

  const TierStat({
    required this.label,
    required this.started,
    required this.done,
  });

  int get rate => started == 0 ? 0 : ((done * 100) / started).round();
  bool get weak => started < 5 && label != '未记录';
}

/// 按「开始那一刻的电量档」统计近 N 天已完成执行的完成率。
/// 老记录没有档位，归到「未记录」。
Future<List<TierStat>> batteryTierStats(
  Database db, {
  DateTime? now,
  int days = 14,
}) async {
  final n = now ?? DateTime.now();
  final from = _ymd(
      DateTime(n.year, n.month, n.day).subtract(Duration(days: days - 1)));
  final rows = await db.rawQuery(
      'SELECT * FROM routine_runs '
      "WHERE date >= ? AND ended_at IS NOT NULL AND ended_at != ''",
      [from]);
  // 只统计「有结论的」：做完 + 明确中断。未结算和误触不算，
  // 否则「开了没结算」会把某一档的完成率拉低，看着像那档做不成。
  final acc = <int, List<int>>{};
  for (final r in rows) {
    final st = RoutineDb.endStateOf(r);
    if (st != kEndDone && st != kEndAborted) continue;
    final t = (r['start_tier'] as num?)?.toInt() ?? -1;
    final e = acc.putIfAbsent(t, () => [0, 0]);
    e[0] += 1;
    if (st == kEndDone) e[1] += 1;
  }
  final keys = acc.keys.toList()..sort();
  final out = <TierStat>[];
  for (final t in keys) {
    out.add(TierStat(
      label: t < 0 ? '未记录' : batteryName(t),
      started: acc[t]![0],
      done: acc[t]![1],
    ));
  }
  return out;
}

/// 台账里的一条实验。
class ReflectExperiment {
  final int id;
  final String createdAt;
  final String date;
  final int routineId;
  final String hypothesis;
  final String action;
  final String whenText;
  final String criteria;
  final int checkDays;
  final String dueDate;
  final String status; // active / done / failed / skipped
  final String settledAt;
  final String outcomeNote;

  const ReflectExperiment({
    required this.id,
    required this.createdAt,
    required this.date,
    required this.routineId,
    required this.hypothesis,
    required this.action,
    required this.whenText,
    required this.criteria,
    required this.checkDays,
    required this.dueDate,
    required this.status,
    required this.settledAt,
    required this.outcomeNote,
  });

  static ReflectExperiment fromRow(Map row) => ReflectExperiment(
        id: (row['id'] as num?)?.toInt() ?? 0,
        createdAt: '${row['created_at'] ?? ''}',
        date: '${row['date'] ?? ''}',
        routineId: (row['routine_id'] as num?)?.toInt() ?? 0,
        hypothesis: '${row['hypothesis'] ?? ''}',
        action: '${row['action'] ?? ''}',
        whenText: '${row['when_text'] ?? ''}',
        criteria: '${row['criteria'] ?? ''}',
        checkDays: (row['check_days'] as num?)?.toInt() ?? 2,
        dueDate: '${row['due_date'] ?? ''}',
        status: '${row['status'] ?? 'active'}',
        settledAt: '${row['settled_at'] ?? ''}',
        outcomeNote: '${row['outcome_note'] ?? ''}',
      );

  bool get active => status == 'active';
  String get statusLabel {
    switch (status) {
      case 'done':
        return '有效';
      case 'failed':
        return '没做到';
      case 'skipped':
        return '放弃';
      case 'active':
        return '进行中';
      default:
        return status;
    }
  }
}

class ReflectDb {
  static const String notesTable = 'reflection_notes';
  static const String expTable = 'reflection_experiments';

  static Future<void> _ensureColumn(
      Database db, String table, String column, String def) async {
    try {
      final info = await db.rawQuery('PRAGMA table_info($table)');
      if (info.isEmpty) return;
      if (info.any((r) => '${r['name']}' == column)) return;
      await db.execute('ALTER TABLE $table ADD COLUMN $column $def');
    } catch (_) {}
  }

  /// 建表 + 给老表补列（幂等）。DB 29 起。
  static Future<void> ensureTables(Database db) async {
    await db.execute('CREATE TABLE IF NOT EXISTS $notesTable ('
        'id INTEGER PRIMARY KEY AUTOINCREMENT, '
        'at TEXT NOT NULL, '
        'date TEXT NOT NULL, '
        'kind TEXT NOT NULL, '
        "question TEXT DEFAULT '', "
        "answer TEXT DEFAULT '', "
        "meta_json TEXT DEFAULT '')");
    await db.execute('CREATE INDEX IF NOT EXISTS idx_reflect_note_date '
        'ON $notesTable(date, kind)');

    await db.execute('CREATE TABLE IF NOT EXISTS $expTable ('
        'id INTEGER PRIMARY KEY AUTOINCREMENT, '
        'created_at TEXT NOT NULL, '
        'date TEXT NOT NULL, '
        'routine_id INTEGER DEFAULT 0, '
        "hypothesis TEXT DEFAULT '', "
        "action TEXT DEFAULT '', "
        "when_text TEXT DEFAULT '', "
        "criteria TEXT DEFAULT '', "
        'check_days INTEGER DEFAULT 2, '
        "due_date TEXT DEFAULT '', "
        "status TEXT DEFAULT 'active', "
        "settled_at TEXT DEFAULT '', "
        "outcome_note TEXT DEFAULT '')");
    await db.execute('CREATE INDEX IF NOT EXISTS idx_reflect_exp_status '
        'ON $expTable(status, due_date)');

    // 执行记录补四样：2 分钟版、怎么开始的、为什么停、每一步的时间戳。
    await _ensureColumn(db, 'routine_runs', 'quick', 'INTEGER DEFAULT 0');
    await _ensureColumn(db, 'routine_runs', 'source', "TEXT DEFAULT ''");
    await _ensureColumn(db, 'routine_runs', 'abort_reason', "TEXT DEFAULT ''");
    await _ensureColumn(db, 'routine_runs', 'step_log', "TEXT DEFAULT ''");
    await _ensureColumn(db, 'routine_runs', 'end_state', "TEXT DEFAULT ''");

    // 状态记录原来只有「哪一天」，没有「几点写的」。补上才能分辨实时记的
    // 和晚上补的；老记录留空，不猜。
    await _ensureColumn(db, 'status_records', 'recorded_at', "TEXT DEFAULT ''");
  }

  // ---------------- 对话记录 ----------------

  static Future<int> addNote(
    Database db, {
    required String date,
    required String kind,
    required String question,
    required String answer,
    Map<String, dynamic>? meta,
    DateTime? at,
  }) async {
    final t = at ?? DateTime.now();
    try {
      await ensureTables(db);
      return await db.insert(notesTable, {
        'at': t.toIso8601String(),
        'date': date,
        'kind': kind,
        'question': question,
        'answer': answer,
        'meta_json': meta == null ? '' : jsonEncode(meta),
      });
    } catch (_) {
      return 0;
    }
  }

  /// 某天最近一条复盘（含结构化答案原文与 meta）。
  static Future<Map<String, dynamic>?> latestReview(
      Database db, String date) async {
    try {
      final rows = await db.query(notesTable,
          where: "date = ? AND kind = 'review'",
          whereArgs: [date],
          orderBy: 'id DESC',
          limit: 1);
      if (rows.isEmpty) return null;
      return Map<String, dynamic>.from(rows.first);
    } catch (_) {
      return null;
    }
  }

  static Future<List<Map<String, dynamic>>> notesOfDay(
      Database db, String date, {String? kind, int limit = 5}) async {
    try {
      final rows = await db.query(
        notesTable,
        where: kind == null ? 'date = ?' : 'date = ? AND kind = ?',
        whereArgs: kind == null ? [date] : [date, kind],
        orderBy: 'id DESC',
        limit: limit,
      );
      return rows.map((e) => Map<String, dynamic>.from(e)).toList();
    } catch (_) {
      return const [];
    }
  }

  // ---------------- 实验台账 ----------------

  static Future<int> addExperiment(
    Database db, {
    required String date,
    int routineId = 0,
    required String hypothesis,
    required String action,
    String whenText = '',
    required String criteria,
    int checkDays = 2,
    DateTime? now,
  }) async {
    final t = now ?? DateTime.now();
    final days = checkDays.clamp(1, 14);
    final due = _ymd(t.add(Duration(days: days)));
    try {
      await ensureTables(db);
      return await db.insert(expTable, {
        'created_at': t.toIso8601String(),
        'date': date,
        'routine_id': routineId,
        'hypothesis': hypothesis.trim(),
        'action': action.trim(),
        'when_text': whenText.trim(),
        'criteria': criteria.trim(),
        'check_days': days,
        'due_date': due,
        'status': 'active',
      });
    } catch (_) {
      return 0;
    }
  }

  static Future<List<ReflectExperiment>> activeExperiments(Database db) async {
    try {
      final rows = await db.query(expTable,
          where: "status = 'active'", orderBy: 'due_date ASC, id ASC');
      return rows.map(ReflectExperiment.fromRow).toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<List<ReflectExperiment>> recentExperiments(
      Database db, {int limit = 12}) async {
    try {
      final rows = await db.query(expTable,
          orderBy: 'id DESC', limit: limit);
      return rows.map(ReflectExperiment.fromRow).toList();
    } catch (_) {
      return const [];
    }
  }

  /// [status] = done（做到了且有效）/ failed（没做到或没效）/ skipped。
  static Future<void> settleExperiment(Database db, int id,
      {required String status, String note = ''}) async {
    try {
      await db.update(
        expTable,
        {
          'status': status,
          'settled_at': DateTime.now().toIso8601String(),
          'outcome_note': note.trim(),
        },
        where: 'id = ?',
        whereArgs: [id],
      );
    } catch (_) {}
  }
}

// ==================== 证据包拼装 ====================

class _PackBuilder {
  final StringBuffer buf = StringBuffer();
  final Map<String, String> map = <String, String>{};
  int _n = 0;

  void section(String title) {
    if (buf.isNotEmpty) buf.writeln();
    buf.writeln('【$title】');
  }

  /// 记一条事实，返回它的编号（E1、E2…）。
  String add(String s) {
    _n++;
    final id = 'E$_n';
    map[id] = s;
    buf.writeln('[$id] $s');
    return id;
  }

  void raw(String s) => buf.writeln(s);

  ReflectPack build(String date) => ReflectPack(
        date: date,
        text: buf.toString().trim(),
        evidence: map,
      );
}

String _weekdayName(int w) => '周${['一', '二', '三', '四', '五', '六', '日'][w - 1]}';

String _winnerLabel(String source) {
  switch (source) {
    case 'pick':
      return '系统推的';
    case 'swap':
      return '自己换的';
    case 'reject':
      return '拒绝后轮到的';
    case 'choose':
      return '自己挑的';
    case 'quick':
      return '点 2 分钟版';
    default:
      return '';
  }
}

String _feelLabel(int feel) {
  switch (feel) {
    case 0:
      return '太简单';
    case 1:
      return '刚好';
    case 2:
      return '太难';
    default:
      return '';
  }
}

String _abortReasonLabel(String raw) {
  final s = raw.trim();
  return s.isEmpty ? '' : s;
}

List<String> _stepTextsOf(String stepsJson) {
  try {
    final d = jsonDecode(stepsJson);
    if (d is! List) return const [];
    final out = <String>[];
    for (final e in d) {
      if (e is Map) {
        out.add('${e['text'] ?? ''}'.trim());
      } else {
        out.add('$e'.trim());
      }
    }
    return out;
  } catch (_) {
    return const [];
  }
}

/// 近 7 天里，每个事件被给了多少机会。
///
/// 只看「今天做没做成」没法判断该改什么：压根没被推到、推到不点、
/// 点了半路停、做完难受——是四种完全不同的问题。这个函数把漏斗每层的
/// 分子分母都查出来，且只报查得到的，不猜。
class EventProfile {
  final String name;
  final String kindLabel;
  final String windowLabel;
  final int quota;
  final int version;
  final int stepCount;
  final int quickCount;
  final int windowDays;
  final int energyOkDays;
  final int pushedDays;
  final int rejected;
  final int quit;
  final int started;
  final int completed;
  final int quickStarted;
  final int quickCompleted;
  final Map<int, int> abortedSteps;
  final List<String> recent;
  final String medianDuration;
  final int doneUp;
  final int feelGood;
  final int feelHard;
  final int feelEasy;

  const EventProfile({
    required this.name,
    required this.kindLabel,
    required this.windowLabel,
    required this.quota,
    required this.version,
    required this.stepCount,
    required this.quickCount,
    required this.windowDays,
    required this.energyOkDays,
    required this.pushedDays,
    required this.rejected,
    required this.quit,
    required this.started,
    required this.completed,
    required this.quickStarted,
    required this.quickCompleted,
    required this.abortedSteps,
    required this.recent,
    required this.medianDuration,
    required this.doneUp,
    required this.feelGood,
    required this.feelHard,
    required this.feelEasy,
  });

  bool get hasData =>
      pushedDays > 0 || rejected > 0 || quit > 0 || started > 0;
}

Future<ReflectPack> buildReviewPack(
  Database db, {
  required String date,
  DateTime? now,
  int days = 7,
}) async {
  final n = now ?? DateTime.now();
  final b = _PackBuilder();

  b.raw('日期：$date（${_weekdayName(DateTime.parse(date).weekday)}）'
      '｜生成时间：${_hm(n.toIso8601String())}');

  // ---- 此刻状态 ----
  b.section('此刻状态');
  try {
    final tier = await BatteryDb.current(db, n);
    final lastAt = await BatteryDb.lastAt(db);
    final lastStr = lastAt == null ? '从未手动记过' : '最近一次 ${_shortAt(lastAt.toIso8601String())}';
    final guess = guessEnergyTier(n);
    final how = (lastAt != null &&
            n.difference(lastAt).inMinutes < 4 * 60)
        ? '以手记为准'
        : '超过 4 小时，按时间段推测（$lastStr）';
    final extra = (lastAt == null ||
            n.difference(lastAt).inMinutes >= 4 * 60)
        ? ''
        : '（$lastStr）';
    b.add('当前电量档：${_tierName(tier)}$extra；$how'
        '${tier == kChaosTier ? '。处于「混乱」：先别安排任务，只适合急救或最小恢复' : ''}');
    if (tier != kChaosTier && tier != guess) {
      b.add('按时间段推测应为「${_tierName(guess)}」，与手记的「${_tierName(tier)}」不一致；手记优先');
    }
  } catch (e) {
    b.add('当前电量：读取失败（未记录）');
  }

  // ---- 今日：电量时间线 ----
  b.section('今日电量变化');
  b.add('说明：这是你随手点的自评，不是传感器采集——没记的时段不代表状态没变；'
      '它只能说明「当时自己觉得在哪一档」，不能推出「哪件事导致了变化」。');
  try {
    final rows = await db.query('battery_logs',
        where: 'at LIKE ?', whereArgs: ['$date%'], orderBy: 'at ASC, id ASC');
    if (rows.isEmpty) {
      b.add('今日没有手动改过电量（未记录，不代表一直稳定）');
    } else {
      // 同一分钟里留多条（改之前每次点都插一条）只留最后一档；
      // 连续同档也并成一行——「连点五次都是清醒」不是五次事实。
      final byMinute = <String, Map<String, dynamic>>{};
      for (final r in rows) {
        byMinute[_hm('${r['at'] ?? ''}')] = r;
      }
      String? prev;
      var shown = 0;
      for (final r in byMinute.values) {
        final t = (r['tier'] as num?)?.toInt() ?? 0;
        final tn = _tierName(t);
        if (tn == prev) continue;
        prev = tn;
        final src = '${r['source'] ?? ''}'.trim();
        b.add('${_hm('${r['at'] ?? ''}')} 电量记成「$tn」'
            '${src.isEmpty ? '' : '（来自 $src）'}');
        shown++;
      }
      if (shown <= 1) {
        b.add('（今天只记过 $shown 个状态点：不足以谈「变化」）');
      }
    }
  } catch (_) {}

  // ---- 今日：事件执行明细 ----
  b.section('今日事件执行');
  try {
    final runs = await db.rawQuery(
      'SELECT r.*, d.name AS routine_name FROM routine_runs r '
      'LEFT JOIN routines d ON d.id = r.routine_id '
      'WHERE r.date = ? ORDER BY r.id ASC',
      [date],
    );
    if (runs.isEmpty) {
      b.add('今日没有开始过任何事件');
    } else {
      // 版本步骤：用来把「中断在第 3 步」翻成那一步在干什么。
      final stepCache = <String, List<String>>{};
      Future<List<String>> stepsOf(int rid, int ver) async {
        final key = '$rid@$ver';
        final cached = stepCache[key];
        if (cached != null) return cached;
        try {
          final vr = await db.query('routine_versions',
              columns: ['steps_json'],
              where: 'routine_id = ? AND version = ?',
              whereArgs: [rid, ver],
              limit: 1);
          final texts = vr.isEmpty
              ? const <String>[]
              : _stepTextsOf('${vr.first['steps_json'] ?? ''}');
          stepCache[key] = texts;
          return texts;
        } catch (_) {
          return const [];
        }
      }

      var discards = 0;
      for (final r in runs) {
        final state = RoutineDb.endStateOf(r);
        // 0 步、几秒就退出：连「开始了一次」都不算，只报个数。
        if (state == kEndDiscard) {
          discards++;
          continue;
        }
        final rid = (r['routine_id'] as num?)?.toInt() ?? 0;
        final ver = (r['version'] as num?)?.toInt() ?? 1;
        final name = '${r['routine_name'] ?? '已删除的事件'}';
        final quick = ((r['quick'] as num?)?.toInt() ?? 0) == 1;
        final source = _winnerLabel('${r['source'] ?? ''}');
        final doneSteps = (r['done_steps'] as num?)?.toInt() ?? 0;
        final totalSteps = (r['total_steps'] as num?)?.toInt() ?? 0;
        final abortedAt = (r['aborted_at'] as num?)?.toInt() ?? 0;
        final feel = (r['feel'] as num?)?.toInt() ?? -1;
        final reason = _abortReasonLabel('${r['abort_reason'] ?? ''}');
        final started = '${r['started_at'] ?? ''}';
        final ended = '${r['ended_at'] ?? ''}';
        final dur = ended.isEmpty ? '' : _durText(started, ended);
        final steps = await stepsOf(rid, ver);
        String abortDesc = '';
        if (state == kEndAborted && abortedAt > 0) {
          final idx = abortedAt - 1;
          final stepText = idx >= 0 && idx < steps.length ? steps[idx] : '';
          abortDesc = '，中断在第 $abortedAt 步'
              '${stepText.isEmpty ? '' : '（“$stepText”）'}';
        }
        final tail = <String>[];
        if (state == kEndDone) {
          tail.add('完成 $doneSteps/$totalSteps 步');
        } else if (state == kEndAborted) {
          tail.add('中途停下（点了「这次不做了」，做到 $doneSteps/$totalSteps）');
        } else {
          tail.add('未结算（没点按钮就离开，不代表没做）');
        }
        if (dur.isNotEmpty) tail.add('用时 $dur');
        if (feel >= 0) tail.add('体感：${_feelLabel(feel)}');
        if (reason.isNotEmpty) tail.add('停下原因：$reason');
        b.add('${_hm(started)} 开始「$name」${quick ? ' · 2 分钟版' : ''}'
            '${source.isEmpty ? '' : '（$source）'}'
            '$abortDesc：${tail.join('，')}');
      }
      if (discards > 0) {
        b.add('另有 $discards 次点开又立刻退出（误触，未计入任何统计）');
      }
    }
  } catch (_) {}

  // ---- 今日：推荐与反应 ----
  // V6.18 口径：这三个数字以前各算各的——「推到」是同一天只记一次（其实只
  // 代表露过面），「被拒」每点一下记一条（连点 4 下算 4 次），「完成」不
  // 分来源（自己挑的也算推荐的功劳）。拼在一起就会读出「推 1 次被拒 4 次」。
  // 现在：推到＝真实曝光次数；被拒＝一次滑走（连点合并），带时间和电量来路；
  // 完成＝按开始来源拆开；另外补一句「拒完之后去做了什么」。
  b.section('今日推荐与反应');
  try {
    final names = <int, String>{};
    try {
      final rs = await db.query('routines', columns: ['id', 'name']);
      for (final r in rs) {
        names[(r['id'] as num).toInt()] = '${r['name'] ?? ''}';
      }
    } catch (_) {}

    int sigOf(Map<String, dynamic> r) => (r['signal'] as num?)?.toInt() ?? -1;

    List<Map<String, dynamic>> fb;
    try {
      final rows = await db.query('routine_feedback',
          where: 'at LIKE ?', whereArgs: ['$date%'], orderBy: 'at ASC, id ASC');
      fb = rows.map((e) => Map<String, dynamic>.from(e)).toList();
    } catch (_) {
      fb = const [];
    }

    // 今日开始记录：回答「拒完之后去做了什么」。
    final todayRuns = <Map<String, dynamic>>[];
    try {
      final rows = await db.query('routine_runs',
          columns: ['routine_id', 'started_at', 'source'],
          where: 'date = ?',
          whereArgs: [date],
          orderBy: 'started_at ASC');
      for (final r in rows) {
        todayRuns.add(Map<String, dynamic>.from(r));
      }
    } catch (_) {}

    if (fb.isEmpty) {
      b.add('今日没有推荐 / 拒绝反馈记录');
    } else {
      b.add('（说明：推=被推到面前的次数；拒=一次滑走，连点合并；完=完成，括号里是来源）');

      // 旧版完成反馈没记 via（升级前写的），用当天的执行记录补出来：
      // 同一事件、这次完成之前最近的一次开始，它的 source 就是来源。
      final usedRuns = <int>{};
      String sourceOfDone(Map<String, dynamic> doneRow) {
        final v = '${doneRow['via'] ?? ''}'.trim();
        if (v.isNotEmpty) return v;
        final at = DateTime.tryParse('${doneRow['at'] ?? ''}');
        final rid = (doneRow['routine_id'] as num?)?.toInt() ?? 0;
        if (at == null) return '';
        var best = -1;
        DateTime? bestAt;
        for (var i = 0; i < todayRuns.length; i++) {
          if (usedRuns.contains(i)) continue;
          final r = todayRuns[i];
          if (((r['routine_id'] as num?)?.toInt() ?? 0) != rid) continue;
          final st = DateTime.tryParse('${r['started_at'] ?? ''}');
          if (st == null || st.isAfter(at)) continue;
          if (at.difference(st).inHours > 6) continue;
          if (bestAt == null || st.isAfter(bestAt)) {
            bestAt = st;
            best = i;
          }
        }
        if (best < 0) return '';
        usedRuns.add(best);
        return '${todayRuns[best]['source'] ?? ''}'.trim();
      }

      String viaText(String src) {
        switch (src.trim()) {
          case 'pick':
            return '推荐';
          case 'swap':
            return '自己换';
          case 'reject':
            return '拒后轮到';
          case 'choose':
            return '自己挑';
          case 'quick':
            return '点2分钟版';
          default:
            return '';
        }
      }

      final byRoutine = <int, List<Map<String, dynamic>>>{};
      for (final r in fb) {
        final rid = (r['routine_id'] as num?)?.toInt() ?? 0;
        byRoutine.putIfAbsent(rid, () => []).add(r);
      }
      // 按当天第一次出现的时间排，读起来像一条时间线。
      final entries = byRoutine.entries.toList()
        ..sort((a, b) => '${a.value.first['at'] ?? ''}'
            .compareTo('${b.value.first['at'] ?? ''}'));
      for (final e in entries) {
        final nm = names[e.key] ?? '事件#${e.key}';
        final list = e.value;
        final shown = list.where((r) => sigOf(r) == kFbShown).length;
        // 连点左右的老记录也在这里折成一次滑走（新数据写入时已合并）。
        final rejects = _mergedRejects(list);
        final quit = list.where((r) => sigOf(r) == kFbQuit).length;
        // kFbDoneUp 是旧版按「做完前后电量档升降」自动打的分，已停用；
        // 这里只当普通完成计数，不再写成「电量升档」。
        final doneRows = list
            .where((r) => sigOf(r) == kFbDone || sigOf(r) == kFbDoneUp)
            .toList();

        final head = <String>[];
        if (shown > 0) head.add('推 $shown');
        if (rejects.isNotEmpty) head.add('拒 ${rejects.length}');
        if (quit > 0) head.add('中途退出 $quit');
        if (doneRows.isNotEmpty) {
          final viaCount = <String, int>{};
          for (final r in doneRows) {
            final k = viaText(sourceOfDone(r));
            final label = k.isEmpty ? '来源不详' : k;
            viaCount[label] = (viaCount[label] ?? 0) + 1;
          }
          final vs = viaCount.entries
              .map((x) => '${x.key} ${x.value}')
              .join(' · ');
          head.add('完 ${doneRows.length}（$vs）');
        }
        b.add('$nm｜${head.join(' · ')}');

        // 拒绝逐条：几点｜什么状态｜连点几次｜然后去做了什么。
        // 拒绝本身不是结论，「拒完去做了什么」才是。
        for (final r in rejects.take(6)) {
          final atStr = '${r['at'] ?? ''}';
          final at = DateTime.tryParse(atStr);
          if (at == null) continue;
          final tier = (r['energy'] as num?)?.toInt() ?? 1;
          final src = (r['tier_src'] as num?)?.toInt() ?? kTierGuessed;
          final n = (r['rej_n'] as num?)?.toInt() ?? 1;
          final fromId = (r['from_id'] as num?)?.toInt() ?? 0;
          final cell = <String>[
            '${_tierName(tier)}（${src == kTierManual ? '手记' : '推测'}）'
          ];
          if (n > 1) cell.add('连点 $n 次');
          if (fromId > 0) {
            cell.add('从「${names[fromId] ?? '事件#$fromId'}」轮来');
          }
          var after = '之后 10 分钟没开始任何事';
          for (final run in todayRuns) {
            final st = DateTime.tryParse('${run['started_at'] ?? ''}');
            if (st == null) continue;
            final d = st.difference(at);
            if (d.isNegative || d.inMinutes > 10) continue;
            final rid2 = (run['routine_id'] as num?)?.toInt() ?? 0;
            final nm2 = names[rid2] ?? '事件#$rid2';
            final gap =
                d.inSeconds < 60 ? '${d.inSeconds} 秒后' : '${d.inMinutes} 分钟后';
            after = '$gap开始「$nm2」';
            break;
          }
          b.add('  拒 ${_hm(atStr)}｜${cell.join('，')} → $after');
        }
        if (rejects.length > 6) {
          b.add('  另有 ${rejects.length - 6} 次拒绝未逐条列出');
        }
      }
    }

    // 今天点了「今天不看了」的名单。
    try {
      final rows = await db.query('ui_states',
          columns: ['state_val'],
          where: 'state_key = ?',
          whereArgs: ['routine_skip_$date'],
          limit: 1);
      if (rows.isNotEmpty) {
        final raw = '${rows.first['state_val'] ?? ''}'.trim();
        if (raw.isNotEmpty) {
          final ls = raw
              .split(',')
              .map((s) => int.tryParse(s.trim()))
              .whereType<int>()
              .map((id) => names[id] ?? '事件#$id')
              .toList();
          if (ls.isNotEmpty) b.add('今天标了「今天不看了」：${ls.join('、')}');
        }
      }
    } catch (_) {}
  } catch (_) {}

  // ---- 今日：日程 ----
  b.section('今日日程');
  try {
    final scheds = await db.query('schedule_items', orderBy: 'sort_order ASC, id ASC');
    if (scheds.isEmpty) {
      b.add('没有设置日程项');
    } else {
      final recs = await db.query('schedule_records',
          where: 'date = ?', whereArgs: [date]);
      final doneMap = <int, bool>{};
      for (final r in recs) {
        doneMap[(r['item_id'] as num?)?.toInt() ?? 0] =
            ((r['done'] as num?)?.toInt() ?? 0) == 1;
      }
      final doneNames = <String>[];
      final todoNames = <String>[];
      var done = 0;
      for (final s in scheds) {
        final id = (s['id'] as num).toInt();
        final t = '${s['title'] ?? ''}'.trim();
        if (t.isEmpty) continue;
        if (doneMap[id] == true) {
          done++;
          if (doneNames.length < 12) doneNames.add(t);
        } else {
          if (todoNames.length < 12) todoNames.add(t);
        }
      }
      b.add('日程共 ${scheds.length} 项，已完成 $done 项'
          '${doneNames.isEmpty ? '' : '；已完成：${doneNames.join('、')}'}'
          '${todoNames.isEmpty ? '' : '；未完成：${todoNames.join('、')}'}');
    }
  } catch (_) {}

  // ---- 今日：战略聚焦 ----
  b.section('今日战略聚焦');
  try {
    final rows = await db.query('focus_items',
        where: 'date = ?', whereArgs: [date], orderBy: 'sort_order ASC, id ASC');
    if (rows.isEmpty) {
      b.add('今天没有设置战略聚焦');
    } else {
      for (final r in rows) {
        final dim = '${r['title'] ?? ''}'.trim();
        final step = '${r['next_step'] ?? ''}'.trim();
        final crit = '${r['done_criteria'] ?? ''}'.trim();
        final done = ((r['done'] as num?)?.toInt() ?? 0) == 1;
        final note = '${r['note'] ?? ''}'.trim();
        final rolled = ((r['rolled'] as num?)?.toInt() ?? 0) == 1;
        b.add('维度：${dim.isEmpty ? '未分类' : dim}｜下一步：${step.isEmpty ? '—' : step}'
            '｜完成标准：${crit.isEmpty ? '—' : crit}'
            '｜状态：${done ? '已突破' : '进行中'}'
            '${rolled ? '（由前一天顺延）' : ''}'
            '${note.isEmpty ? '' : '｜备注：$note'}');
      }
    }
  } catch (_) {}

  // ---- 今日：状态记录（自述） ----
  b.section('今日状态记录（我填的；沿用的已标明）');
  try {
    final items = await db.query('status_items', orderBy: 'sort_order ASC, id ASC');
    var any = false;
    final missing = <String>[];
    for (final it in items) {
      final id = (it['id'] as num).toInt();
      final name = '${it['name'] ?? ''}'.trim();
      final type = '${it['type'] ?? ''}';
      final allowInherit = ((it['allow_inherit'] as num?)?.toInt() ?? 1) == 1;

      final todayRecs = await db.query('status_records',
          where: 'item_id = ? AND date = ?', whereArgs: [id, date], limit: 1);
      if (todayRecs.isNotEmpty) {
        final r = todayRecs.first;
        final value = '${r['value'] ?? ''}'.trim();
        final recAt = '${r['recorded_at'] ?? ''}'.trim();
        if (type == 'image') {
          final imgs = await db.query('status_images',
              where: 'record_id = ?', whereArgs: [r['id']]);
          any = true;
          b.add('$name：有 ${imgs.length} 张图片'
              '${recAt.isEmpty ? '' : '（记录于 ${_hm(recAt)}）'}（图片内容不可见）');
          continue;
        }
        if (value.isEmpty) {
          missing.add(name);
          continue;
        }
        any = true;
        final isOldReview = name.contains('反思');
        b.add('$name${recAt.isEmpty ? '' : '（记录于 ${_hm(recAt)}）'}：$value'
            '${isOldReview ? ' ［这是历史复盘/AI 输出，不是今日新填的事实］' : ''}');
      } else if (type != 'image' && allowInherit) {
        final prev = await db.query(
          'status_records',
          where: "item_id = ? AND date < ? AND value != ''",
          whereArgs: [id, date],
          orderBy: 'date DESC',
          limit: 1,
        );
        if (prev.isNotEmpty) {
          any = true;
          b.add('$name：${'${prev.first['value'] ?? ''}'.trim()}'
              ' ［今日未填，沿用自 ${prev.first['date']}，不是今天的新情况］');
        } else {
          missing.add(name);
        }
      } else {
        missing.add(name);
      }
    }
    if (!any && missing.isEmpty) b.add('今天没有任何状态记录');
    if (missing.isNotEmpty) {
      b.add('今日未填写：${missing.join('、')}（未记录 ≠ 正常，不要假设它没问题）');
    }
  } catch (_) {}

  // ---- 近 7 天事件档案 ----
  b.section('近 $days 天事件档案（漏斗：机会 → 推到 → 开始 → 完成）');
  try {
    final profiles = await _loadProfiles(db, now: n, days: days, date: date);
    if (profiles.isEmpty) {
      b.add('近 $days 天没有事件活动记录');
    } else {
      for (final p in profiles) {
        b.add(p);
      }
    }
  } catch (_) {}

  // ---- 电量档 × 完成 ----
  b.section('开始时的电量档 vs 完成（近 14 天）');
  try {
    final stats = await batteryTierStats(db, now: n, days: 14);
    final known = stats.where((s) => s.label != '未记录').toList();
    if (known.isEmpty) {
      b.add('还没有带电量档的执行记录（这版之后开始的事才会记；旧记录归「未记录」）');
    } else {
      b.add('说明：只比较「开始那一刻在哪一档」，不代表成败是电量造成的；'
          '只算有结论的执行（做完 / 明确点了这次不做了），未结算与误触不计入；'
          '样本少于 5 次的档位不要下结论。');
      for (final s in known) {
        b.add('${s.label}：开始 ${s.started} 次，完成 ${s.done} 次（${s.rate}%）'
            '${s.weak ? '（样本少）' : ''}');
      }
    }
  } catch (_) {}

  // ---- 实验台账 ----
  b.section('实验台账（上次让你试的事，现在怎么样）');
  try {
    final active = await ReflectDb.activeExperiments(db);
    final recent = await ReflectDb.recentExperiments(db, limit: 12)
        .then((l) => l.where((e) => !e.active).toList());
    if (active.isEmpty && recent.isEmpty) {
      b.add('还没有实验记录');
    }
    for (final e in active) {
      final parsed = DateTime.tryParse(e.dueDate);
      final overdue = parsed != null && _ymd(n).compareTo(e.dueDate) > 0;
      b.add('[实验#${e.id}] 假设：${e.hypothesis}｜动作：${e.action}'
          '${e.whenText.isEmpty ? '' : '（${e.whenText}）'}'
          '｜成功判据：${e.criteria}｜到期：${e.dueDate}'
          '${overdue ? '（已到期，等结算）' : ''}');
    }
    for (final e in recent.take(5)) {
      b.add('[实验#${e.id} 已结算：${e.statusLabel}] ${e.hypothesis}'
          '｜动作：${e.action}'
          '${e.outcomeNote.isEmpty ? '' : '｜结果备注：${e.outcomeNote}'}');
    }
  } catch (_) {}

  return b.build(date);
}

/// 把每个有活动的事件拼成一段「档案」，返回可直接 add 的字符串列表。
/// 这是纯查库逻辑，放在独立函数里，方便单测时直接喂一个内存库。
Future<List<String>> loadEventProfileLines(
  Database db, {
  DateTime? now,
  int days = 7,
  required String date,
}) async {
  final out = <String>[];
  final profiles = await _loadProfiles(db, now: now ?? DateTime.now(), days: days, date: date);
  for (final p in profiles) {
    out.add(p);
  }
  return out;
}

Future<List<String>> _loadProfiles(
  Database db, {
  required DateTime now,
  required int days,
  required String date,
}) async {
  final out = <String>[];
  List<RoutineDef> defs;
  try {
    defs = await RoutineDb.load(db);
  } catch (_) {
    defs = const [];
  }
  if (defs.isEmpty) return out;

  final from = _ymd(now.subtract(Duration(days: days - 1)));
  // 近 N 天反馈（含所有信号）。
  List<Map<String, dynamic>> fb;
  try {
    final rows = await db.query('routine_feedback',
        where: 'at >= ?', whereArgs: ['$from'], orderBy: 'id ASC');
    fb = rows.map((e) => Map<String, dynamic>.from(e)).toList();
  } catch (_) {
    fb = const [];
  }

  // 近 N 天执行。
  List<Map<String, dynamic>> runs;
  try {
    final rows = await db.query('routine_runs',
        where: 'date >= ? AND date <= ?', whereArgs: [from, date], orderBy: 'id ASC');
    runs = rows.map((e) => Map<String, dynamic>.from(e)).toList();
  } catch (_) {
    runs = const [];
  }

  // 版本步骤。
  final stepCache = <String, List<String>>{};
  Future<List<String>> stepsOf(int rid, int ver) async {
    final key = '$rid@$ver';
    final cached = stepCache[key];
    if (cached != null) return cached;
    try {
      final vr = await db.query('routine_versions',
          columns: ['steps_json'],
          where: 'routine_id = ? AND version = ?',
          whereArgs: [rid, ver],
          limit: 1);
      final texts = vr.isEmpty
          ? const <String>[]
          : _stepTextsOf('${vr.first['steps_json'] ?? ''}');
      stepCache[key] = texts;
      return texts;
    } catch (_) {
      return const [];
    }
  }

  // 电量记录按天：有没有出现过能支撑该事件最低电量要求的一档。
  Map<String, List<int>> energyByDay = {};
  try {
    final rows = await db.query('battery_logs',
        columns: ['at', 'tier'], where: 'at >= ?', whereArgs: ['$from']);
    for (final r in rows) {
      final at = '${r['at'] ?? ''}';
      if (at.length < 10) continue;
      final d = at.substring(0, 10);
      final t = (r['tier'] as num?)?.toInt() ?? 1;
      if (t == kChaosTier) continue;
      energyByDay.putIfAbsent(d, () => []).add(t);
    }
  } catch (_) {}

  for (final def in defs) {
    final fid = fb.where((e) => ((e['routine_id'] as num?)?.toInt() ?? 0) == def.id && ((e['signal'] as num?)?.toInt() ?? -1) != kFbShown).length;
    final fruns = runs.where((r) => ((r['routine_id'] as num?)?.toInt() ?? 0) == def.id).toList();
    final fshow = fb.where((e) => ((e['routine_id'] as num?)?.toInt() ?? 0) == def.id && ((e['signal'] as num?)?.toInt() ?? -1) == kFbShown).toList();
    if (fshow.isEmpty && fid == 0 && fruns.isEmpty) continue;

    // 机会：近 N 天里，它的时段开着几天；其中有多少天有电量记录支撑。
    var windowDays = 0;
    var energyOkDays = 0;
    for (var i = days - 1; i >= 0; i--) {
      final d = DateTime(now.year, now.month, now.day).subtract(Duration(days: i));
      final ds = _ymd(d);
      var open = false;
      for (var half = 0; half < 48; half++) {
        final t = DateTime(d.year, d.month, d.day, half ~/ 2, (half % 2) * 30);
        if (t.isAfter(now)) break;
        if (def.inWindow(t)) {
          open = true;
          break;
        }
      }
      if (!open) continue;
      windowDays++;
      final tiers = energyByDay[ds] ?? const <int>[];
      if (tiers.any((t) => t >= def.minEnergy)) energyOkDays++;
    }

    final pushedDays = fshow.map((e) => '${e['at'] ?? ''}'.length >= 10 ? '${e['at']}'.substring(0, 10) : '').toSet().length;
    // V6.18：被拒按「一次滑走」算（连点已合并进 rej_n），不再按点击次数。
    final rejectRows = _mergedRejects(fb.where(
        (e) => ((e['routine_id'] as num?)?.toInt() ?? 0) == def.id));
    final rejected = rejectRows.length;
    final rejectClicks = rejectRows.fold<int>(
        0, (a, r) => a + (((r['rej_n'] as num?)?.toInt() ?? 1).clamp(1, 99)));
    final quit = fb.where((e) => ((e['routine_id'] as num?)?.toInt() ?? 0) == def.id && ((e['signal'] as num?)?.toInt() ?? -1) == kFbQuit).length;
    // 只有「做完了」和「明确点了这次不做了」才有结论。未结算、误触都不进
    // 完成率和断点——否则点开又退出会被算成「总是卡在第 1 步」。
    final states = {for (final r in fruns) r['id']: RoutineDb.endStateOf(r)};
    final settled = fruns
        .where((r) => states[r['id']] == kEndDone || states[r['id']] == kEndAborted)
        .toList();
    final unsetCount = states.values.where((v) => v == kEndUnset).length;
    final discardCount = states.values.where((v) => v == kEndDiscard).length;
    final started = settled.length;
    final completed = settled.where((r) => states[r['id']] == kEndDone).length;
    final abortedCount = settled.where((r) => states[r['id']] == kEndAborted).length;
    final quickRuns = settled.where((r) => ((r['quick'] as num?)?.toInt() ?? 0) == 1).toList();
    final quickDone = quickRuns.where((r) => states[r['id']] == kEndDone).length;

    final abortedSteps = <int, int>{};
    for (final r in settled) {
      if (states[r['id']] != kEndAborted) continue;
      final a = (r['aborted_at'] as num?)?.toInt() ?? 0;
      if (a > 0) abortedSteps[a] = (abortedSteps[a] ?? 0) + 1;
    }

    final feels = settled
        .map((r) => (r['feel'] as num?)?.toInt() ?? -1)
        .where((f) => f >= 0)
        .toList();
    final feelGood = feels.where((f) => f == 1).length;
    final feelHard = feels.where((f) => f == 2).length;
    final feelEasy = feels.where((f) => f == 0).length;

    // 中位时长。
    final durations = <int>[];
    for (final r in settled) {
      final a = DateTime.tryParse('${r['started_at'] ?? ''}');
      final b = DateTime.tryParse('${r['ended_at'] ?? ''}');
      if (a == null || b == null) continue;
      final s = b.difference(a).inSeconds;
      if (s > 0) durations.add(s);
    }
    durations.sort();
    String median = '';
    if (durations.isNotEmpty) {
      final m = durations[durations.length ~/ 2];
      median = m < 60 ? '$m 秒' : '${(m / 60).toStringAsFixed(m % 60 == 0 ? 0 : 1)} 分钟';
    }

    // 最近 3 次逐条。
    final recent = <String>[];
    final recentPool = fruns
        .where((r) => states[r['id']] != kEndDiscard)
        .toList();
    for (final r in recentPool.reversed.take(3).toList().reversed) {
      final rid = (r['routine_id'] as num?)?.toInt() ?? 0;
      final ver = (r['version'] as num?)?.toInt() ?? 1;
      final steps = await stepsOf(rid, ver);
      final startedAt = '${r['started_at'] ?? ''}';
      final endedAt = '${r['ended_at'] ?? ''}';
      final rstate = states[r['id']] ?? '';
      final ds = (r['done_steps'] as num?)?.toInt() ?? 0;
      final ts = (r['total_steps'] as num?)?.toInt() ?? 0;
      final ab = (r['aborted_at'] as num?)?.toInt() ?? 0;
      final reason = _abortReasonLabel('${r['abort_reason'] ?? ''}');
      final quick = ((r['quick'] as num?)?.toInt() ?? 0) == 1;
      final parts = <String>['${_shortAt(startedAt)} ${quick ? '2分钟版' : '完整版'}'];
      if (rstate == kEndDone) {
        parts.add('完成 $ds/$ts');
      } else if (rstate == kEndAborted) {
        if (ab > 0) {
          final idx = ab - 1;
          final st = idx >= 0 && idx < steps.length ? steps[idx] : '';
          parts.add('断在第 $ab 步${st.isEmpty ? '' : '（“$st”）'}');
        } else {
          parts.add('明确停下');
        }
      } else {
        parts.add('未结算（没点按钮）');
      }
      if (reason.isNotEmpty) parts.add('原因：$reason');
      final feel = (r['feel'] as num?)?.toInt() ?? -1;
      if (feel >= 0) parts.add('体感：${_feelLabel(feel)}');
      final d = endedAt.isEmpty ? '' : _durText(startedAt, endedAt);
      if (d.isNotEmpty) parts.add(d);
      recent.add(parts.join('，'));
    }

    final segs = <String>[];
    segs.add('「${def.name}」（${def.kindLabel}，时段 ${def.windowLabel}，每日上限 ${def.quotaPerDay}，当前 v${def.activeVersion}，${def.isOpen ? '直接打开 App' : '${def.spans.isEmpty ? 0 : (def.activeVersion > 0 ? (await stepsOf(def.id, def.activeVersion)).length : 0)} 步'}${def.quickSteps.isNotEmpty ? '，2 分钟版 ${def.quickSteps.length} 步' : ''}）');
    segs.add('机会：$days 天里时段开着 $windowDays 天，其中电量记录满足最低要求 $energyOkDays 天（无电量记录的天未计入）');
    segs.add('推到 $pushedDays 天；被拒 $rejected 次'
        '${rejectClicks > rejected ? '（含连点 ${rejectClicks - rejected} 下，已合并）' : ''}'
        '；中途退出 $quit 次');
    segs.add('有结论的开始 $started 次：完成 $completed，明确中断 $abortedCount'
        '${quickRuns.isEmpty ? '' : '；2分钟版 $quickDone/${quickRuns.length}'}'
        '${unsetCount > 0 ? '；另有 $unsetCount 次未结算（没点按钮，不计入）' : ''}'
        '${discardCount > 0 ? '；误触 $discardCount 次（不计入）' : ''}');
    if (abortedSteps.isNotEmpty) {
      final sorted = abortedSteps.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      final parts = <String>[];
      for (final e in sorted.take(3)) {
        final steps = await stepsOf(def.id, def.activeVersion);
        final idx = e.key - 1;
        final st = idx >= 0 && idx < steps.length ? steps[idx] : '';
        parts.add('第 ${e.key} 步 ×${e.value}${st.isEmpty ? '' : '（“$st”）'}');
      }
      segs.add('断点集中在：${parts.join('、')}');
    }
    if (feels.isNotEmpty) {
      segs.add('体感：刚好 $feelGood、太难 $feelHard、太简单 $feelEasy（共 ${feels.length} 次评分）');
    }
    if (median.isNotEmpty) segs.add('中位用时：$median');
    if (recent.isNotEmpty) segs.add('最近几次：${recent.join('；')}');
    out.add(segs.join('；'));
  }
  return out;
}

/// 现场版证据包（快问用）。短、只带此刻用得上的。
Future<ReflectPack> buildQuickPack(
  Database db, {
  required String date,
  String? contextLine,
  DateTime? now,
}) async {
  final n = now ?? DateTime.now();
  final b = _PackBuilder();
  b.raw('时间：${_hm(n.toIso8601String())}（${_weekdayName(n.weekday)}）');

  try {
    final tier = await BatteryDb.current(db, n);
    b.add('当前电量档：${_tierName(tier)}');
  } catch (_) {}

  try {
    final runs = await db.rawQuery(
      'SELECT r.*, d.name AS routine_name FROM routine_runs r '
      'LEFT JOIN routines d ON d.id = r.routine_id '
      'WHERE r.date = ? ORDER BY r.id ASC',
      [date],
    );
    if (runs.isNotEmpty) {
      final done = <String>[];
      final quit = <String>[];
      var unset = 0;
      for (final r in runs) {
        final nm = '${r['routine_name'] ?? '已删除的事件'}';
        final st = RoutineDb.endStateOf(r);
        final ab = (r['aborted_at'] as num?)?.toInt() ?? 0;
        final reason = _abortReasonLabel('${r['abort_reason'] ?? ''}');
        if (st == kEndDone) {
          done.add(nm);
        } else if (st == kEndAborted) {
          quit.add('$nm${ab > 0 ? '（第 $ab 步${reason.isEmpty ? '' : '，$reason'}）' : ''}');
        } else if (st == kEndUnset) {
          unset++;
        }
      }
      if (done.isNotEmpty) b.add('今天已完成：${done.join('、')}');
      if (quit.isNotEmpty) b.add('今天明确停下：${quit.join('、')}');
      if (unset > 0) b.add('今天有 $unset 次开始了没结算（没点按钮就离开，不代表没做）');
    }
  } catch (_) {}

  if (contextLine != null && contextLine.trim().isNotEmpty) {
    b.add('此刻场景：${contextLine.trim()}');
  }

  try {
    final active = await ReflectDb.activeExperiments(db);
    if (active.isNotEmpty) {
      final ds = _ymd(n);
      for (final e in active) {
        if (ds.compareTo(e.dueDate) >= 0) {
          b.add('到期待结算的实验#${e.id}：${e.hypothesis}｜动作：${e.action}｜判据：${e.criteria}');
        }
      }
    }
  } catch (_) {}

  try {
    final notes = await ReflectDb.notesOfDay(db, date, kind: 'quick', limit: 2);
    for (final nte in notes.reversed) {
      final q = '${nte['question'] ?? ''}'.trim();
      final a = '${nte['answer'] ?? ''}'.trim();
      if (q.isEmpty) continue;
      final clip = a.length > 100 ? '${a.substring(0, 100)}…' : a;
      b.add('今天稍早问过：$q → $clip');
    }
  } catch (_) {}

  return b.build(date);
}

/// 解析模型返回的复盘 JSON（容忍 ```json 围栏 / 前后闲话）。
Map<String, dynamic>? parseReviewJson(String raw) {
  var s = raw.trim();
  if (s.isEmpty) return null;
  final fence = RegExp(r'```(?:json)?\s*([\s\S]*?)```', caseSensitive: false).firstMatch(s);
  if (fence != null) s = fence.group(1)!.trim();
  final start = s.indexOf('{');
  final end = s.lastIndexOf('}');
  if (start < 0 || end <= start) return null;
  s = s.substring(start, end + 1);
  try {
    final d = jsonDecode(s);
    if (d is Map) return Map<String, dynamic>.from(d);
  } catch (_) {}
  return null;
}
