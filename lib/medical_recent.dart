// 近 7 天医疗：给反思读的「明细口径」。
//
// 反思给 DeepSeek 的那段原来直接 SELECT COUNT(*)：见底几次、急救几次、治疗几次。
// 那是二手汇总——手机里只要混进一批 test / debug 时写下的记录，30 次见底就会原样
// 变成「你这周被击穿 30 次」，看着像真的。这里改成先把逐条明细读出来，逐条判一次
// 「像不像人在用」：
//   - 备注或标题里带 test / debug / mock / demo / sample / 测试 / 调试 / 假数据 / 占位；
//   - 同一分钟同一类记录 >= 5 条（连着点出来的，不是过日子的节奏）。
// 可疑的从计数里剔掉，同时把剔了多少条说出来；明细也一起发过去，让分析看得到证据。

import 'package:sqflite/sqflite.dart';

/// 一分钟内同一类记录到多少条就当批量写的。
///
/// 5 条是保守值：真人几分钟内可能记两三次电量，但不会一分钟连着按五下。
const int kSuspiciousPerMinute = 5;

final RegExp _debugRe = RegExp(
  r'(^|[^a-z])(test|debug|mock|demo|sample|dummy)([^a-z]|$)|测试|调试|假数据|占位',
  caseSensitive: false,
);

/// 一眼像测试 / 调试时的备注或标题。
bool looksLikeDebugText(String s) {
  final t = s.trim();
  if (t.isEmpty) return false;
  return _debugRe.hasMatch(t);
}

String _ymd(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

String _md(String date) => date.length >= 10 ? date.substring(5) : date;

String _clock(String iso) => iso.length >= 16 ? iso.substring(11, 16) : '';

/// created_at 的分钟键：同一分钟里的记录落在同一个桶。
String _minuteKey(String iso) => iso.length >= 16 ? iso.substring(0, 16) : iso;

class MedicalRecentLog {
  final String date;
  final int battery;
  final String note;
  final String createdAt;
  final bool suspect;

  const MedicalRecentLog({
    required this.date,
    required this.battery,
    required this.note,
    required this.createdAt,
    required this.suspect,
  });
}

class MedicalRecentEvent {
  final String date;

  /// emergency / treat / cause / prevent
  final String kind;
  final String note;

  /// 计划名或事件名；查不到时为空。
  final String title;

  /// 治疗：1 好一点 / -1 没用 / 0 没评价。
  final int result;
  final String createdAt;
  final bool suspect;

  const MedicalRecentEvent({
    required this.date,
    required this.kind,
    required this.note,
    required this.title,
    required this.result,
    required this.createdAt,
    required this.suspect,
  });
}

class MedicalRecent {
  final List<MedicalRecentLog> logs;
  final List<MedicalRecentEvent> events;
  final int days;

  const MedicalRecent({
    required this.logs,
    required this.events,
    required this.days,
  });

  List<MedicalRecentLog> get realLogs =>
      logs.where((l) => !l.suspect).toList(growable: false);

  List<MedicalRecentEvent> get realEvents =>
      events.where((e) => !e.suspect).toList(growable: false);

  int get suspectCount =>
      logs.where((l) => l.suspect).length +
      events.where((e) => e.suspect).length;
}

/// 从两张流水表读近 [days] 天的明细，并标出可疑行。
Future<MedicalRecent> loadMedicalRecent(
  Database db, {
  DateTime? now,
  int days = 7,
}) async {
  final n = now ?? DateTime.now();
  final today = _ymd(n);
  final from = _ymd(n.subtract(Duration(days: days)));

  final logRows = await db.query(
    'medical_logs',
    where: 'date >= ? AND date <= ?',
    whereArgs: [from, today],
    orderBy: 'date ASC, id ASC',
  );
  final evRows = await db.query(
    'medical_events',
    where: 'date >= ? AND date <= ?',
    whereArgs: [from, today],
    orderBy: 'date ASC, id ASC',
  );

  // 治疗的名字有两种来源：老的 plan_id、V6.6 之后挂在事件上的 routine_id。
  final planTitles = <int, String>{};
  try {
    final ps = await db.query('medical_plans', columns: ['id', 'title']);
    for (final p in ps) {
      planTitles[(p['id'] as num).toInt()] = '${p['title'] ?? ''}';
    }
  } catch (_) {}
  final routineNames = <int, String>{};
  try {
    final rs = await db.query('routines', columns: ['id', 'name']);
    for (final r in rs) {
      routineNames[(r['id'] as num).toInt()] = '${r['name'] ?? ''}';
    }
  } catch (_) {}

  // 一分钟里堆了多少条电量 / 事件（按分钟 + 类型分桶）。
  final logBucket = <String, int>{};
  for (final r in logRows) {
    final k = _minuteKey('${r['created_at'] ?? ''}');
    logBucket[k] = (logBucket[k] ?? 0) + 1;
  }
  final evBucket = <String, int>{};
  for (final r in evRows) {
    final k = '${r['kind']}|${_minuteKey('${r['created_at'] ?? ''}')}';
    evBucket[k] = (evBucket[k] ?? 0) + 1;
  }

  final logs = <MedicalRecentLog>[];
  for (final r in logRows) {
    final note = '${r['note'] ?? ''}';
    final iso = '${r['created_at'] ?? ''}';
    final burst = (logBucket[_minuteKey(iso)] ?? 0) >= kSuspiciousPerMinute;
    logs.add(MedicalRecentLog(
      date: '${r['date'] ?? ''}',
      battery: (r['battery'] as num?)?.toInt() ?? 0,
      note: note,
      createdAt: iso,
      suspect: burst || looksLikeDebugText(note),
    ));
  }

  final events = <MedicalRecentEvent>[];
  for (final r in evRows) {
    final kind = '${r['kind'] ?? ''}';
    final note = '${r['note'] ?? ''}';
    final iso = '${r['created_at'] ?? ''}';
    final planId = (r['plan_id'] as num?)?.toInt() ?? 0;
    final routineId = (r['routine_id'] as num?)?.toInt() ?? 0;
    var title = '';
    if (planId > 0) title = planTitles[planId] ?? '';
    if (title.isEmpty && routineId > 0) title = routineNames[routineId] ?? '';
    final burst =
        (evBucket['$kind|${_minuteKey(iso)}'] ?? 0) >= kSuspiciousPerMinute;
    events.add(MedicalRecentEvent(
      date: '${r['date'] ?? ''}',
      kind: kind,
      note: note,
      title: title,
      result: (r['result'] as num?)?.toInt() ?? 0,
      createdAt: iso,
      suspect: burst || looksLikeDebugText(note) || looksLikeDebugText(title),
    ));
  }

  return MedicalRecent(logs: logs, events: events, days: days);
}

/// 把明细压成一段给反思读的话。
///
/// 计数只算「不像测试」的行；可疑的另起一行说明剔了多少，
/// 再附最近 20 条明细——分析要判断趋势，也得看得见原始记录长什么样。
String buildMedicalRecentText(MedicalRecent r) {
  if (r.logs.isEmpty && r.events.isEmpty) return '';

  final realLogs = r.realLogs;
  final realEvents = r.realEvents;
  final dropped = r.suspectCount;

  final low = realLogs.where((l) => l.battery < 15).length;
  int? minB;
  String minDate = '';
  for (final l in realLogs) {
    if (minB == null || l.battery < minB) {
      minB = l.battery;
      minDate = l.date;
    }
  }
  final emergency = realEvents.where((e) => e.kind == 'emergency').length;
  final treat = realEvents.where((e) => e.kind == 'treat').length;

  final causeMap = <String, int>{};
  for (final e in realEvents) {
    if (e.kind != 'cause') continue;
    final n = e.note.trim();
    if (n.isEmpty) continue;
    causeMap[n] = (causeMap[n] ?? 0) + 1;
  }
  final causes = causeMap.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));

  final treatMap = <String, List<int>>{};
  for (final e in realEvents) {
    if (e.kind != 'treat') continue;
    final k = e.title.trim().isEmpty ? '未命名治疗' : e.title.trim();
    final v = treatMap.putIfAbsent(k, () => [0, 0]);
    v[0]++;
    if (e.result == 1) v[1]++;
  }
  final treatList = treatMap.entries.toList()
    ..sort((a, b) => b.value[0].compareTo(a.value[0]));

  final buf = StringBuffer();
  buf.writeln('【近 7 天医疗】（按明细重算）');
  if (low + emergency + treat > 0 || minB != null) {
    final parts = <String>[];
    parts.add('电量记录 ${realLogs.length} 条');
    if (minB != null) parts.add('最低 $minB（${_md(minDate)}）');
    parts.add('跌到「见底」$low 次');
    buf.writeln('- ${parts.join('，')}');
    buf.writeln('- 进急救 $emergency 次，走治疗 $treat 次');
  } else if (dropped == 0) {
    buf.writeln('- 这 7 天没有医疗记录');
  } else {
    buf.writeln('- 剔除后没有真实医疗记录');
  }
  if (causes.isNotEmpty) {
    final top = causes.take(3).map((e) => '${e.key}（${e.value} 次）');
    buf.writeln('- 最常见的原因：${top.join('、')}');
  }
  if (treatList.isNotEmpty) {
    final top = treatList
        .take(3)
        .map((e) => '${e.key} ${e.value[0]} 次里 ${e.value[1]} 次说好一点');
    buf.writeln('- 治疗动作：${top.join('；')}');
  }
  if (dropped > 0) {
    buf.writeln('- 另有 $dropped 条疑似 test / debug 记录已剔除'
        '（备注带关键字，或一分钟内连记 $kSuspiciousPerMinute 条以上）');
  }

  // 明细：把真记录按时间排出来，最多 20 条。
  final detail = <MapEntry<String, String>>[];
  for (final l in realLogs) {
    final note = l.note.trim();
    detail.add(MapEntry(
      '${l.createdAt} ${l.date}',
      '${_md(l.date)} ${_clock(l.createdAt)} 电量 ${l.battery}'
          '${note.isEmpty ? '' : ' · $note'}',
    ));
  }
  for (final e in realEvents) {
    String what;
    switch (e.kind) {
      case 'emergency':
        what = '急救${e.note.trim().isEmpty ? '' : '：${e.note.trim()}'}';
        break;
      case 'treat':
        final t = e.title.trim().isEmpty ? '治疗' : e.title.trim();
        final res = e.result == 1 ? '好一点' : (e.result == -1 ? '没用' : '没评价');
        what = '治疗「$t」→ $res';
        break;
      case 'cause':
        what = '原因：${e.note.trim()}';
        break;
      case 'prevent':
        what = '预防${e.title.trim().isEmpty ? '' : '「${e.title.trim()}」'}';
        break;
      default:
        what = '${e.kind}${e.note.trim().isEmpty ? '' : '：${e.note.trim()}'}';
    }
    detail.add(MapEntry(
      '${e.createdAt} ${e.date}',
      '${_md(e.date)} ${_clock(e.createdAt)} $what',
    ));
  }
  detail.sort((a, b) => b.key.compareTo(a.key));
  if (detail.isNotEmpty) {
    final take = detail.take(20).toList();
    buf.writeln('- 明细（${take.length}/${detail.length} 条）：');
    for (final d in take) {
      buf.writeln('  · ${d.value}');
    }
  }
  return buf.toString().trimRight();
}
