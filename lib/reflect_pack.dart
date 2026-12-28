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
    case 'reminder':
      return '到点提醒';
    case 'timer':
      return '步骤计时';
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
        } else if (state == kEndPaused) {
          // 暂停只是保留现场，不是完成也不是中断——按未结算统一处理。
          tail.add('未结算（暂停中，没点按钮结束，不代表没做）');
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
          case 'reminder':
            return '到点提醒';
          case 'timer':
            return '步骤计时';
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

  // ---- 今日：目标对照 ----
  // 复盘能不能说「跑没跑偏」，靠这一块：把今天做的事按「挂到哪个规划目标」
  // 聚合。整棵规划树不进来（会稀释注意力），只进来「挂过事件的目标」。
  b.section('今日目标对照');
  try {
    final lines = await _goalTodayLines(db, date: date);
    for (final l in lines) {
      b.add(l);
    }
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

  // ---- 近 7 天需关注 ----
  b.section('近 $days 天需关注（只列异常，最多 5 条；次数口径）');
  try {
    final lines = await _loadAttentionLines(db, now: n, days: days, date: date);
    if (lines.isEmpty) {
      b.add('近 $days 天没有事件活动记录');
    } else {
      for (final l in lines) {
        b.add(l);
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

/// 今日目标对照：把今天做的事按「挂到哪个规划目标」聚合。
///
/// 只读三层，整棵规划树不进复盘（会稀释注意力）：
/// - 有事件挂靠、今天做了的目标 → 「目标：做了哪些事件（N 件，完成 M）」；
/// - 有事件挂靠、今天没动的目标 → 「今天没动：…」；
/// - 没挂目标的事件 → 单列「规划外」。
Future<List<String>> _goalTodayLines(Database db, {required String date}) async {
  final out = <String>[];
  // id -> (name, plan_goal)
  final routines = <int, Map<String, String>>{};
  try {
    final rs = await db.query('routines', columns: ['id', 'name', 'plan_goal']);
    for (final r in rs) {
      routines[(r['id'] as num).toInt()] = {
        'name': '${r['name'] ?? ''}',
        'goal': '${r['plan_goal'] ?? ''}'.trim(),
      };
    }
  } catch (_) {
    return out;
  }

  // 今天有结论的执行（做完 / 明确中断）；未结算、误触不进对照。
  final startsByRoutine = <int, int>{};
  final doneByRoutine = <int, int>{};
  try {
    final rows =
        await db.query('routine_runs', where: 'date = ?', whereArgs: [date]);
    for (final r in rows) {
      final st = RoutineDb.endStateOf(r);
      if (st != kEndDone && st != kEndAborted) continue;
      final rid = (r['routine_id'] as num?)?.toInt() ?? 0;
      startsByRoutine[rid] = (startsByRoutine[rid] ?? 0) + 1;
      if (st == kEndDone) {
        doneByRoutine[rid] = (doneByRoutine[rid] ?? 0) + 1;
      }
    }
  } catch (_) {}

  final goalEvents = <String, List<String>>{}; // 目标 -> 今天做了的事件名
  final goalDone = <String, int>{};
  final unplanned = <String>[];
  final allGoals = <String>{};
  for (final e in routines.entries) {
    final goal = e.value['goal']!;
    final name = e.value['name']!;
    if (goal.isNotEmpty) allGoals.add(goal);
    final n = startsByRoutine[e.key] ?? 0;
    if (n == 0) continue;
    if (goal.isEmpty) {
      unplanned.add(name);
    } else {
      goalEvents.putIfAbsent(goal, () => []).add(name);
      goalDone[goal] = (goalDone[goal] ?? 0) + (doneByRoutine[e.key] ?? 0);
    }
  }

  if (allGoals.isEmpty) {
    out.add('还没有事件挂到规划目标（全部算「规划外」）。'
        '建议给常做的事标一下它在为规划里的哪条出力。');
    if (unplanned.isNotEmpty) _addNames(out, '规划外', unplanned, 8);
    return out;
  }

  final moved = <String>[];
  for (final g in allGoals) {
    final evs = goalEvents[g];
    if (evs == null || evs.isEmpty) continue;
    final d = goalDone[g] ?? 0;
    moved.add('$g：${evs.join('、')}（${evs.length} 件，完成 $d）');
  }
  final idle = allGoals.where((g) => goalEvents[g] == null || goalEvents[g]!.isEmpty).toList();

  if (moved.isNotEmpty) {
    out.addAll(moved);
  } else {
    out.add('今天做的全在规划外（挂了目标的一个都没动）。');
  }
  if (idle.isNotEmpty) {
    out.add('今天没动：${idle.take(5).join('、')}'
        '${idle.length > 5 ? '（等 ${idle.length} 个）' : ''}');
  }
  if (unplanned.isNotEmpty) {
    _addNames(out, '规划外（没挂目标）', unplanned, 8);
  }
  return out;
}

void _addNames(List<String> out, String head, List<String> names, int cap) {
  final shown = names.take(cap).join('、');
  var line = '$head：$shown（共 ${names.length} 件）';
  if (names.length > cap) line += '，另有 ${names.length - cap} 件未列出';
  out.add(line);
}

/// 把每个有活动的事件拼成一段「档案」，返回可直接 add 的字符串列表。
/// 这是纯查库逻辑，放在独立函数里，方便单测时直接喂一个内存库。
/// 近 N 天「需关注」：只保留不对劲的事件（最多 5 条），正常的折成一行。
///
/// 口径全部是「次」：
/// - 推 = 一轮：同一事件同一天 2 小时内、推出去后你还没动作，再次露出不重复计；
///   你有了动作（拒 / 开始 / 完成）或跨天、超过 2 小时，再推才算新的一轮。
/// - 拒 = 一次滑走（连点合并）。
/// - 开始 / 完 / 中断 = 有结论的执行（做完 / 明确点了这次不做了）；
///   未结算单列，不混进完成率。
///
/// 样本少于 5 次只报原始数，不算百分比；纯规则筛选，AI 只负责解释。
Future<List<String>> _loadAttentionLines(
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
  List<Map<String, dynamic>> fb;
  try {
    final rows = await db.query('routine_feedback',
        where: 'at >= ?', whereArgs: ['$from'], orderBy: 'id ASC');
    fb = rows.map((e) => Map<String, dynamic>.from(e)).toList();
  } catch (_) {
    fb = const [];
  }
  List<Map<String, dynamic>> runs;
  try {
    final rows = await db.query('routine_runs',
        where: 'date >= ? AND date <= ?', whereArgs: [from, date], orderBy: 'id ASC');
    runs = rows.map((e) => Map<String, dynamic>.from(e)).toList();
  } catch (_) {
    runs = const [];
  }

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

  final abnormal = <_AttnItem>[];
  var normalCount = 0;
  var normalPushes = 0;
  var normalDone = 0;

  for (final def in defs) {
    final mine = fb
        .where((e) => ((e['routine_id'] as num?)?.toInt() ?? 0) == def.id)
        .toList();
    final fruns = runs
        .where((r) => ((r['routine_id'] as num?)?.toInt() ?? 0) == def.id)
        .toList();
    final fshow = mine
        .where((e) => ((e['signal'] as num?)?.toInt() ?? -1) == kFbShown)
        .toList();
    final otherFb = mine.length - fshow.length;

    // 机会：近 N 天里它的时段开着几天。
    var windowDays = 0;
    for (var i = days - 1; i >= 0; i--) {
      final d = DateTime(now.year, now.month, now.day)
          .subtract(Duration(days: i));
      var open = false;
      for (var half = 0; half < 48; half++) {
        final t = DateTime(d.year, d.month, d.day, half ~/ 2, (half % 2) * 30);
        if (t.isAfter(now)) break;
        if (def.inWindow(t)) {
          open = true;
          break;
        }
      }
      if (open) windowDays++;
    }

    // 时段从没开过、也没任何反馈和执行：跟这个事件无关，跳过。
    if (windowDays == 0 && fshow.isEmpty && otherFb == 0 && fruns.isEmpty) {
      continue;
    }

    final rejectRows = _mergedRejects(mine);
    final rejected = rejectRows.length;
    final rejectClicks = rejectRows.fold<int>(
        0, (a, r) => a + (((r['rej_n'] as num?)?.toInt() ?? 1).clamp(1, 99)));

    final states = {for (final r in fruns) r['id']: RoutineDb.endStateOf(r)};
    final settled = fruns
        .where((r) => states[r['id']] == kEndDone || states[r['id']] == kEndAborted)
        .toList();
    final started = settled.length;
    final completed =
        settled.where((r) => states[r['id']] == kEndDone).length;
    final abortedCount =
        settled.where((r) => states[r['id']] == kEndAborted).length;
    // paused 只是保留现场：复盘里按未结算统一处理，不算完成也不算中断。
    final unsetCount = states.values
        .where((v) => v == kEndUnset || v == kEndPaused)
        .length;
    // 旧版「中途退出」信号，和同一条执行的中断记录是同一件事，取大者不重复计。
    final quit = mine
        .where((e) => ((e['signal'] as num?)?.toInt() ?? -1) == kFbQuit)
        .length;
    final interrupted = abortedCount >= quit ? abortedCount : quit;

    // 推的轮次：推出去后你有了动作，或跨天、超 2 小时，再推才算新的一轮。
    final evts = <List<Object>>[]; // [时间, 0=露出 / 1=动作]
    for (final s in fshow) {
      final t = DateTime.tryParse('${s['at'] ?? ''}');
      if (t != null) evts.add([t, 0]);
    }
    for (final r in rejectRows) {
      final t = DateTime.tryParse('${r['at'] ?? ''}');
      if (t != null) evts.add([t, 1]);
    }
    for (final r in fruns) {
      final t = DateTime.tryParse('${r['started_at'] ?? ''}');
      if (t != null) evts.add([t, 1]);
    }
    for (final f in mine.where((e) {
      final s = (e['signal'] as num?)?.toInt() ?? -1;
      return s == kFbDone || s == kFbDoneUp;
    })) {
      final t = DateTime.tryParse('${f['at'] ?? ''}');
      if (t != null) evts.add([t, 1]);
    }
    evts.sort((a, b) {
      final c = (a[0] as DateTime).compareTo(b[0] as DateTime);
      if (c != 0) return c;
      return (a[1] as int).compareTo(b[1] as int);
    });
    var rounds = 0;
    var openRound = false;
    DateTime? lastShow;
    for (final ev in evts) {
      final t = ev[0] as DateTime;
      if ((ev[1] as int) == 0) {
        final sameRound = openRound &&
            lastShow != null &&
            _ymd(t) == _ymd(lastShow) &&
            t.difference(lastShow) <= const Duration(hours: 2);
        if (!sameRound) rounds++;
        openRound = true;
        lastShow = t;
      } else {
        openRound = false;
      }
    }
    final pushDays = fshow
        .map((e) => '${e['at'] ?? ''}'.length >= 10
            ? '${e['at']}'.substring(0, 10)
            : '')
        .where((s) => s.isNotEmpty)
        .toSet()
        .length;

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
    final feelHard = feels.where((f) => f == 2).length;
    final quickRuns = settled
        .where((r) => ((r['quick'] as num?)?.toInt() ?? 0) == 1)
        .length;
    final quickDone = settled
        .where((r) =>
            ((r['quick'] as num?)?.toInt() ?? 0) == 1 &&
            states[r['id']] == kEndDone)
        .length;

    // ---- 规则判定：盖住才会浮上来 ----
    final flags = <String>[];
    var score = 0.0;
    final pushBase = rounds < rejected ? rejected : rounds;

    // 1) 时段开着、却一次都没被推过（最上游的盲区）。
    if (windowDays >= 3 && pushBase == 0) {
      flags.add('时段开着 $windowDays 天，一次都没被推过'
          '${started > 0 ? '（自己挑过 $started 次）' : ''}');
      score += 4.0;
    }

    // 2) 拒 / 推 过半。
    if (rejected > 0 && pushBase > 0) {
      final rate = rejected / pushBase;
      if (pushBase >= 5) {
        if (rate >= 0.5) {
          flags.add('拒/推 ${(rate * 100).round()}%（$rejected/$pushBase）');
          score += 3.0 + rate * 2;
        }
      } else if (pushBase >= 3 && rejected >= 2 && rate >= 0.5) {
        flags.add('拒 $rejected/$pushBase 轮（样本少，先看数）');
        score += 1.5 + rate;
      }
    }

    // 3) 中断率高（含旧版中途退出）。
    if (interrupted > 0) {
      final base = started < interrupted ? interrupted : started;
      final rate = interrupted / base;
      if (base >= 5) {
        if (rate >= 0.4) {
          flags.add('中断 ${(rate * 100).round()}%（$interrupted/$base）');
          score += 3.0 + rate * 2;
        }
      } else if (interrupted >= 2) {
        flags.add('中断 $interrupted/$base（样本少，先看数）');
        score += 2.0;
      }
    }

    // 4) 断点集中在同一步。
    if (abortedSteps.isNotEmpty) {
      final top = abortedSteps.entries
          .reduce((a, b) => a.value >= b.value ? a : b);
      if (top.value >= 2) {
        final steps = await stepsOf(def.id, def.activeVersion);
        final idx = top.key - 1;
        final st = idx >= 0 && idx < steps.length ? steps[idx] : '';
        flags.add('断点集中在第 ${top.key} 步${st.isEmpty ? '' : '「$st」'}'
            '×${top.value}');
        score += 2.5;
      }
    }

    // 5) 体感「太难」占多数。
    if (feels.length >= 2 && feelHard * 2 > feels.length) {
      flags.add('体感太难 $feelHard/${feels.length}');
      score += 2.0;
    }

    // 6) 未结算堆积（点开没点按钮）。
    if (unsetCount >= 2) {
      flags.add('未结算 $unsetCount 次（点开没点按钮）');
      score += 1.5;
    }

    if (flags.isEmpty) {
      normalCount++;
      normalPushes += rounds;
      normalDone += completed;
      continue;
    }

    final stats = <String>[];
    if (rounds > 0) stats.add('推 $rounds 次（$pushDays 天）');
    if (rejected > 0) {
      stats.add('拒 $rejected 次'
          '${rejectClicks > rejected ? '（含连点 ${rejectClicks - rejected} 下）' : ''}');
    }
    if (started > 0) stats.add('开始 $started 次');
    if (completed > 0) stats.add('完 $completed 次');
    if (interrupted > 0) stats.add('中断 $interrupted 次');
    if (unsetCount > 0) stats.add('未结算 $unsetCount 次');
    if (quickRuns > 0) stats.add('2分钟版 $quickDone/$quickRuns');
    if (stats.isEmpty) stats.add('无动作');
    final where = def.windowLabel.isEmpty
        ? def.kindLabel
        : '${def.kindLabel}，时段 ${def.windowLabel}';
    abnormal.add(_AttnItem(score, '「${def.name}」（$where）｜${stats.join(' · ')}', flags));
  }

  abnormal.sort((a, b) {
    final c = b.score.compareTo(a.score);
    if (c != 0) return c;
    return a.title.compareTo(b.title);
  });
  final shown = abnormal.length > 5 ? abnormal.sublist(0, 5) : abnormal;
  for (var i = 0; i < shown.length; i++) {
    out.add('${i + 1} ${shown[i].title}');
    out.add('  异常：${shown[i].flags.join('；')}');
  }
  if (abnormal.length > shown.length) {
    out.add('另有 ${abnormal.length - shown.length} 个事件也有异常，未展开（需要时追问）');
  }
  if (normalCount > 0) {
    out.add('其余 $normalCount 个事件无异常：推 $normalPushes 次 · 完 $normalDone 次'
        '（未展开；需要时在「问一句」里追问）');
  }
  if (out.isNotEmpty) {
    out.insert(0, '（口径：均为次数。推=轮次，同一事件同一天 2 小时内、你还没动作就再露出不重复计；'
        '括号里是天数；拒=一次滑走，连点合并；样本少于 5 次只报原始数、不算百分比）');
  }
  return out;
}

class _AttnItem {
  final double score;
  final String title;
  final List<String> flags;
  const _AttnItem(this.score, this.title, this.flags);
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
        } else if (st == kEndUnset || st == kEndPaused) {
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
