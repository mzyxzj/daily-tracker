// 前额叶电量：全 App 只有这一份「现在多少」。
//
// V5.7 之前有两套，各写各的：
//   - 首页（routine.dart）：ui_states 里的 routine_energy，90 分钟过期；
//   - 医疗（medical_page.dart）：medical_logs.battery，100 分制按天存。
// 结果是在医疗页点「见底」，回首页还是「一般」——同一时刻两个答案。
//
// 现在收敛到 battery_logs 一张表：
//   - tier 用事件侧的语义：0 累 / 1 一般 / 2 清醒（min_energy 字段一直是这个方向）；
//   - 医疗页显示顺序（够用 / 吃紧 / 见底）与它相反，换算在第 2 步做：medicalIndex = 2 - tier；
//   - 写入时顺带往 medical_logs 补一条，历史曲线不断层。
//
// 过期规则：4 小时内以手动为准，超过就按时间段猜。
// 90 分钟太短（早上 8 点选的「清醒」到 9 点半就失效，人没变），
// 一天又太长（早上清醒、下午一般是真的会变）。

import 'package:intl/intl.dart';
import 'package:sqflite/sqflite.dart';

/// 三档的代表值。只用来给医疗页那些「< 15 就该急救」的阈值做换算，
/// 不再让人估百分比。
const List<Map<String, dynamic>> kBatteryTiers = [
  {'key': 0, 'name': '累', 'rep': 8},
  {'key': 1, 'name': '一般', 'rep': 32},
  {'key': 2, 'name': '清醒', 'rep': 78},
];

/// 混乱：不在这根轴上，是个岔路口。
///
/// 电量低是「没油了」，混乱是「方向盘被抢」。混乱的时候电量可能还有 60，
/// 所以不能把它排到「累」下面变成第四档——那会让「累」这个档说不清。
/// 存成 tier = 3 只是借这张表记一笔，首页和医疗页都把它当特殊值看待。
const int kChaosTier = 3;

/// 混乱时按多少电量算历史。取最低档：混乱那天回头看，本来就是最糟的一天。
const int kChaosRep = 8;

String batteryName(int tier) {
  if (tier == kChaosTier) return '混乱';
  return '${kBatteryTiers[tier.clamp(0, 2)]['name']}';
}

int batteryRep(int tier) =>
    tier == kChaosTier ? kChaosRep : kBatteryTiers[tier.clamp(0, 2)]['rep'] as int;

/// 没手动记过时，按时间段猜一个。和旧版的 guessEnergy 完全一致，
/// 只是搬到这里，让两个模块读同一套默认值。
int guessEnergyTier(DateTime now) {
  final h = now.hour;
  if (h >= 6 && h < 11) return 2; // 早上：清醒
  if (h >= 11 && h < 19) return 1; // 白天：一般
  if (h >= 19 && h < 23) return 1; // 晚上：一般（够运动，不够攻坚）
  return 0; // 深夜：累
}

class BatteryDb {
  static const String table = 'battery_logs';

  static Future<void> ensureTables(Database db) async {
    await db.execute('CREATE TABLE IF NOT EXISTS $table ('
        'id INTEGER PRIMARY KEY AUTOINCREMENT, '
        'at TEXT NOT NULL, '
        'tier INTEGER NOT NULL DEFAULT 1, '
        "source TEXT NOT NULL DEFAULT '')");
    await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_battery_at ON $table(at)');
  }

  /// 两分钟内反复切档，以最后一次为准，不新增记录。
  ///
  /// 这个值是「此刻觉得自己怎样」的手动打分，不是传感器。同一分钟里点五下
  /// （试探按钮、来回犹豫）如果照单全收，时间线就成了噪声：复盘既看不出真实
  /// 轨迹，也分不清哪次是状态真的变了。所以窗口内只覆盖最后一条。
  static const Duration kCoalesceWindow = Duration(minutes: 2);

  /// 记一次。首页和医疗页都走这里，谁先谁后都不会各说各话。
  ///
  /// 顺带补一条 medical_logs：医疗页的历史曲线、今日最低值都靠它，
  /// 不写的话从首页记的电量在医疗里就是「没发生过」。
  static Future<void> set(Database db, int tier,
      {String source = '', DateTime? at}) async {
    // 3 是「混乱」，要原样存下去；只有 0-2 才是电量档。
    final t = tier == kChaosTier ? kChaosTier : tier.clamp(0, 2);
    final now = at ?? DateTime.now();
    final stamp = now.toIso8601String();
    // 表可能还没建（老库刚升级、测试里直接 new 一个库）：CREATE IF NOT EXISTS
    // 只要几微秒，而 set 一天也就几次，比「点一下没反应」划算。
    await ensureTables(db);

    var merged = false;
    try {
      final last = await db.query(table, orderBy: 'id DESC', limit: 1);
      if (last.isNotEmpty) {
        final lastAt = DateTime.tryParse('${last.first['at'] ?? ''}');
        final lastId = (last.first['id'] as num?)?.toInt();
        if (lastAt != null &&
            lastId != null &&
            now.difference(lastAt).abs() <= kCoalesceWindow) {
          await db.update(table, {'at': stamp, 'tier': t, 'source': source},
              where: 'id = ?', whereArgs: [lastId]);
          merged = true;
        }
      }
    } catch (_) {}
    if (!merged) {
      await db.insert(table, {'at': stamp, 'tier': t, 'source': source});
    }

    final day = DateFormat('yyyy-MM-dd').format(now);
    try {
      final rows = await db.rawQuery(
          'SELECT id, created_at FROM medical_logs WHERE date = ? '
          'ORDER BY id DESC LIMIT 1',
          [day]);
      if (merged && rows.isNotEmpty) {
        final cAt = DateTime.tryParse('${rows.first['created_at'] ?? ''}');
        if (cAt != null && now.difference(cAt).abs() <= kCoalesceWindow) {
          await db.update('medical_logs', {'battery': batteryRep(t)},
              where: 'id = ?', whereArgs: [rows.first['id']]);
          return;
        }
      }
      await db.insert('medical_logs', {
        'date': day,
        'battery': batteryRep(t),
        'note': '',
        'created_at': stamp,
      });
    } catch (_) {
      // medical_logs 还没建（新装、还没进过医疗页）：battery_logs 已经够用，
      // 等医疗页自己建表时会补上后续的记录。
    }
  }

  /// 当前档位。[maxAgeHours] 之内以手动记录为准，超过按时间段猜。
  ///
  /// 返回值可能是 [kChaosTier]：那不是电量档，是「现在很乱」。
  /// 调用方要么把它当红色的特殊态显示，要么在算推荐前先问要不要急救。
  static Future<int> current(Database db, DateTime now,
      {int maxAgeHours = 4}) async {
    try {
      final rows = await db.query(table, orderBy: 'id DESC', limit: 1);
      if (rows.isNotEmpty) {
        final at = DateTime.tryParse('${rows.first['at'] ?? ''}');
        if (at != null && now.difference(at).inMinutes < maxAgeHours * 60) {
          final raw = (rows.first['tier'] as num?)?.toInt() ?? 1;
          if (raw == kChaosTier) return kChaosTier;
          return raw.clamp(0, 2);
        }
      }
    } catch (_) {}
    return guessEnergyTier(now);
  }

  /// 当前档位是不是「手点的」。4 小时内有一条记录才算，否则 current() 给的是猜的。
  ///
  /// 复盘要老实交代这个：拿「猜的一般」去解释「为什么拒了」会被当成事实。
  static Future<bool> isManualFresh(Database db, DateTime now,
      {int maxAgeHours = 4}) async {
    try {
      final rows =
          await db.query(table, columns: ['at'], orderBy: 'id DESC', limit: 1);
      if (rows.isEmpty) return false;
      final at = DateTime.tryParse('${rows.first['at'] ?? ''}');
      if (at == null) return false;
      return now.difference(at).inMinutes < maxAgeHours * 60;
    } catch (_) {
      return false;
    }
  }

  /// 最近一条的写入时间；没记过返回 null。用它显示「2 小时前记的」。
  static Future<DateTime?> lastAt(Database db) async {
    try {
      final rows = await db.query(table, orderBy: 'id DESC', limit: 1);
      if (rows.isEmpty) return null;
      return DateTime.tryParse('${rows.first['at'] ?? ''}');
    } catch (_) {
      return null;
    }
  }

  /// 某天的最低档（0 最低）。医疗页「今天最低跌到哪」用它。
  static Future<int?> minTierOfDay(Database db, DateTime day) async {
    final key = DateFormat('yyyy-MM-dd').format(day);
    try {
      final rows = await db.rawQuery(
          'SELECT MIN(battery) m FROM medical_logs WHERE date = ?', [key]);
      final m = (rows.isEmpty ? null : (rows.first['m'] as num?)?.toInt());
      if (m == null) return null;
      if (m >= 60) return 2;
      if (m >= 15) return 1;
      return 0;
    } catch (_) {
      return null;
    }
  }
}
