// 医疗模块（Medical）
// 对应宪法导图里的「医疗建设」，与「规划 / 文化」同级：
//   预防：在电量掉下去之前拦一道（防电量过低 / 防暴食 / 防恐慌式学习）
//   急救：已经崩了怎么办（<15% 四步、暴食后、恐慌熬夜止损），一键进全屏急救模式
//   治疗：把电量补回来（恢复手段按「当前电量 + 可用时间」推荐，记录实际恢复量）
//   分级：不同电量档位下，哪些娱乐允许、哪些禁止（现在只能做这些）
//
// 顶部常驻「前额叶电量」血条，是整页的仪表；所有记录落到 medical_logs / medical_events，
// 既能回看趋势，也把 now / min / 急救次数写进 ui_states 供帝国页读取。

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:sqflite/sqflite.dart';

import 'battery.dart';
import 'event_tile.dart';
import 'event_domain.dart';
import 'routine.dart';
import 'routine_edit.dart';
import 'routine_page.dart';

// ==================== 常量与纯函数 ====================

const Color kMedInk = Color(0xFF1E293B);
const Color kMedSub = Color(0xFF64748B);
const Color kMedLine = Color(0xFFE2E8F0);
const Color kMedAccent = Color(0xFFB91C1C); // 医疗用暗红，和规划/文化区分
const Color kMedSoft = Color(0xFFFEF2F2);

// 治疗这一页的亮色：薄荷白 + 青绿。
//
// 急救那套红黑是「出事」的颜色，治疗是「补回来」，不该跟着一起紧张。
// 这两页共用同一种卡片结构（EventTile），只有强调色不同。
const Color kTreatBg = Color(0xFFF4FBF8);
const Color kTreatInk = Color(0xFF2F3A38);
const Color kTreatSub = Color(0xFF8B9C97);
const Color kTreatLine = Color(0xFFE1EFEA);
const Color kTreatAccent = Color(0xFF3FAF98);

/// 电量四档：1 满血 / 2 尚可 / 3 吃紧 / 4 见底。
int medicalTierOf(int battery) {
  if (battery >= 60) return 1;
  if (battery >= 30) return 2;
  if (battery >= 15) return 3;
  return 4;
}

Color medicalBatteryColor(int battery) {
  if (battery >= 60) return const Color(0xFF0E7490);
  if (battery >= 30) return const Color(0xFFD97706);
  if (battery >= 15) return const Color(0xFFEA580C);
  return const Color(0xFFDC2626);
}

String medicalTierName(int tier) {
  switch (tier) {
    case 1:
      return '绿灯区';
    case 2:
      return '黄灯区';
    case 3:
      return '橙灯区';
    default:
      return '红灯区';
  }
}

/// 电量文案：不评价人，只说状态和下一步。
String medicalBatteryHint(int battery) {
  if (battery >= 60) return '血条充足，可以碰难一点的事';
  if (battery >= 30) return '还能推，但别再开新坑';
  if (battery >= 15) return '开始省电：只做已经排好的事';
  return '见底了：放空，只执行最低限度日程';
}

/// 恢复手段的推荐分：预计恢复高、耗时短、门槛低者优先。
/// 电量见底时只推 10 分钟内、能躺着做的。
double medicalTreatScore(Map plan, int battery) {
  final gain = (plan['gain'] as num?)?.toInt() ?? 10;
  final minutes = (plan['minutes'] as num?)?.toInt() ?? 15;
  var score = gain - minutes * 0.25;
  if (battery < 15) score += minutes <= 10 ? 8 : -12;
  if (battery < 30) score += minutes <= 20 ? 3 : -3;
  return score;
}

List<Map> medicalSortTreats(List plans, int battery) {
  final list = plans
      .map((e) => Map<String, dynamic>.from(e as Map))
      .where((e) => (e['active'] as num?)?.toInt() != 0)
      .toList();
  list.sort((a, b) =>
      medicalTreatScore(b, battery).compareTo(medicalTreatScore(a, battery)));
  return list;
}

/// 治疗事件（V6.1 起治疗也是事件）怎么排。
///
/// 不再看电量。那个百分比是拿时间估出来的，估到「63%」这种精度纯属自欺；
/// 真正有信息量的只有两件：这件东西以前管不管用，以及它要占多久。
/// 所以：先说好一点的排前面，同样好用的先给短的——短的不是更好，
/// 是更容易真的开始。
///
/// 样本不到 2 次按 0.5 算，试一次就排第一是运气不是结论。
List<RoutineDef> medicalRankTreatEvents(
    List<RoutineDef> all, Map<int, TreatStat> stats) {
  int minutesOf(RoutineDef r) => r.minutes > 0 ? r.minutes : 15;
  final arr = [...all];
  arr.sort((a, b) {
    final ra = stats[a.id]?.rate ?? 0.5;
    final rb = stats[b.id]?.rate ?? 0.5;
    if ((ra - rb).abs() > 0.001) return rb.compareTo(ra);
    final ma = minutesOf(a);
    final mb = minutesOf(b);
    if (ma != mb) return ma.compareTo(mb);
    return a.id.compareTo(b.id);
  });
  return arr;
}

/// 一行一条：把多行文本拆成步骤，空行丢掉。
List<String> medicalSplitLines(String raw) => raw
    .split(RegExp(r'\r?\n'))
    .map((e) => e.replaceFirst(RegExp(r'^\s*[-·•]\s*'), '').trim())
    .where((e) => e.isNotEmpty)
    .toList();

// ---------- 内置预案 ----------

const List<Map<String, dynamic>> kMedicalBuiltinPlans = [
  // 预防
  {
    'kind': 'prevent',
    'title': '防止前额叶电量过低',
    'trigger': '连续开会 / 刷手机 2 小时后，注意力开始飘、看同一行字三遍',
    'steps': ['离开屏幕 5 分钟，站起来', '喝水，顺便走到窗边', '把下一件事降级成一个最小动作'],
    'tier': 0,
  },
  {
    'kind': 'prevent',
    'title': '防止暴饮暴食',
    'trigger': '下午 4 点后情绪发空，开始想点外卖 / 找甜的',
    'steps': ['先喝 300ml 水，等 5 分钟', '补一份蛋白或坚果', '等 15 分钟再决定要不要点'],
    'tier': 0,
  },
  {
    'kind': 'prevent',
    'title': '防止恐慌式学习 / 做事',
    'trigger': '同时打开一堆资料，心跳加快，越看越慌',
    'steps': ['只留一个文件 / 一个页面', '设 15 分钟计时，只做这一件', '先写一行输出，哪怕很烂'],
    'tier': 0,
  },
  // 急救
  {
    'kind': 'emergency',
    'title': '电量低于 15% 的急救',
    'trigger': '血条 <15%，脑子转不动、想发火、想刷到天亮',
    'steps': [
      '放空大脑：躺下或靠着，什么都不想',
      '放弃任何高耗能娱乐：短视频、游戏、争论都停',
      '不要提出什么提议，也别做任何决定',
      '仅默默执行打了「最低限度」标签的日程，维持秩序稳定',
    ],
    'tier': 4,
  },
  {
    'kind': 'emergency',
    'title': '暴饮暴食后的止损',
    'trigger': '已经吃超了，开始自责、想催吐或继续吃',
    'steps': [
      '先停止自责，这是一次事件不是人格',
      '散步 10 分钟，别躺下',
      '喝水，不加餐也不催吐',
      '在医疗页记一次，明天照常吃'
    ],
    'tier': 0,
  },
  {
    'kind': 'emergency',
    'title': '恐慌式学习 / 熬夜的紧急止损',
    'trigger': '已经陷进去了：越学越慌，或已经熬过 1 点',
    'steps': ['立刻停，合上电脑 / 锁屏', '洗漱，把手机放到够不到的地方', '上床，允许自己今天没做完', '明天只补一件最重要的事'],
    'tier': 0,
  },
  // 治疗
  {
    'kind': 'treat',
    'title': '闭眼放空',
    'trigger': '',
    'steps': [],
    'minutes': 10,
    'gain': 10,
    'tier': 0
  },
  {
    'kind': 'treat',
    'title': '户外快走',
    'trigger': '',
    'steps': [],
    'minutes': 20,
    'gain': 20,
    'tier': 0
  },
  {
    'kind': 'treat',
    'title': '力量训练',
    'trigger': '',
    'steps': [],
    'minutes': 30,
    'gain': 25,
    'tier': 0
  },
  {
    'kind': 'treat',
    'title': '晒太阳',
    'trigger': '',
    'steps': [],
    'minutes': 15,
    'gain': 12,
    'tier': 0
  },
  {
    'kind': 'treat',
    'title': '冷水洗脸 / 冲个澡',
    'trigger': '',
    'steps': [],
    'minutes': 5,
    'gain': 8,
    'tier': 0
  },
  {
    'kind': 'treat',
    'title': '23:00 前上床',
    'trigger': '',
    'steps': [],
    'minutes': 30,
    'gain': 30,
    'tier': 0
  },
  {
    'kind': 'treat',
    'title': '和人聊 15 分钟（不谈工作）',
    'trigger': '',
    'steps': [],
    'minutes': 15,
    'gain': 15,
    'tier': 0
  },
  {
    'kind': 'treat',
    'title': '断网 30 分钟',
    'trigger': '',
    'steps': [],
    'minutes': 30,
    'gain': 15,
    'tier': 0
  },
];

// ---------- 归因 ----------

// 急救走完之后的那个问题。选项是「打穿方式」，不是「症状」——
// 「累」没法拆，「开了一下午会」能拆。
const List<String> kMedicalCauses = [
  '开会 / 连续说话',
  '刷手机停不下来',
  '没吃饭 / 血糖低',
  '熬夜 / 没睡够',
  '同时开太多事',
  '被人消耗 / 情绪冲突',
];

/// 一次归因的聚合：这件事把你打穿了几次、最后一次是哪天、你有没有写对策。
class MedicalCause {
  final String name;
  final int count;
  final String last;
  final String note;
  const MedicalCause({
    required this.name,
    required this.count,
    required this.last,
    this.note = '',
  });
  bool get hasNote => note.trim().isNotEmpty;
}

// ---------- 电量三档 ----------

/// 电量只留三档。0–100 的滑块既测不准（每次基准都在漂），
/// 也算不出「恢复了几点」——那个数是用噪声在算账。
///
/// 三档现在只在「现在」页设（battery.dart 的 kBatteryTiers），这一页只读。
/// 这里留下的是一条换算：把代表值折回 0/1/2，给「< 15% 就是危重」的旧判定用。
/// 治疗排序已经不看它了——那个百分比估不准，别拿它替人做决定。
int medicalTierIndex(int battery) {
  if (battery >= 60) return 0; // 够用：难的事放这时候
  if (battery >= 15) return 1; // 吃紧：还能推，别开新坑
  return 2; // 见底：只做最低限度
}

/// 每个恢复动作一句话，说「怎么做」，不说「有什么好处」。
const Map<String, String> kTreatHints = {
  '闭眼放空': '不用睡着，躺着就行',
  '户外快走': '下楼走一圈，别戴耳机',
  '力量训练': '做一组就够，别按计划来',
  '晒太阳': '窗边坐着也算',
  '冷水洗脸 / 冲个澡': '水调到有点刺',
  '23:00 前上床': '关灯，手机放客厅',
  '和人聊 15 分钟（不谈工作）': '谁都可以，别聊正事',
  '断网 30 分钟': '开飞行模式，不是静音',
};

/// 「用过几次、几次说好一点」。比「平均恢复 +12%」可信，因为它不依赖你拍数。
class TreatStat {
  final int used;
  final int good;
  const TreatStat({this.used = 0, this.good = 0});

  /// 好用率。用过不到两次的不参与排序——试一次就排第一，那是运气不是结论。
  double get rate {
    if (used < 2) return 0.5;
    return (good + 0.5) / (used + 1);
  }

  bool get known => used > 0;
}

/// 先按档位过滤（见底只给短的），再按好用率排，最后按耗时。
List<Map> medicalRankTreats(
    List plans, int battery, Map<int, TreatStat> stats) {
  final list = plans
      .map((e) => Map<String, dynamic>.from(e as Map))
      .where((e) => (e['active'] as num?)?.toInt() != 0)
      .toList();
  List<Map> short(int maxMin) => list
      .where((e) => ((e['minutes'] as num?)?.toInt() ?? 99) <= maxMin)
      .toList();
  if (battery < 15 && short(10).isNotEmpty) return _byRate(short(10), stats);
  if (battery < 30 && short(20).isNotEmpty) return _byRate(short(20), stats);
  return _byRate(list, stats);
}

List<Map> _byRate(List<Map> list, Map<int, TreatStat> stats) {
  list.sort((a, b) {
    final ra = stats[(a['id'] as num?)?.toInt() ?? 0]?.rate ?? 0.5;
    final rb = stats[(b['id'] as num?)?.toInt() ?? 0]?.rate ?? 0.5;
    if ((ra - rb).abs() > 0.001) return rb.compareTo(ra);
    final ma = (a['minutes'] as num?)?.toInt() ?? 15;
    final mb = (b['minutes'] as num?)?.toInt() ?? 15;
    if (ma != mb) return ma.compareTo(mb);
    return ((a['sort_order'] as num?)?.toInt() ?? 0)
        .compareTo((b['sort_order'] as num?)?.toInt() ?? 0);
  });
  return list;
}

// ==================== 数据访问 ====================

class MedicalDb {
  static Future<String?> _getState(Database db, String key) async {
    try {
      final rows =
          await db.query('ui_states', where: 'state_key = ?', whereArgs: [key]);
      if (rows.isNotEmpty) return rows.first['state_val'] as String;
    } catch (_) {}
    return null;
  }

  static Future<void> _setState(Database db, String key, String val) async {
    try {
      await db.insert('ui_states', {'state_key': key, 'state_val': val},
          conflictAlgorithm: ConflictAlgorithm.replace);
    } catch (_) {}
  }

  static Future<void> ensureTables(Database db) async {
    await db.execute('CREATE TABLE IF NOT EXISTS medical_plans ('
        'id INTEGER PRIMARY KEY AUTOINCREMENT, '
        "kind TEXT NOT NULL, "
        "title TEXT NOT NULL, "
        "trigger TEXT DEFAULT '', "
        "steps TEXT DEFAULT '', "
        "note TEXT DEFAULT '', "
        'tier INTEGER DEFAULT 0, '
        'minutes INTEGER DEFAULT 0, '
        'gain INTEGER DEFAULT 0, '
        'sort_order INTEGER DEFAULT 0, '
        'active INTEGER DEFAULT 1, '
        'builtin INTEGER DEFAULT 0, '
        'created_at TEXT NOT NULL)');
    await db.execute('CREATE TABLE IF NOT EXISTS medical_grades ('
        'id INTEGER PRIMARY KEY AUTOINCREMENT, '
        'tier INTEGER NOT NULL, '
        "name TEXT NOT NULL, "
        'min_b INTEGER DEFAULT 0, '
        'max_b INTEGER DEFAULT 100, '
        "allow TEXT DEFAULT '', "
        "forbid TEXT DEFAULT '', "
        "note TEXT DEFAULT '', "
        'sort_order INTEGER DEFAULT 0)');
    await db.execute('CREATE TABLE IF NOT EXISTS medical_logs ('
        'id INTEGER PRIMARY KEY AUTOINCREMENT, '
        "date TEXT NOT NULL, "
        'battery INTEGER NOT NULL, '
        "note TEXT DEFAULT '', "
        'created_at TEXT NOT NULL)');
    await db.execute('CREATE TABLE IF NOT EXISTS medical_events ('
        'id INTEGER PRIMARY KEY AUTOINCREMENT, '
        "date TEXT NOT NULL, "
        "kind TEXT NOT NULL, "
        'plan_id INTEGER DEFAULT 0, '
        'before_b INTEGER DEFAULT 0, '
        'after_b INTEGER DEFAULT 0, '
        'result INTEGER DEFAULT 0, '
        "note TEXT DEFAULT '', "
        'created_at TEXT NOT NULL)');
    // 归因的对策：一条原因一行，空着也留着，方便以后补。
    await db.execute('CREATE TABLE IF NOT EXISTS medical_causes ('
        'cause TEXT PRIMARY KEY, '
        "note TEXT DEFAULT '', "
        'updated_at TEXT NOT NULL)');
    // 归因的选项。以前是写死的六条，现在自己加、自己改、自己删。
    await db.execute('CREATE TABLE IF NOT EXISTS medical_cause_presets ('
        'name TEXT PRIMARY KEY, '
        'sort_order INTEGER DEFAULT 0, '
        'created_at TEXT NOT NULL)');
    await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_med_logs_date ON medical_logs(date)');
    await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_med_events_date ON medical_events(date)');
    // v22：治疗只记「管不管用」（result 1 / -1），不再记恢复了几点。
    try {
      await db.execute(
          'ALTER TABLE medical_events ADD COLUMN result INTEGER DEFAULT 0');
    } catch (_) {}
    // v25：治疗搬进事件表之后，流水要能对上事件 id（plan_id 是旧账）。
    try {
      await db.execute(
          'ALTER TABLE medical_events ADD COLUMN routine_id INTEGER DEFAULT 0');
    } catch (_) {}
    await _cleanupPrevent(db);
    await seedBuiltins(db);
    await _seedCausePresets(db);
  }

  /// 六条默认选项只在第一次落库。
  ///
  /// 和内置预案一样打标记：人删掉的那条不该因为重启又长回来。
  static Future<void> _seedCausePresets(Database db) async {
    try {
      if (await _getState(db, 'medical_causes_seeded') == '1') return;
      final have = await db.query('medical_cause_presets');
      if (have.isEmpty) {
        final now = DateTime.now().toIso8601String();
        for (var i = 0; i < kMedicalCauses.length; i++) {
          await db.insert(
              'medical_cause_presets',
              {'name': kMedicalCauses[i], 'sort_order': i, 'created_at': now},
              conflictAlgorithm: ConflictAlgorithm.ignore);
        }
      }
      await _setState(db, 'medical_causes_seeded', '1');
    } catch (_) {}
  }

  /// 内置只种一次。`medical_seeded` 打过标记，删掉的不会因为重启又长回来。
  static Future<void> seedBuiltins(Database db) async {
    final seeded = await _getState(db, 'medical_seeded');
    if (seeded == '1') return;
    final now = DateTime.now().toIso8601String();
    for (var i = 0; i < kMedicalBuiltinPlans.length; i++) {
      final p = kMedicalBuiltinPlans[i];
      await db.insert('medical_plans', {
        'kind': p['kind'],
        'title': p['title'],
        'trigger': p['trigger'] ?? '',
        'steps': jsonEncode(p['steps'] ?? []),
        'note': '',
        'tier': p['tier'] ?? 0,
        'minutes': p['minutes'] ?? 0,
        'gain': p['gain'] ?? 0,
        'sort_order': i,
        'active': 1,
        'builtin': 1,
        'created_at': now,
      });
    }
    await _setState(db, 'medical_seeded', '1');
  }

  static Future<int> addLog(Database db, int battery,
      {String note = ''}) async {
    final now = DateTime.now();
    return db.insert('medical_logs', {
      'date': DateFormat('yyyy-MM-dd').format(now),
      'battery': battery.clamp(0, 100),
      'note': note,
      'created_at': now.toIso8601String(),
    });
  }

  static Future<int> addEvent(
    Database db, {
    required String kind,
    int planId = 0,
    int beforeB = 0,
    int afterB = 0,
    String note = '',
  }) async {
    final now = DateTime.now();
    return db.insert('medical_events', {
      'date': DateFormat('yyyy-MM-dd').format(now),
      'kind': kind,
      'plan_id': planId,
      'before_b': beforeB,
      'after_b': afterB,
      'note': note,
      'created_at': now.toIso8601String(),
    });
  }

  /// 今日概览：最近一次电量、最低值、各动作次数。
  static Future<Map<String, dynamic>> todayStats(Database db) async {
    final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final logs = await db.query('medical_logs',
        where: 'date = ?', whereArgs: [today], orderBy: 'id DESC');
    final events =
        await db.query('medical_events', where: 'date = ?', whereArgs: [today]);
    // 「今天记过没有」看 medical_logs；「现在几档」看统一表。
    // 两件事分开，才不会把「按时间猜的默认值」显示成「刚刚记的」。
    final now = logs.isEmpty ? null : (logs.first['battery'] as num?)?.toInt();
    final tier = await BatteryDb.current(db, DateTime.now());
    int? minB;
    for (final l in logs) {
      final b = (l['battery'] as num?)?.toInt() ?? 0;
      minB = minB == null ? b : math.min(minB, b);
    }
    final preventIds = <int>{};
    var emergency = 0, treat = 0;
    for (final e in events) {
      if (e['kind'] == 'prevent')
        preventIds.add((e['plan_id'] as num?)?.toInt() ?? 0);
      if (e['kind'] == 'emergency') emergency++;
      if (e['kind'] == 'treat') treat++;
    }
    return {
      'now': now,
      'tier': tier,
      'min': minB,
      'count': logs.length,
      'preventDone': preventIds,
      'emergency': emergency,
      'treat': treat,
      'lastNote': logs.isEmpty ? '' : '${logs.first['note'] ?? ''}',
    };
  }

  /// 归因排行：最近 [days] 天，哪几件事最常把你打穿。
  static Future<List<MedicalCause>> causes(Database db, {int days = 30}) async {
    final from = DateFormat('yyyy-MM-dd')
        .format(DateTime.now().subtract(Duration(days: days - 1)));
    final rows = await db.rawQuery(
        "SELECT note, COUNT(*) AS c, MAX(date) AS last FROM medical_events "
        "WHERE kind = 'cause' AND date >= ? AND TRIM(note) != '' "
        'GROUP BY note ORDER BY c DESC, last DESC',
        [from]);
    if (rows.isEmpty) return const [];
    final notes = <String, String>{};
    try {
      for (final r in await db.query('medical_causes')) {
        notes['${r['cause']}'] = '${r['note'] ?? ''}';
      }
    } catch (_) {}
    return rows
        .map((r) => MedicalCause(
              name: '${r['note']}',
              count: (r['c'] as num?)?.toInt() ?? 0,
              last: '${r['last']}',
              note: notes['${r['note']}'] ?? '',
            ))
        .toList();
  }

  /// 记一次归因。kind 用 'cause'，原因文本放 note，和急救事件共用一张表。
  static Future<void> recordCause(Database db, String cause,
      {int planId = 0, int beforeB = 0}) async {
    await addEvent(db,
        kind: 'cause', planId: planId, beforeB: beforeB, note: cause);
  }

  static Future<void> saveCauseNote(
      Database db, String cause, String note) async {
    await db.insert(
        'medical_causes',
        {
          'cause': cause,
          'note': note.trim(),
          'updated_at': DateTime.now().toIso8601String(),
        },
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// 归因选项。库还没建好（很老的库）时退回内置那六条，
  /// 至少「急救后问你一句」这件事不会忽然空掉。
  static Future<List<String>> causePresets(Database db) async {
    try {
      final rows = await db.query('medical_cause_presets',
          orderBy: 'sort_order ASC, name ASC');
      if (rows.isEmpty) return const [];
      return rows.map((r) => '${r['name']}').toList();
    } catch (_) {
      return const [...kMedicalCauses];
    }
  }

  static Future<bool> addCausePreset(Database db, String name) async {
    final t = name.trim();
    if (t.isEmpty) return false;
    final dup = await db
        .query('medical_cause_presets', where: 'name = ?', whereArgs: [t]);
    if (dup.isNotEmpty) return false;
    final rows = await db.rawQuery(
        'SELECT COALESCE(MAX(sort_order), -1) AS m FROM medical_cause_presets');
    final next = ((rows.first['m'] as num?)?.toInt() ?? -1) + 1;
    await db.insert('medical_cause_presets', {
      'name': t,
      'sort_order': next,
      'created_at': DateTime.now().toIso8601String(),
    });
    return true;
  }

  /// 改名要连历史一起改。
  ///
  /// 排行是按 `medical_events.note` 分组的：只改选项不改记录，同一种打穿方式
  /// 会在排行里裂成新旧两行，次数还都被砍掉一半。
  static Future<bool> renameCausePreset(
      Database db, String from, String to) async {
    final t = to.trim();
    if (t.isEmpty || t == from) return false;
    final rows = await db.query('medical_cause_presets',
        where: 'name = ?', whereArgs: [from]);
    if (rows.isEmpty) return false;
    final sort = (rows.first['sort_order'] as num?)?.toInt() ?? 0;
    final now = DateTime.now().toIso8601String();
    // 改成一个已经存在的名字 = 合并：排序先让位，再删掉旧行。
    await db.delete('medical_cause_presets', where: 'name = ?', whereArgs: [t]);
    await db.insert('medical_cause_presets',
        {'name': t, 'sort_order': sort, 'created_at': now});
    await db
        .delete('medical_cause_presets', where: 'name = ?', whereArgs: [from]);
    await db.update('medical_events', {'note': t},
        where: "kind = 'cause' AND note = ?", whereArgs: [from]);
    final note = await db
        .query('medical_causes', where: 'cause = ?', whereArgs: [from]);
    if (note.isNotEmpty) {
      await db.insert(
          'medical_causes',
          {
            'cause': t,
            'note': '${note.first['note'] ?? ''}',
            'updated_at': now,
          },
          conflictAlgorithm: ConflictAlgorithm.replace);
      await db.delete('medical_causes', where: 'cause = ?', whereArgs: [from]);
    }
    return true;
  }

  /// 删选项不是删记录。以前的打穿还发生过，排行里照旧算数，
  /// 只是急救之后不再把它端到面前。
  static Future<void> removeCausePreset(Database db, String name) async {
    await db.delete('medical_cause_presets', where: 'name = ?', whereArgs: [name]);
  }

  /// v22 一次性清理：预防页不再有「自己写的预案」。
  ///
  /// 用户自己加的原地删掉（他明确不要了）；内置三条只停用，
  /// 数据还在，以后想当模板随时能恢复。
  static Future<void> _cleanupPrevent(Database db) async {
    try {
      if (await _getState(db, 'medical_v22_cleanup') == '1') return;
      await db.delete('medical_plans',
          where: "kind = 'prevent' AND COALESCE(builtin, 0) = 0");
      await db.update('medical_plans', {'active': 0},
          where: "kind = 'prevent' AND builtin = 1");
      await _setState(db, 'medical_v22_cleanup', '1');
    } catch (_) {}
  }

  /// 每个恢复动作用过几次、几次说好一点。
  static Future<Map<int, TreatStat>> treatStats(Database db) async {
    final rows = await db.rawQuery("SELECT plan_id, COUNT(*) AS used, "
        'SUM(CASE WHEN result = 1 THEN 1 ELSE 0 END) AS good '
        "FROM medical_events WHERE kind = 'treat' GROUP BY plan_id");
    final out = <int, TreatStat>{};
    for (final r in rows) {
      out[(r['plan_id'] as num?)?.toInt() ?? 0] = TreatStat(
        used: (r['used'] as num?)?.toInt() ?? 0,
        good: (r['good'] as num?)?.toInt() ?? 0,
      );
    }
    return out;
  }

  /// 治疗搬进事件表之后，按事件 id 统计。
  /// 只统计 routine_id > 0 的新流水，旧 plan_id 的账还留在医疗流水里。
  static Future<Map<int, TreatStat>> treatStatsByRoutine(Database db) async {
    final rows = await db.rawQuery("SELECT routine_id, COUNT(*) AS used, "
        'SUM(CASE WHEN result = 1 THEN 1 ELSE 0 END) AS good '
        "FROM medical_events WHERE kind = 'treat' AND routine_id > 0 "
        'GROUP BY routine_id');
    final out = <int, TreatStat>{};
    for (final r in rows) {
      out[(r['routine_id'] as num?)?.toInt() ?? 0] = TreatStat(
        used: (r['used'] as num?)?.toInt() ?? 0,
        good: (r['good'] as num?)?.toInt() ?? 0,
      );
    }
    return out;
  }

  /// 记一次治疗：只记「管不管用」，不记恢复了几点。
  static Future<void> recordTreat(Database db, int planId,
      {required bool helped, int battery = 0}) async {
    final now = DateTime.now();
    await db.insert('medical_events', {
      'date': DateFormat('yyyy-MM-dd').format(now),
      'kind': 'treat',
      'plan_id': planId,
      'before_b': battery,
      'after_b': 0,
      'result': helped ? 1 : -1,
      'note': '',
      'created_at': now.toIso8601String(),
    });
  }

  /// 最近 7 天每天的最低电量，用于血条下面的小柱图。
  static Future<List<Map>> weeklyMin(Database db) async {
    final out = <Map>[];
    final today = DateTime.now();
    for (var i = 6; i >= 0; i--) {
      final d = today.subtract(Duration(days: i));
      final key = DateFormat('yyyy-MM-dd').format(d);
      final rows = await db.rawQuery(
          'SELECT MIN(battery) m FROM medical_logs WHERE date = ?', [key]);
      final m = rows.isEmpty ? null : rows.first['m'];
      out.add({'date': key, 'label': DateFormat('MM/dd').format(d), 'min': m});
    }
    return out;
  }

  static Future<void> refreshSignals(Database db) async {
    try {
      final st = await todayStats(db);
      final now = st['now'];
      final m = st['min'];
      await _setState(db, 'medical_battery_now', now == null ? '' : '$now');
      await _setState(db, 'medical_battery_min', m == null ? '' : '$m');
      await _setState(db, 'medical_emergency_today', '${st['emergency']}');
      await _setState(
          db, 'medical_prevent_today', '${(st['preventDone'] as Set).length}');
      await _setState(db, 'medical_treat_today', '${st['treat']}');
    } catch (_) {}
  }
}

// ==================== 页面 ====================

class MedicalPage extends StatefulWidget {
  final Database db;

  /// 深链：'emergency' / 'treat' / 'prevent'。事件里的「去急救」跳过来时用。
  final String? initialTab;

  /// 每次深链过来都要换页——用同一个 widget 的话 initState 不会再跑。
  final int intentTick;

  const MedicalPage({
    super.key,
    required this.db,
    this.initialTab,
    this.intentTick = 0,
  });
  @override
  State createState() => _MedicalPageState();
}

class _MedicalPageState extends State<MedicalPage> {
  int _tab = 0; // 0 治疗 1 急救 2 预防
  List<MedicalCause> _causes = const [];
  // 急救后那张单子上的选项，来自库，可以自己加、改名、删。
  List<String> _presets = const [...kMedicalCauses];
  List<RoutineDef> _treats = const []; // 排好序的候选，一次只给一个
  Map<int, RoutineVersion> _versions = const {};
  Map<int, TreatStat> _treatStats = const {};
  List _plans = [];
  Map<String, dynamic> _stats = {};
  bool _loading = true;

  /// 当前档位，用事件侧的语义：0 累 / 1 一般 / 2 清醒。
  /// 首页和医疗页现在读的是同一张表（battery.dart），
  /// 不会再出现「医疗页点了见底、首页还写着一般」。
  int get _tier => (_stats['tier'] as int?) ?? 1;

  /// 100 分制的代表值，只给那些还写着「< 15 就该急救」的旧逻辑用。
  int get _battery => batteryRep(_tier);

  @override
  void initState() {
    super.initState();
    _applyIntent();
    _load();
  }

  @override
  void didUpdateWidget(covariant MedicalPage old) {
    super.didUpdateWidget(old);
    if (old.intentTick != widget.intentTick) _applyIntent();
  }

  void _applyIntent() {
    switch (widget.initialTab) {
      case 'emergency':
        _tab = 1;
        break;
      case 'treat':
        _tab = 0;
        break;
      case 'prevent':
        _tab = 2;
        break;
    }
  }

  Future _load() async {
    try {
      final db = widget.db;
      await MedicalDb.seedBuiltins(db);
      // 内置治疗刚种进 medical_plans 时这里还没有对应事件，补一次搬迁。
      // 幂等：搬过的打了 to_event = 1，不会重复。
      try {
        await RoutineDb.migrateMedicalTreats(db);
      } catch (_) {}
      final plans = await db.query('medical_plans',
          where: 'active = 1', orderBy: 'sort_order ASC, id ASC');
      final stats = await MedicalDb.todayStats(db);
      final events = await RoutineDb.load(db);
      final versions = await RoutineDb.loadVersions(db, events);
      List<MedicalCause> causes = const [];
      Map<int, TreatStat> tstats = const {};
      var presets = const [...kMedicalCauses];
      try {
        causes = await MedicalDb.causes(db);
        tstats = await MedicalDb.treatStatsByRoutine(db);
        presets = await MedicalDb.causePresets(db);
      } catch (_) {}
      // 治疗也是事件：来源是医疗、开着、没被删掉的那些。
      final treats = medicalRankTreatEvents(
          events.where((e) => e.domain == kDomMedical && e.enabled).toList(),
          tstats);
      await MedicalDb.refreshSignals(db);
      if (!mounted) return;
      setState(() {
        _plans = plans;
        _stats = stats;
        _causes = causes;
        _presets = presets;
        _treatStats = tstats;
        _versions = versions;
        _treats = treats;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  List _byKind(String kind) => _plans.where((e) => e['kind'] == kind).toList();

  // ---------- 急救 ----------

  Future _openEmergency(Map plan) async {
    final steps = medicalParseSteps(plan['steps'] as String?);
    if (steps.isEmpty) {
      _toast('这条预案还没有步骤，先编辑补上');
      return;
    }
    await MedicalDb.addEvent(widget.db,
        kind: 'emergency',
        planId: plan['id'] as int? ?? 0,
        beforeB: _battery,
        note: '${plan['title']}');
    final done = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => MedicalEmergencyPage(
        title: '${plan['title']}',
        steps: steps,
        battery: _battery,
      ),
    ));
    await _load();
    // 只有走完了才问。中途退出的人没资格被追问，那种时候多一步都是负担。
    if (done == true) await _askCause(plan['id'] as int? ?? 0);
  }

  // ---------- 归因 ----------

  /// 急救之后一句：这次是被什么打穿的。
  ///
  /// 放在缓过来的那一刻问，是因为那是唯一还记得清楚的时刻；
  /// 放到「预防」页去填表，答案永远等不到。
  Future<void> _askCause(int planId) async {
    if (!mounted) return;
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
        ),
        padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
        child: MedicalCauseSheet(
          battery: _battery,
          presets: _presets,
          onPick: (c) => Navigator.pop(ctx, c),
        ),
      ),
    );
    final cause = (picked ?? '').trim();
    if (cause.isEmpty) return;
    await MedicalDb.recordCause(widget.db, cause,
        planId: planId, beforeB: _battery);
    await _load();
    if (!mounted) return;
    // 见底的时候，预防还轮不到——先补一点。这是治疗唯一的入口，不需要你记得它。
    if (medicalTierIndex(_battery) == 2 && _treats.isNotEmpty) {
      _toast('记下了：$cause', action: '去躺一会儿', onAction: _startTreatFromTop);
    } else {
      _toast('记下了：$cause');
    }
  }

  Future<void> _editCauseNote(MedicalCause c) async {
    final note = await showDialog<String>(
      context: context,
      builder: (_) => _TextPromptDialog(
        title: c.name,
        action: '存下来',
        initial: c.note,
        hint: '下次它一出现，我先……',
        maxLines: 3,
      ),
    );
    if (note == null) return;
    await MedicalDb.saveCauseNote(widget.db, c.name, note);
    await _load();
  }


  Future _editPlan({String kind = 'prevent', Map? plan}) async {
    final titleCtrl = TextEditingController(text: '${plan?['title'] ?? ''}');
    final triggerCtrl =
        TextEditingController(text: '${plan?['trigger'] ?? ''}');
    final stepsCtrl = TextEditingController(
        text: medicalParseSteps(plan?['steps'] as String?).join('\n'));
    var minutes = (plan?['minutes'] as num?)?.toInt() ?? 15;
    var gain = (plan?['gain'] as num?)?.toInt() ?? 15;
    var tier = (plan?['tier'] as num?)?.toInt() ?? 0;
    final isTreat = kind == 'treat';

    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => Container(
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
          ),
          padding: EdgeInsets.fromLTRB(
              16, 14, 16, 16 + MediaQuery.of(ctx).viewInsets.bottom),
          child: SingleChildScrollView(
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(plan == null ? '新增预案' : '编辑预案',
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 10),
                  TextField(
                    controller: titleCtrl,
                    autofocus: true,
                    style: const TextStyle(fontSize: 13),
                    decoration: const InputDecoration(
                        labelText: '名字（动词开头）',
                        isDense: true,
                        border: OutlineInputBorder()),
                  ),
                  if (!isTreat) ...[
                    const SizedBox(height: 10),
                    TextField(
                      controller: triggerCtrl,
                      minLines: 1,
                      maxLines: 3,
                      style: const TextStyle(fontSize: 12.5),
                      decoration: const InputDecoration(
                          labelText: '触发信号：怎么知道它要来了',
                          isDense: true,
                          border: OutlineInputBorder()),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: stepsCtrl,
                      minLines: 3,
                      maxLines: 8,
                      style: const TextStyle(fontSize: 12.5, height: 1.5),
                      decoration: const InputDecoration(
                          labelText: '步骤（一行一条）',
                          hintText: '离开屏幕 5 分钟\n喝水\n把下一件事降级',
                          isDense: true,
                          border: OutlineInputBorder()),
                    ),
                  ],
                  if (isTreat) ...[
                    const SizedBox(height: 10),
                    Row(children: [
                      Expanded(
                        child: Text('耗时 $minutes 分钟',
                            style: const TextStyle(
                                fontSize: 12.5, color: kMedSub)),
                      ),
                      Expanded(
                        child: Slider(
                          value: minutes.toDouble(),
                          min: 5,
                          max: 60,
                          divisions: 11,
                          activeColor: kMedAccent,
                          label: '$minutes',
                          onChanged: (v) => setD(() => minutes = v.round()),
                        ),
                      ),
                    ]),
                    Row(children: [
                      Expanded(
                        child: Text('预计恢复 +$gain%',
                            style: const TextStyle(
                                fontSize: 12.5, color: kMedSub)),
                      ),
                      Expanded(
                        child: Slider(
                          value: gain.toDouble(),
                          min: 5,
                          max: 40,
                          divisions: 7,
                          activeColor: kMedAccent,
                          label: '$gain',
                          onChanged: (v) => setD(() => gain = v.round()),
                        ),
                      ),
                    ]),
                  ],
                  if (kind == 'emergency') ...[
                    const SizedBox(height: 6),
                    Row(children: [
                      const Text('生效档位',
                          style: TextStyle(fontSize: 12, color: kMedSub)),
                      const SizedBox(width: 10),
                      DropdownButton<int>(
                        value: tier,
                        isDense: true,
                        underline: const SizedBox(),
                        items: const [
                          DropdownMenuItem(
                              value: 0,
                              child:
                                  Text('任何电量', style: TextStyle(fontSize: 12))),
                          DropdownMenuItem(
                              value: 4,
                              child: Text('仅 <15%',
                                  style: TextStyle(fontSize: 12))),
                        ],
                        onChanged: (v) => setD(() => tier = v ?? 0),
                      ),
                    ]),
                  ],
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                          backgroundColor: kMedAccent,
                          padding: const EdgeInsets.symmetric(vertical: 12)),
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('保存',
                          style: TextStyle(
                              fontSize: 13.5, fontWeight: FontWeight.w700)),
                    ),
                  ),
                ]),
          ),
        ),
      ),
    );
    if (ok != true) return;
    if (titleCtrl.text.trim().isEmpty) {
      _toast('名字不能为空');
      return;
    }
    final data = {
      'kind': kind,
      'title': titleCtrl.text.trim(),
      'trigger': triggerCtrl.text.trim(),
      'steps': jsonEncode(medicalSplitLines(stepsCtrl.text)),
      'tier': tier,
      'minutes': minutes,
      'gain': gain,
      'active': 1,
      'builtin': plan?['builtin'] ?? 0,
    };
    if (plan == null) {
      data['sort_order'] = 200 + _plans.length;
      data['created_at'] = DateTime.now().toIso8601String();
      await widget.db.insert('medical_plans', data);
    } else {
      await widget.db.update('medical_plans', data,
          where: 'id = ?', whereArgs: [plan['id']]);
    }
    _load();
  }

  Future _deletePlan(Map plan) async {
    final ok = await _confirm('删除这条预案？', '「${plan['title']}」会被移除，历史记录保留。');
    if (!ok) return;
    // 不再区分内置：没有「恢复」这条路了，留一行看不见的停用记录只是垃圾。
    await widget.db
        .delete('medical_plans', where: 'id = ?', whereArgs: [plan['id']]);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF7F8FA),
      appBar: AppBar(
        toolbarHeight: 50,
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.white,
        titleSpacing: 16,
        title: Row(children: [
          const Text('🩺 医疗',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
        ]),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(children: [
              _tabBar(),
              Expanded(child: _body()),
            ]),
      // 治疗页不给浮动按钮：那一页一次只推一个动作，不需要再加东西。
      floatingActionButton: _tab == 0
          ? null
          : FloatingActionButton.extended(
              backgroundColor: kMedAccent,
              onPressed: () {
                if (_tab == 1) {
                  _editPlan(kind: 'emergency');
                } else {
                  _askCause(0);
                }
              },
              icon: Icon(
                  _tab == 1 ? Icons.add : Icons.add_comment_outlined,
                  size: 18),
              label: Text(_tab == 1 ? '新建条目' : '补记一次',
                  style: const TextStyle(fontSize: 12.5)),
            ),
    );
  }

  // 电量不在这儿设了。
  //
  // 之前这一页有一张「够用 / 吃紧 / 见底」的卡，和首页那三个 chip 写同一张表，
  // 于是同一个问题有两个地方回答。现在只在「现在」页答一次，这一页只读：
  // 治疗按档位挑时长、急救按 15% 判危重，都不再让人在这儿再选一遍。

  Widget _tabBar() {
    const labels = ['治疗', '急救', '预防'];
    const icons = [
      Icons.healing_outlined,
      Icons.emergency_outlined,
      Icons.shield_outlined
    ];
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      child: Row(
          children: List.generate(labels.length, (i) {
        final on = _tab == i;
        final isEm = i == 1;
        // 治疗用薄荷，急救用红，预防还是医疗那支暗红。
        final activeColor = isEm
            ? const Color(0xFFDC2626)
            : (i == 0 ? kTreatAccent : kMedAccent);
        return Expanded(
          child: GestureDetector(
            onTap: () => setState(() => _tab = i),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              margin: EdgeInsets.only(right: i == 2 ? 0 : 6),
              padding: const EdgeInsets.symmetric(vertical: 9),
              decoration: BoxDecoration(
                color: on ? activeColor : const Color(0xFFF1F5F9),
                borderRadius: BorderRadius.circular(9),
              ),
              child:
                  Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(icons[i], size: 15, color: on ? Colors.white : kMedSub),
                const SizedBox(width: 3),
                Text(labels[i],
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: on ? Colors.white : kMedSub)),
              ]),
            ),
          ),
        );
      })),
    );
  }

  Widget _body() {
    switch (_tab) {
      case 0:
        return _treatBody();
      case 1:
        return _emergencyBody();
      default:
        return _preventBody();
    }
  }


  // ---------- 预防 ----------

  // 这一页不再以「你写了什么」为主，而以「数据说你这几件事最伤人」为主。
  // 预防的真实难点是「想不起来」，所以让它自己浮上来，而不是等人来翻。
  Widget _preventBody() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 110),
      children: [
        _tipCard(
          Icons.shield_outlined,
          '预防不是提前想，是知道上次是被什么打穿的',
          '每次走完急救会问你一句「这次是被什么打穿的」。攒几次，这里就有排行——'
              '排在前面的那件事，才是真正该拆的。点一行，写一句下次怎么做。',
        ),
        const SizedBox(height: 12),
        if (_causes.isEmpty)
          _causeEmpty()
        else ...[
          Row(children: [
            const Text('最近 30 天，把电量打穿的是',
                style: TextStyle(
                    fontSize: 11,
                    letterSpacing: 0.4,
                    fontWeight: FontWeight.w700,
                    color: kMedSub)),
            const Spacer(),
            Text('${_causes.length} 类',
                style: const TextStyle(fontSize: 10, color: Color(0xFF94A3B8))),
          ]),
          const SizedBox(height: 7),
          for (var i = 0; i < _causes.length; i++) _causeRow(_causes[i], i + 1),
        ],
        const SizedBox(height: 10),
        _presetEntry(),
      ],
    );
  }

  /// 「预设原因」那颗入口。
  ///
  /// 排行是数据，选项是配置。两者都长在这一页，但先给数据让位——
  /// 排在下面一行，用完就滑走。
  Widget _presetEntry() {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: _openPresets,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: kMedLine),
        ),
        child: Row(children: [
          const Icon(Icons.tune, size: 16, color: kMedSub),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('预设原因',
                      style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: kMedInk)),
                  const SizedBox(height: 2),
                  Text(
                    _presets.isEmpty
                        ? '一条都没有了，急救后会直接让你写一句'
                        : '${_presets.length} 条 · 急救后从这几条里选，可以自己改',
                    style: const TextStyle(fontSize: 10.5, color: kMedSub),
                  ),
                ]),
          ),
          const Icon(Icons.chevron_right, size: 18, color: Color(0xFFCBD5E1)),
        ]),
      ),
    );
  }

  Future<void> _openPresets() async {
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => CausePresetPage(db: widget.db),
    ));
    await _load();
  }

  Widget _causeEmpty() {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 16, 14, 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: kMedLine),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('还没有归因',
            style: TextStyle(
                fontSize: 13, fontWeight: FontWeight.w700, color: kMedInk)),
        const SizedBox(height: 5),
        const Text(
            '下一次走完急救，会问你一句「这次是被什么打穿的」。\n'
            '问过三次，这里就会出现排行——不用你事先写任何东西。',
            style: TextStyle(fontSize: 11, height: 1.6, color: kMedSub)),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: () => _askCause(0),
          style: OutlinedButton.styleFrom(
            foregroundColor: kMedAccent,
            side: BorderSide(color: kMedAccent.withOpacity(0.4)),
            minimumSize: const Size(0, 34),
            padding: const EdgeInsets.symmetric(horizontal: 12),
          ),
          icon: const Icon(Icons.add, size: 15),
          label: const Text('现在补记一次', style: TextStyle(fontSize: 12)),
        ),
      ]),
    );
  }

  Widget _causeRow(MedicalCause c, int rank) {
    final top = rank == 1;
    final last =
        c.last.length >= 10 ? c.last.substring(5).replaceAll('-', '/') : c.last;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: top ? const Color(0xFFFCA5A5) : kMedLine),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _editCauseNote(c),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 11, 12, 11),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              width: 22,
              height: 22,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: top ? kMedAccent : const Color(0xFFF1F5F9),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text('$rank',
                  style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                      color: top ? Colors.white : kMedSub)),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Expanded(
                        child: Text(c.name,
                            style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: kMedInk)),
                      ),
                      Text('${c.count} 次',
                          style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: top ? kMedAccent : kMedSub)),
                    ]),
                    const SizedBox(height: 3),
                    Text(
                      c.hasNote ? c.note : '点一下，写下次怎么拆',
                      style: TextStyle(
                          fontSize: 11,
                          height: 1.5,
                          color: c.hasNote ? kMedInk : const Color(0xFF94A3B8)),
                    ),
                    const SizedBox(height: 2),
                    Text('最近 $last',
                        style: const TextStyle(
                            fontSize: 9.5, color: Color(0xFF94A3B8))),
                  ]),
            ),
          ]),
        ),
      ),
    );
  }

  // ---------- 急救 ----------

  Widget _emergencyBody() {
    final list = _byKind('emergency');
    final sorted = List<Map<String, dynamic>>.from(
        list.map((e) => Map<String, dynamic>.from(e as Map)));
    sorted.sort((a, b) {
      final ta = (a['tier'] as num?)?.toInt() ?? 0;
      final tb = (b['tier'] as num?)?.toInt() ?? 0;
      if (ta == tb) return 0;
      if (ta == 0) return 1;
      if (tb == 0) return -1;
      return tb - ta;
    });
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 90),
      children: [
        _tipCard(
          Icons.emergency_outlined,
          '已经崩了就别分析，按顺序做完这几步',
          '急救模式会一步一步放大显示，一次只让你看一条，不用做选择。'
              '血条 <15% 时红色那条会排在最前。',
        ),
        const SizedBox(height: 10),
        if (sorted.isEmpty) _emptyCard('还没有急救预案', '点右下角「新建条目」加一条'),
        for (final p in sorted) _emergencyCard(p),
      ],
    );
  }

  Widget _emergencyCard(Map<String, dynamic> plan) {
    final steps = medicalParseSteps(plan['steps'] as String?);
    final tier = (plan['tier'] as num?)?.toInt() ?? 0;
    final critical = tier == 4;
    final active = !critical || _battery < 15;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
            color:
                critical && _battery < 15 ? const Color(0xFFFCA5A5) : kMedLine),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(13, 11, 8, 4),
          child: Row(children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: critical
                    ? const Color(0xFFDC2626).withOpacity(0.1)
                    : const Color(0xFFF1F5F9),
                borderRadius: BorderRadius.circular(5),
              ),
              child: Text(critical ? '血条 <15%' : '任何时候',
                  style: TextStyle(
                      fontSize: 9.5,
                      fontWeight: FontWeight.w700,
                      color: critical ? const Color(0xFFDC2626) : kMedSub)),
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Text('${plan['title']}',
                  style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: kMedInk)),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.more_horiz, size: 18, color: kMedSub),
              onPressed: () => _planMenu(plan, 'emergency'),
            ),
          ]),
        ),
        if ('${plan['trigger'] ?? ''}'.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(13, 0, 13, 6),
            child: Text('触发：${plan['trigger']}',
                style:
                    const TextStyle(fontSize: 11, height: 1.5, color: kMedSub)),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(13, 0, 13, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < steps.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 3),
                  child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${i + 1}.',
                            style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFF94A3B8))),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Text(steps[i],
                              style: const TextStyle(
                                  fontSize: 12, height: 1.5, color: kMedInk)),
                        ),
                      ]),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(13, 2, 13, 11),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor:
                    critical ? const Color(0xFFDC2626) : kMedAccent,
                padding: const EdgeInsets.symmetric(vertical: 9),
                minimumSize: const Size(0, 36),
              ),
              onPressed: active ? () => _openEmergency(plan) : null,
              icon: const Icon(Icons.play_arrow_rounded, size: 18),
              label: Text(
                active ? '现在启动（${steps.length} 步）' : '血条 ≥15% 时不需要它',
                style:
                    const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ),
      ]),
    );
  }

  // ---------- 治疗：一串事件，点哪条做哪条 ----------
  //
  // 以前是「一张大推荐卡 + 一串小行」：同一种东西画成两种，看着有主次，
  // 其实只是把「先做这一件」又说了一遍。现在和文化事件列表一模一样——
  // 一行一条，第一行标「推荐」，右边留一个「开始」。

  Widget _treatBody() {
    final done = (_stats['treat'] as int?) ?? 0;
    return Container(
      color: kTreatBg,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 110),
        children: [
          Row(children: [
            const Text('今天',
                style: TextStyle(
                    fontSize: 10.5,
                    letterSpacing: 0.6,
                    fontWeight: FontWeight.w700,
                    color: kTreatSub)),
            const SizedBox(width: 6),
            Text('治疗 $done 次',
                style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: kTreatInk)),
            const Spacer(),
            if (_treats.isNotEmpty)
              Text('${_treats.length} 个可做',
                  style: const TextStyle(fontSize: 10.5, color: kTreatSub)),
          ]),
          const SizedBox(height: 12),
          if (_treats.isEmpty)
            Container(
              padding: const EdgeInsets.fromLTRB(16, 22, 16, 22),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: kTreatLine),
              ),
              child: const Column(children: [
                Text('还没有恢复动作',
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: kTreatInk)),
                SizedBox(height: 6),
                Text('新建一条，写一句怎么做就行。',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 11.5, color: kTreatSub)),
              ]),
            )
          else
            for (var i = 0; i < _treats.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 9),
                child: EventTile(
                  routine: _treats[i],
                  lines: _treatLines(_treats[i], withHint: i == 0),
                  accent: kTreatAccent,
                  ink: kTreatInk,
                  sub: kTreatSub,
                  card: Colors.white,
                  line: kTreatLine,
                  badge: i == 0 ? '推荐' : null,
                  // 和文化事件一样：点一行进去改；删除在编辑页底下。
                  // 行上只留这一页自己的动作——「开始」，不再挂第二个菜单。
                  onTap: () => _openTreatEdit(_treats[i]),
                  trailing: _startPill(_treats[i]),
                ),
              ),
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _newTreat,
              icon: const Icon(Icons.add, size: 17),
              label: const Text('新建治疗事件',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
              style: OutlinedButton.styleFrom(
                foregroundColor: kTreatAccent,
                side: const BorderSide(color: kTreatLine),
                padding: const EdgeInsets.symmetric(vertical: 12),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(11)),
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<String> _treatLines(RoutineDef e, {bool withHint = false}) {
    final st = _treatStats[e.id];
    final minutes = e.minutes > 0 ? e.minutes : 10;
    // 没设时段的事件，windowLabel 会写成 00:00–00:00。那不是在说「随时」，
    // 是在暴露一个默认值，干脆不显示。
    final hasWindow = e.windowStart != 0 || e.windowEnd != 0;
    final hint = withHint ? (kTreatHints[e.name] ?? '') : '';
    return [
      '$minutes 分钟',
      if (hasWindow) e.windowLabel,
      if (hint.isNotEmpty) hint,
      if (st != null && st.known) '用过 ${st.used} 次 · ${st.good} 次说好一点',
    ];
  }

  /// 行尾那颗「开始」。点行的任何地方都行，这颗只是把话说明白。
  Widget _startPill(RoutineDef e) {
    return GestureDetector(
      onTap: () => _startTreat(e),
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 7, 11, 7),
        decoration: BoxDecoration(
          color: kTreatAccent.withOpacity(0.12),
          borderRadius: BorderRadius.circular(20),
        ),
        child: const Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.play_arrow_rounded, size: 15, color: kTreatAccent),
          SizedBox(width: 1),
          Text('开始',
              style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: kTreatAccent)),
        ]),
      ),
    );
  }

  Future<void> _newTreat() async {
    final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => RoutineEditPage(
        db: widget.db,
        initialDomain: kDomMedical,
      ),
    ));
    if (ok == true) await _load();
  }

  /// 点一行 = 进编辑页，和文化事件同一条路。
  /// 删掉、停用、改步骤都在那一页里，行上不再摆第二套菜单。
  Future<void> _openTreatEdit(RoutineDef p) async {
    final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => RoutineEditPage(
        db: widget.db,
        routine: p,
        initialSteps: _versions[p.id]?.steps ?? const [],
      ),
    ));
    if (ok == true) await _load();
  }

  /// 给 toast 用的：直接开排在最前的那一个。
  void _startTreatFromTop() {
    if (_treats.isEmpty) return;
    _startTreat(_treats.first);
  }

  /// 治疗也是事件：点开始走的是事件执行页（步骤、计时、工具包都跟着走），
  /// 不是原来那个「一个倒计时」的简化版。做完才问一句管不管用。
  Future<void> _startTreat(RoutineDef p) async {
    // 守卫：今天已有未结束 run 时先处理/结束它，不允许两条未结束 run。
    final allowed = await guardUnfinishedBeforeStart(context, widget.db, p);
    if (!allowed || !mounted) return;
    final v = _versions[p.id] ??
        RoutineVersion(routineId: p.id, version: 1, steps: const []);
    final done = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => RoutineRunPage(
        db: widget.db,
        routine: p,
        version: v,
        tier: _tier,
      ),
    ));
    if (done != true) return;
    final helped = await _askHelped();
    await RoutineDb.recordMedicalDone(widget.db, p,
        helped: helped, battery: _battery);
    await _load();
    if (!mounted) return;
    _toast(
        helped == 1 ? '记下了：这个管用' : (helped == -1 ? '记下了：这次没用' : '记下了，已进医疗流水'));
  }

  /// 只问一句。返回 1 好一点 / -1 没感觉 / 0 不评。
  Future<int> _askHelped() async {
    final r = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => Container(
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
        ),
        child: SafeArea(
          top: false,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 14, 16, 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('好一点了吗？',
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: kMedInk)),
              ),
            ),
            ListTile(
              dense: true,
              leading: const Icon(Icons.sentiment_satisfied_alt,
                  size: 20, color: Color(0xFF15803D)),
              title: const Text('好一点了', style: TextStyle(fontSize: 13)),
              onTap: () => Navigator.pop(context, 1),
            ),
            ListTile(
              dense: true,
              leading:
                  const Icon(Icons.sentiment_neutral, size: 20, color: kMedSub),
              title: const Text('没感觉', style: TextStyle(fontSize: 13)),
              onTap: () => Navigator.pop(context, -1),
            ),
            const SizedBox(height: 6),
          ]),
        ),
      ),
    );
    return r ?? 0;
  }

  Widget _tipCard(IconData icon, String title, String body) {
    return Container(
      padding: const EdgeInsets.fromLTRB(13, 11, 13, 11),
      decoration: BoxDecoration(
        color: kMedSoft,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: const Color(0xFFFEE2E2)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(icon, size: 15, color: kMedAccent),
          const SizedBox(width: 6),
          Expanded(
            child: Text(title,
                style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF7F1D1D))),
          ),
        ]),
        const SizedBox(height: 5),
        Text(body,
            style: const TextStyle(
                fontSize: 11, height: 1.6, color: Color(0xFF9F1239))),
      ]),
    );
  }

  Widget _emptyCard(String title, String action) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 26, horizontal: 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: kMedLine),
      ),
      child: Column(children: [
        const Icon(Icons.medical_information_outlined,
            size: 34, color: Color(0xFFCBD5E1)),
        const SizedBox(height: 8),
        Text(title,
            style: const TextStyle(
                fontSize: 12.5, fontWeight: FontWeight.w600, color: kMedSub)),
        const SizedBox(height: 4),
        Text(action,
            style: const TextStyle(fontSize: 10.5, color: Color(0xFF94A3B8))),
      ]),
    );
  }

  Future _planMenu(Map plan, String kind) async {
    final act = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => Container(
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
        ),
        child: SafeArea(
          top: false,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
              child: Text('${plan['title']}',
                  maxLines: 2,
                  style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: kMedSub)),
            ),
            ListTile(
              dense: true,
              leading: const Icon(Icons.edit_outlined, size: 19),
              title: const Text('编辑', style: TextStyle(fontSize: 13)),
              onTap: () => Navigator.pop(context, 'edit'),
            ),
            ListTile(
              dense: true,
              leading: const Icon(Icons.delete_outline,
                  size: 19, color: Color(0xFFDC2626)),
              title: const Text('删除',
                  style: TextStyle(fontSize: 13, color: Color(0xFFDC2626))),
              onTap: () => Navigator.pop(context, 'delete'),
            ),
            const SizedBox(height: 8),
          ]),
        ),
      ),
    );
    if (act == 'edit') _editPlan(kind: kind, plan: plan);
    if (act == 'delete') _deletePlan(plan);
  }

  Future<bool> _confirm(String title, String body) async {
    final r = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title, style: const TextStyle(fontSize: 16)),
        content: Text(body, style: const TextStyle(fontSize: 13, height: 1.6)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFDC2626)),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    return r == true;
  }

  void _toast(String msg, {String? action, VoidCallback? onAction}) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg, style: const TextStyle(fontSize: 12.5)),
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 3),
      action: action == null
          ? null
          : SnackBarAction(
              label: action,
              textColor: Colors.white,
              onPressed: onAction ?? () {},
            ),
    ));
  }

}

// ==================== 治疗计时（全屏） ====================

/// 一次只做一件事：盯着一个倒计时，到点回答一句「有没有好一点」。
/// 和急救页同一套做法——把决策降到 0，只留「继续」和「停」。
class MedicalTreatTimerPage extends StatefulWidget {
  final String title;
  final int minutes;
  final int battery;
  const MedicalTreatTimerPage({
    super.key,
    required this.title,
    required this.minutes,
    required this.battery,
  });
  @override
  State<MedicalTreatTimerPage> createState() => _MedicalTreatTimerPageState();
}

class _MedicalTreatTimerPageState extends State<MedicalTreatTimerPage> {
  Timer? _timer;
  late int _left;
  bool _asking = false;

  @override
  void initState() {
    super.initState();
    _left = widget.minutes * 60;
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return;
      if (_left <= 1) {
        t.cancel();
        setState(() {
          _left = 0;
          _asking = true;
        });
      } else {
        setState(() => _left--);
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _finish() {
    _timer?.cancel();
    setState(() => _asking = true);
  }

  String get _clock {
    final m = (_left ~/ 60).toString().padLeft(2, '0');
    final s = (_left % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 14, 22, 20),
          child: Column(children: [
            Row(children: [
              Expanded(
                child: Text(widget.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 13,
                        color: Colors.white70,
                        fontWeight: FontWeight.w600)),
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed: () => Navigator.pop(context),
                style: TextButton.styleFrom(foregroundColor: Colors.white38),
                child: const Text('不计了', style: TextStyle(fontSize: 12)),
              ),
            ]),
            Expanded(child: _asking ? _ask() : _running()),
          ]),
        ),
      ),
    );
  }

  Widget _running() {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(_clock,
            style: const TextStyle(
                fontSize: 66,
                fontWeight: FontWeight.w200,
                letterSpacing: 2,
                color: Colors.white,
                height: 1)),
        const SizedBox(height: 10),
        const Text('还剩', style: TextStyle(fontSize: 12, color: Colors.white38)),
        const SizedBox(height: 6),
        const Text('不用做别的，也不用看手机',
            style: TextStyle(fontSize: 11.5, color: Colors.white24)),
        const SizedBox(height: 36),
        OutlinedButton(
          onPressed: _finish,
          style: OutlinedButton.styleFrom(
            foregroundColor: Colors.white70,
            side: const BorderSide(color: Colors.white24),
            padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 12),
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
          ),
          child: const Text('提前结束', style: TextStyle(fontSize: 12.5)),
        ),
      ],
    );
  }

  Widget _ask() {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const Text('缓过来一点了吗？',
            style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w700,
                color: Colors.white)),
        const SizedBox(height: 8),
        const Text('不用打分，就一句',
            style: TextStyle(fontSize: 11.5, color: Colors.white38)),
        const SizedBox(height: 26),
        SizedBox(
          width: double.infinity,
          child: FilledButton(
            onPressed: () => Navigator.pop(context, 1),
            style: FilledButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: const Color(0xFF0F172A),
              padding: const EdgeInsets.symmetric(vertical: 15),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
            child: const Text('好一点',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
          ),
        ),
        const SizedBox(height: 9),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton(
            onPressed: () => Navigator.pop(context, -1),
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.white70,
              side: const BorderSide(color: Colors.white24),
              padding: const EdgeInsets.symmetric(vertical: 15),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
            child: const Text('没什么用', style: TextStyle(fontSize: 13)),
          ),
        ),
        const SizedBox(height: 6),
        TextButton(
          onPressed: () => Navigator.pop(context),
          style: TextButton.styleFrom(foregroundColor: Colors.white30),
          child: const Text('不记了', style: TextStyle(fontSize: 11.5)),
        ),
      ],
    );
  }
}

// ==================== 归因弹层 ====================

/// 急救之后的那一问。一个格子点下去就结束，不做二次确认——
/// 这个时刻的注意力撑不住第二屏。
/// 一句文本的输入框。
///
/// 单独做成 StatefulWidget，是为了让 controller 跟着路由一起销毁：
/// 在 `showDialog` 返回后立刻 dispose，退场动画还在用它，会报
/// 「A TextEditingController was used after being disposed」。
class _TextPromptDialog extends StatefulWidget {
  final String title;
  final String action;
  final String initial;
  final String hint;
  final String? helper;
  final int maxLines;
  final int? maxLength;
  const _TextPromptDialog({
    required this.title,
    required this.action,
    this.initial = '',
    this.hint = '',
    this.helper,
    this.maxLines = 1,
    this.maxLength,
  });
  @override
  State<_TextPromptDialog> createState() => _TextPromptDialogState();
}

class _TextPromptDialogState extends State<_TextPromptDialog> {
  late final TextEditingController _ctrl =
      TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _done() => Navigator.pop(context, _ctrl.text.trim());

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title, style: const TextStyle(fontSize: 15)),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        maxLines: widget.maxLines,
        maxLength: widget.maxLength,
        style: const TextStyle(fontSize: 13),
        decoration: InputDecoration(
          hintText: widget.hint,
          helperText: widget.helper,
          isDense: true,
          counterText: widget.maxLength == null ? null : '',
          border: const OutlineInputBorder(),
        ),
        onSubmitted: (_) => _done(),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消', style: TextStyle(fontSize: 13))),
        FilledButton(
            onPressed: _done,
            style: FilledButton.styleFrom(backgroundColor: kMedAccent),
            child: Text(widget.action, style: const TextStyle(fontSize: 13))),
      ],
    );
  }
}

/// 归因选项的编辑页。
///
/// 急救走完之后那张「这次是被什么打穿的」，选项就是从这儿来的。
/// 三件事：加一条、改个名字、删掉。删掉只影响「以后还问不问它」，
/// 已经发生过的记录不动——那是事实，不是配置。
class CausePresetPage extends StatefulWidget {
  final Database db;
  const CausePresetPage({super.key, required this.db});
  @override
  State<CausePresetPage> createState() => _CausePresetPageState();
}

class _CausePresetPageState extends State<CausePresetPage> {
  List<String> _list = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final list = await MedicalDb.causePresets(widget.db);
    if (!mounted) return;
    setState(() {
      _list = list;
      _loading = false;
    });
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(text), duration: const Duration(seconds: 2)));
  }

  /// [from] 为空 = 加一条，否则是给这一条改名。
  Future<void> _edit({String? from}) async {
    final text = await showDialog<String>(
      context: context,
      builder: (_) => _TextPromptDialog(
        title: from == null ? '加一条' : '改个名字',
        action: from == null ? '加上' : '存下来',
        initial: from ?? '',
        hint: '一句话：被谁 / 做了什么',
        helper: from == null ? null : '以前的记录会跟着改',
        maxLength: 24,
      ),
    );
    if (text == null || text.isEmpty) return;
    final done = from == null
        ? await MedicalDb.addCausePreset(widget.db, text)
        : await MedicalDb.renameCausePreset(widget.db, from, text);
    if (!done) _toast('「$text」已经有了');
    await _load();
  }

  Future<void> _remove(String name) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删掉这条选项？', style: TextStyle(fontSize: 15)),
        content: Text(
            '「$name」不再出现在急救之后那张单子上。\n'
            '以前的记录还留着，排行照旧算它。',
            style: const TextStyle(fontSize: 13, height: 1.6)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消', style: TextStyle(fontSize: 13))),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: FilledButton.styleFrom(backgroundColor: kMedAccent),
              child: const Text('删掉', style: TextStyle(fontSize: 13))),
        ],
      ),
    );
    if (ok != true) return;
    await MedicalDb.removeCausePreset(widget.db, name);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF7F8FA),
      appBar: AppBar(
        toolbarHeight: 50,
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.white,
        elevation: 0,
        iconTheme: const IconThemeData(color: kMedInk),
        title: const Text('预设原因',
            style: TextStyle(
                fontSize: 16, fontWeight: FontWeight.w600, color: kMedInk)),
        actions: [
          TextButton(
            onPressed: () => _edit(),
            child: const Text('+ 加一条',
                style: TextStyle(fontSize: 13, color: kMedAccent)),
          ),
          const SizedBox(width: 6),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 24),
              children: [
                const Text(
                  '急救走完会问一句「这次是被什么打穿的」，选项就是这几条。\n'
                  '改名字会连以前的记录一起改；删掉只是不再问你，记录还留着。',
                  style: TextStyle(fontSize: 11, height: 1.7, color: kMedSub),
                ),
                const SizedBox(height: 10),
                if (_list.isEmpty)
                  _emptyCard()
                else
                  for (final c in _list) _row(c),
                if (_list.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: () => _edit(),
                      icon: const Icon(Icons.add, size: 16),
                      label: const Text('加一条',
                          style: TextStyle(fontSize: 12.5)),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: kMedAccent,
                        side: BorderSide(
                            color: kMedAccent.withOpacity(0.35)),
                        padding: const EdgeInsets.symmetric(vertical: 11),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(11)),
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                const Text(
                  '一条都没有也不影响用——急救之后会直接张开输入框，让你写一句。',
                  style: TextStyle(fontSize: 10.5, height: 1.7, color: Color(0xFF94A3B8)),
                ),
              ],
            ),
    );
  }

  Widget _emptyCard() {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 16, 14, 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: kMedLine),
      ),
      child: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('一条选项都没有',
            style: TextStyle(
                fontSize: 13, fontWeight: FontWeight.w700, color: kMedInk)),
        SizedBox(height: 5),
        Text('加一条，比如「开会 / 连续说话」。',
            style: TextStyle(fontSize: 11, height: 1.6, color: kMedSub)),
      ]),
    );
  }

  Widget _row(String name) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: kMedLine),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _edit(from: name),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
          child: Row(children: [
            Expanded(
              child: Text(name,
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w600, color: kMedInk)),
            ),
            Semantics(
              label: '改名',
              button: true,
              child: IconButton(
                onPressed: () => _edit(from: name),
                icon: const Icon(Icons.edit_outlined, size: 17),
                color: kMedSub,
                visualDensity: VisualDensity.compact,
              ),
            ),
            Semantics(
              label: '删掉',
              button: true,
              child: IconButton(
                onPressed: () => _remove(name),
                icon: const Icon(Icons.delete_outline, size: 17),
                color: const Color(0xFFB91C1C),
                visualDensity: VisualDensity.compact,
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

class MedicalCauseSheet extends StatefulWidget {
  final int battery;
  final ValueChanged<String> onPick;

  /// 单子上的选项。库里的那几张，人自己改过就以库为准。
  final List<String> presets;
  const MedicalCauseSheet({
    super.key,
    required this.battery,
    required this.onPick,
    this.presets = kMedicalCauses,
  });
  @override
  State<MedicalCauseSheet> createState() => _MedicalCauseSheetState();
}

class _MedicalCauseSheetState extends State<MedicalCauseSheet> {
  // 选项目录空了就没得选，直接张开那张输入框，别让人再点一次「其他」。
  late bool _other = widget.presets.isEmpty;
  final _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit(String v) {
    final t = v.trim();
    if (t.isEmpty) return;
    widget.onPick(t);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 16),
      child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                    color: const Color(0xFFE2E8F0),
                    borderRadius: BorderRadius.circular(2)),
              ),
            ),
            const SizedBox(height: 14),
            const Text('这次是被什么打穿的？',
                style: TextStyle(
                    fontSize: 17, fontWeight: FontWeight.w800, color: kMedInk)),
            const SizedBox(height: 4),
            Text('选一个就行，不用复盘。现在血条 ${widget.battery}%',
                style: const TextStyle(fontSize: 11.5, color: kMedSub)),
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final c in widget.presets) _chip(c),
              _chip(widget.presets.isEmpty ? '写一句' : '其他…',
                  dashed: true, onTap: () => setState(() => _other = !_other)),
            ]),
            if (_other) ...[
              const SizedBox(height: 10),
              Row(children: [
                Expanded(
                  child: TextField(
                    controller: _ctrl,
                    autofocus: true,
                    style: const TextStyle(fontSize: 13),
                    decoration: const InputDecoration(
                      hintText: '一句话：被谁 / 做了什么',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    onSubmitted: _submit,
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () => _submit(_ctrl.text),
                  style: FilledButton.styleFrom(
                    backgroundColor: kMedAccent,
                    minimumSize: const Size(0, 42),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                  ),
                  child: const Text('记下', style: TextStyle(fontSize: 12.5)),
                ),
              ]),
            ],
            const SizedBox(height: 4),
            TextButton(
              onPressed: () => Navigator.pop(context),
              style: TextButton.styleFrom(
                foregroundColor: kMedSub,
                padding: const EdgeInsets.symmetric(horizontal: 4),
                minimumSize: const Size(0, 34),
              ),
              child: const Text('跳过这次', style: TextStyle(fontSize: 12)),
            ),
          ]),
    );
  }

  Widget _chip(String label, {bool dashed = false, VoidCallback? onTap}) {
    return InkWell(
      borderRadius: BorderRadius.circular(9),
      onTap: onTap ?? () => widget.onPick(label),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: dashed ? Colors.transparent : kMedSoft,
          borderRadius: BorderRadius.circular(9),
          border:
              Border.all(color: dashed ? kMedLine : const Color(0xFFFCA5A5)),
        ),
        child: Text(label,
            style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: dashed ? kMedSub : kMedAccent)),
      ),
    );
  }
}

// ==================== 急救模式（全屏） ====================

/// 一次只显示一步，只有一个「下一步」按钮。
/// 目的：把决策次数降到 0，让电量见底时也能执行。
class MedicalEmergencyPage extends StatefulWidget {
  final String title;
  final List<String> steps;
  final int battery;
  const MedicalEmergencyPage({
    super.key,
    required this.title,
    required this.steps,
    required this.battery,
  });
  @override
  State createState() => _MedicalEmergencyPageState();
}

class _MedicalEmergencyPageState extends State<MedicalEmergencyPage> {
  int _step = 0;

  @override
  Widget build(BuildContext context) {
    final total = widget.steps.length;
    final last = _step >= total - 1;
    return Scaffold(
      backgroundColor: const Color(0xFF7F1D1D),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 14, 22, 20),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Icon(Icons.emergency, color: Colors.white, size: 20),
              const SizedBox(width: 7),
              const Text('急救模式',
                  style: TextStyle(
                      fontSize: 13,
                      color: Colors.white70,
                      fontWeight: FontWeight.w600)),
              const Spacer(),
              Text('${_step + 1} / $total',
                  style:
                      const TextStyle(fontSize: 12.5, color: Colors.white70)),
              const SizedBox(width: 10),
              TextButton(
                onPressed: () => Navigator.pop(context),
                style: TextButton.styleFrom(foregroundColor: Colors.white70),
                child: const Text('退出', style: TextStyle(fontSize: 12)),
              ),
            ]),
            const SizedBox(height: 8),
            Text(widget.title,
                style: const TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w800,
                    color: Colors.white)),
            const SizedBox(height: 4),
            Text('当前血条 ${widget.battery}% · 不用想，按顺序做',
                style: const TextStyle(fontSize: 11.5, color: Colors.white54)),
            Expanded(
              child: Center(
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(20, 26, 20, 26),
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.10),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: Colors.white24),
                  ),
                  child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text('${_step + 1}',
                            style: const TextStyle(
                                fontSize: 44,
                                fontWeight: FontWeight.w800,
                                color: Colors.white24,
                                height: 1)),
                        const SizedBox(height: 12),
                        Text(
                          widget.steps[_step],
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                              fontSize: 21,
                              height: 1.5,
                              fontWeight: FontWeight.w600,
                              color: Colors.white),
                        ),
                      ]),
                ),
              ),
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: const Color(0xFF7F1D1D),
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                onPressed: () {
                  if (last) {
                    Navigator.pop(context, true);
                  } else {
                    setState(() => _step++);
                  }
                },
                child: Text(last ? '做完了，回到最低日程' : '下一步',
                    style: const TextStyle(
                        fontSize: 15, fontWeight: FontWeight.w800)),
              ),
            ),
            const SizedBox(height: 8),
            Center(
              child: Text(
                '现在不做任何决定，也不回任何消息',
                style: TextStyle(
                    fontSize: 11, color: Colors.white.withOpacity(0.45)),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

// ==================== 步骤解析 ====================

List<String> medicalParseSteps(String? raw) {
  if (raw == null || raw.trim().isEmpty) return [];
  try {
    final d = jsonDecode(raw);
    if (d is List) {
      return d.map((e) => '$e'.trim()).where((e) => e.isNotEmpty).toList();
    }
  } catch (_) {}
  return medicalSplitLines(raw);
}
