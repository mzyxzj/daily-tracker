// 反思模板桥：点击模板 → 查库聚合 → 分享 JSON 给 DSH。
//
// 分工：这里只做「取数 + 聚合 + 分享」，不做判断。
// 判断交给 DSH（deepseek），它拿到 JSON 后按七模板的 prompt 输出复盘。
//
// T1–T7 都能一键推数据；T2/T6/T7 依赖的上一层的结论由 DSH 自己先跑一遍。
//
// 取数口径对齐「App取数输出规范.md」：给聚合后的中文语义，不给原始行。

import 'dart:convert';

import 'package:share_plus/share_plus.dart';
import 'package:sqflite/sqflite.dart';

import 'battery.dart';
import 'routine.dart';

/// 七个模板入口。
const List<Map<String, String>> kPushTemplates = [
  {'id': 'T1', 'label': '审事', 'desc': '事件设计合理吗'},
  {'id': 'T2', 'label': '处置', 'desc': '可疑事件怎么改'},
  {'id': 'T3', 'label': '审做', 'desc': '哪些没做好'},
  {'id': 'T4', 'label': '归因', 'desc': '为什么没做好'},
  {'id': 'T5', 'label': '判我', 'desc': '到上限了吗'},
  {'id': 'T6', 'label': '节奏', 'desc': '收口还是加码'},
  {'id': 'T7', 'label': '定方向', 'desc': '唯一聚焦点'},
];

/// 分钟 → HH:mm。
String _hm(int m) => '${(m ~/ 60).toString().padLeft(2, '0')}:'
    '${(m % 60).toString().padLeft(2, '0')}';

String _ymd(DateTime d) => '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

String _nextDay(String date) {
  final d = DateTime.tryParse(date);
  if (d == null) return date;
  return _ymd(d.add(const Duration(days: 1)));
}

String _hhmm(String iso) => iso.length >= 16 ? iso.substring(11, 16) : '';

/// 频率转中文：`quota_per_day` + `weekdays`。
String frequencyText(RoutineDef d) {
  final q = d.quotaPerDay;
  if (d.weekdays.trim().isEmpty) return '每天$q次';
  const names = ['一', '二', '三', '四', '五', '六', '日'];
  final ds = d.weekdays
      .split(',')
      .map((s) => int.tryParse(s.trim()))
      .whereType<int>()
      .where((n) => n >= 1 && n <= 7)
      .map((n) => names[n - 1])
      .join();
  return ds.isEmpty ? '每周$q次' : '周$ds · 每天$q次';
}

/// 时段转中文：多段用「 / 」连，start==end 是全天。
String windowText(RoutineDef d) {
  final spans = d.spans;
  if (spans.isEmpty) return '全天';
  return spans.map((s) {
    final a = s[0], b = s[1];
    return a == b ? '全天' : '${_hm(a)}–${_hm(b)}';
  }).join(' / ');
}

/// 目标层级：路径越深越具体（根 / 浅 / 深 / 无）。
String goalLevelOf(String goal) {
  if (goal.trim().isEmpty) return '无';
  final n = goal
      .split('›')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .length;
  if (n <= 1) return '根';
  if (n <= 3) return '浅';
  return '深';
}

/// 近 N 天里，事件时段开着的天数。
int windowDaysIn(RoutineDef d, DateTime now, int days) {
  final today = DateTime(now.year, now.month, now.day);
  var open = 0;
  for (var i = days - 1; i >= 0; i--) {
    final day = today.subtract(Duration(days: i));
    for (var half = 0; half < 48; half++) {
      final t = DateTime(day.year, day.month, day.day, half ~/ 2, (half % 2) * 30);
      if (t.isAfter(now)) break;
      if (d.inWindow(t)) {
        open++;
        break;
      }
    }
  }
  return open;
}

/// 执行来源 → 中文（与复盘证据包一致）。
String sourceLabel(String s) {
  switch (s) {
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
    case 'manual':
      return '手动开始';
    default:
      return s;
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

int _durMin(Map<String, dynamic> r) {
  final a = DateTime.tryParse('${r['started_at'] ?? ''}');
  final b = DateTime.tryParse('${r['ended_at'] ?? ''}');
  if (a == null || b == null) return 0;
  final s = b.difference(a).inSeconds;
  return s <= 0 ? 0 : (s / 60).round();
}

/// 跑一次取数 + 聚合，返回要分享的 JSON。
class ReflectBridge {
  static Future<Map<String, dynamic>> build(
    Database db, {
    required String template,
    required String date,
    String from = '',
    String to = '',
  }) async {
    final defs = await RoutineDb.load(db);
    final enabled = defs.where((d) => d.enabled).toList();
    final now = DateTime.now();
    final start = from.isEmpty
        ? _ymd(now.subtract(const Duration(days: 6)))
        : from;
    final end = to.isEmpty ? date : to;

    final runsRaw = await db.query(
      'routine_runs',
      where: 'date >= ? AND date <= ?',
      whereArgs: [start, end],
      orderBy: 'id ASC',
    );
    final runs = runsRaw.map((e) => Map<String, dynamic>.from(e)).toList();

    final nameOf = <int, String>{
      for (final d in defs) d.id: d.name,
    };

    int doneCount(int rid) {
      var n = 0;
      for (final r in runs) {
        if (((r['routine_id'] as num?)?.toInt() ?? 0) == rid &&
            RoutineDb.endStateOf(r) == kEndDone) {
          n++;
        }
      }
      return n;
    }

    Map<String, dynamic> digest(RoutineDef d) => {
          'id': d.id,
          'name': d.name,
          'frequency': frequencyText(d),
          'window': windowText(d),
          'goal': d.planGoal.isEmpty ? '规划外' : d.planGoal,
          'goal_level': goalLevelOf(d.planGoal),
          'rate_7d': {
            'expected': windowDaysIn(d, now, 7) * d.quotaPerDay,
            'done': doneCount(d.id),
          },
        };

    List<Map<String, dynamic>> digestList() => [
          for (final d in enabled) digest(d),
        ];

    List<Map<String, dynamic>> runsOnDate() {
      final out = <Map<String, dynamic>>[];
      for (final r in runs) {
        if ('${r['date']}' != date) continue;
        out.add(_runMap(r, nameOf));
      }
      return out;
    }

    List<Map<String, dynamic>> trendList() => [
          for (final d in enabled)
            {
              'name': d.name,
              'weekly': _weekly(d, runs, now),
            },
        ];

    Future<List<Map<String, dynamic>>> problems() async {
      final out = <Map<String, dynamic>>[];
      for (final r in runs) {
        if ('${r['date']}' != date) continue;
        if (RoutineDb.endStateOf(r) == kEndDone) continue;
        final m = _runMap(r, nameOf);
        final rid = (r['routine_id'] as num?)?.toInt() ?? 0;
        try {
          final fb = await db.query(
            'routine_feedback',
            columns: ['energy'],
            where: 'routine_id = ? AND at >= ? AND at < ?',
            whereArgs: [rid, date, _nextDay(date)],
            orderBy: 'id DESC',
            limit: 1,
          );
          if (fb.isNotEmpty) {
            final e = (fb.first['energy'] as num?)?.toInt();
            if (e != null) m['energy'] = batteryName(e);
          }
        } catch (_) {}
        out.add(m);
      }
      return out;
    }

    switch (template) {
      case 'T1':
        return {
          'v': 1,
          'template': 'T1',
          'date': date,
          'data': {'routines': digestList()},
        };

      case 'T2':
        return {
          'v': 1,
          'template': 'T2',
          'date': date,
          'hint': '先按 T1 判出可疑事件，再只对可疑的给处置',
          'data': {'routines': digestList()},
        };

      case 'T3':
        return {
          'v': 1,
          'template': 'T3',
          'date': date,
          'data': {'runs': runsOnDate()},
        };

      case 'T4':
        return {
          'v': 1,
          'template': 'T4',
          'date': date,
          'data': {'problems': await problems()},
        };

      case 'T5':
        return {
          'v': 1,
          'template': 'T5',
          'range': {'from': start, 'to': end},
          'data': {'trends': trendList()},
        };

      case 'T6':
        {
          var newCount = 0;
          try {
            final rows = await db.query('routines',
                columns: ['id'], where: 'created_at >= ?', whereArgs: [start]);
            newCount = rows.length;
          } catch (_) {}
          return {
            'v': 1,
            'template': 'T6',
            'date': date,
            'hint': '先看趋势判断到没到上限，再给节奏决策',
            'data': {
              'total_events': enabled.length,
              'new_this_period': newCount,
              'routines': digestList(),
              'trends': trendList(),
            },
          };
        }

      case 'T7':
        return {
          'v': 1,
          'template': 'T7',
          'date': date,
          'hint': '只挑一个高价值但完成率不高的事件，定一个方向',
          'data': {
            'routines': digestList(),
            'trends': trendList(),
          },
        };

      default:
        return {'v': 1, 'template': template, 'date': date, 'data': {}};
    }
  }

  /// 分享 JSON 给 DSH（或任意目标）。
  static Future<void> share(Map<String, dynamic> request) async {
    final text = const JsonEncoder.withIndent('  ').convert(request);
    await Share.share(text, subject: '反思模板 ${request['template']}');
  }
}

Map<String, dynamic> _runMap(Map<String, dynamic> r, Map<int, String> nameOf) {
  final rid = (r['routine_id'] as num?)?.toInt() ?? 0;
  return {
    'name': nameOf[rid] ?? '事件',
    'date': '${r['date'] ?? ''}',
    'done': '${(r['done_steps'] as num?)?.toInt() ?? 0}/'
        '${(r['total_steps'] as num?)?.toInt() ?? 0}',
    'duration_min': _durMin(r),
    'started_at': _hhmm('${r['started_at'] ?? ''}'),
    'source': sourceLabel('${r['source'] ?? ''}'),
    'abort_reason': '${r['abort_reason'] ?? ''}',
    'completed': RoutineDb.endStateOf(r) == kEndDone,
    'feel': _feelLabel((r['feel'] as num?)?.toInt() ?? -1),
  };
}

/// 近 3 周，每周的「做成 / 尝试」次数（settled = done 或 aborted）。
List<Map<String, dynamic>> _weekly(
    RoutineDef d, List<Map<String, dynamic>> runs, DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  final out = <Map<String, dynamic>>[];
  for (var i = 2; i >= 0; i--) {
    final weekStart = today.subtract(Duration(days: (i + 1) * 7 - 1));
    final weekEnd = today.subtract(Duration(days: i * 7));
    var done = 0;
    var attempted = 0;
    for (final r in runs) {
      if (((r['routine_id'] as num?)?.toInt() ?? 0) != d.id) continue;
      final dt = DateTime.tryParse('${r['date'] ?? ''}');
      if (dt == null) continue;
      final day = DateTime(dt.year, dt.month, dt.day);
      if (day.isBefore(weekStart) || day.isAfter(weekEnd)) continue;
      final st = RoutineDb.endStateOf(r);
      if (st == kEndDone) {
        done++;
        attempted++;
      } else if (st == kEndAborted) {
        attempted++;
      }
    }
    out.add({
      'week': _ymd(weekEnd),
      'done': done,
      'attempted': attempted,
    });
  }
  return out;
}
