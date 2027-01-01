import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:archive/archive_io.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'pages_extra.dart';
import 'reflect_page.dart';
import 'reflect_pack.dart';
import 'empire_page.dart';
import 'culture_page.dart';
import 'battery.dart';
import 'active_routine.dart';
import 'quick_entry.dart';
import 'routine.dart';
import 'routine_tool.dart';
import 'culture_techtree.dart';
import 'medical_page.dart';
import 'event_domain.dart';
import 'event_reminders.dart';
import 'routine_page.dart' show openStepTimerTarget;
import 'focus_board.dart';
import 'focus_editor.dart';
import 'modules_drawer.dart';
import 'module_peek.dart';
import 'module_pick.dart';
import 'swipe_back.dart';
import 'toolbox_page.dart';
import 'culture_shelf.dart';
import 'routine_edit.dart';
import 'nav_intent.dart';
import 'content_fetch.dart';
import 'content_intake.dart';
import 'native_clip.dart';
import 'overlay_bubble.dart';
import 'routine_tools.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final db = await AppDatabase.instance.database;
  runApp(DailyTrackerApp(db: db));
}

// ==================== 数据库层 (零尖括号防吞版) ====================
class AppDatabase {
  static final AppDatabase instance = AppDatabase._();
  static Database? _db;
  AppDatabase._();

  /// 明确返回 `Database`：之前是 `Future`（实为 `Future<dynamic>`），
  /// 导致 `final db = await AppDatabase.instance.database` 的 `db` 是 dynamic，
  /// 后续 `db.query(...).map(...).toList()` 被按 dynamic 泛型调用推断成
  /// `List<dynamic>`，赋给 `List<String>` 时抛出类型错误。
  Future<Database> get database async {
    if (_db != null && _db!.isOpen) return _db!;
    _db = await _init();
    return _db!;
  }

  static Future closeForRestore() async {
    final dir = await getApplicationDocumentsDirectory();
    final dbPath = p.join(dir.path, 'daily_tracker.db');
    if (_db != null) {
      try {
        if (_db!.isOpen) await _db!.close();
      } catch (_) {}
      _db = null;
    }
    try {
      await deleteDatabase(dbPath);
    } catch (_) {}
    for (final ext in ['', '-wal', '-shm', '-journal']) {
      final f = File('$dbPath$ext');
      if (await f.exists()) {
        try {
          await f.delete();
        } catch (_) {}
      }
    }
    return null;
  }

  Future<Database> _init() async {
    final dir = await getApplicationDocumentsDirectory();
    return openDatabase(
      p.join(dir.path, 'daily_tracker.db'),
      version: 37,
      onCreate: (db, v) async {
        await db.execute('CREATE TABLE status_items (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, type TEXT NOT NULL, allow_inherit INTEGER DEFAULT 1, sort_order INTEGER DEFAULT 0)');
        await db.execute('CREATE TABLE status_records (id INTEGER PRIMARY KEY AUTOINCREMENT, item_id INTEGER NOT NULL, date TEXT NOT NULL, value TEXT DEFAULT "", UNIQUE(item_id, date))');
        await db.execute('CREATE TABLE status_images (id INTEGER PRIMARY KEY AUTOINCREMENT, record_id INTEGER NOT NULL, file_path TEXT NOT NULL, sort_order INTEGER DEFAULT 0)');
        await db.execute('CREATE TABLE schedule_items (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, plan_info TEXT DEFAULT "", parent_id INTEGER, sort_order INTEGER DEFAULT 0)');
        await db.execute('CREATE TABLE schedule_records (id INTEGER PRIMARY KEY AUTOINCREMENT, item_id INTEGER NOT NULL, date TEXT NOT NULL, done INTEGER DEFAULT 0, UNIQUE(item_id, date))');
        await db.execute('CREATE TABLE modules (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, parent_id INTEGER, is_member INTEGER DEFAULT 0, sort_order INTEGER DEFAULT 0, created_at TEXT NOT NULL)');
        await db.execute('CREATE TABLE module_entries (id INTEGER PRIMARY KEY AUTOINCREMENT, module_id INTEGER NOT NULL, seq INTEGER NOT NULL, content TEXT NOT NULL, sort_order INTEGER DEFAULT 0, entry_date TEXT DEFAULT "", created_at TEXT NOT NULL)');
        await db.execute('CREATE TABLE module_entry_images (id INTEGER PRIMARY KEY AUTOINCREMENT, entry_id INTEGER NOT NULL, file_path TEXT NOT NULL, sort_order INTEGER DEFAULT 0)');
        await db.execute('CREATE TABLE module_groups (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, module_ids TEXT NOT NULL, sort_order INTEGER DEFAULT 0, created_at TEXT NOT NULL)');
        await db.execute('CREATE TABLE mindmaps (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, root_json TEXT NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL)');
        await db.execute('CREATE TABLE ui_states (state_key TEXT PRIMARY KEY, state_val TEXT NOT NULL)');
        await db.execute("CREATE TABLE focus_items (id INTEGER PRIMARY KEY AUTOINCREMENT, date TEXT NOT NULL, title TEXT NOT NULL, next_step TEXT DEFAULT '', done_criteria TEXT DEFAULT '', multiplier REAL DEFAULT 1.0, done INTEGER DEFAULT 0, note TEXT DEFAULT '', rolled INTEGER DEFAULT 0, sort_order INTEGER DEFAULT 0, created_at TEXT NOT NULL)");
        await db.execute('CREATE UNIQUE INDEX IF NOT EXISTS idx_focus_unique ON focus_items(date, title, next_step)');
        await CultureDb.ensureTables(db);
        await MedicalDb.ensureTables(db);
        await RoutineDb.ensureTables(db);
        await BatteryDb.ensureTables(db);
        await RoutineDb.seed(db);
        await ReflectDb.ensureTables(db);
        await FocusBoardDb.migrate(db);
      },
      onUpgrade: (db, oldV, newV) async {
        if (oldV.compareTo(23) == -1) {
          // v23：电量收成一份（battery_logs），推荐开始学（routine_feedback）。
          // 老库先把医疗/事件表补齐，battery_logs 才不会在首次写入时缺表。
          try { await MedicalDb.ensureTables(db); } catch (_) {}
          try { await RoutineDb.ensureTables(db); } catch (_) {}
          try { await BatteryDb.ensureTables(db); } catch (_) {}
        }
        if (oldV.compareTo(24) == -1) {
          // v24：工具也能标「什么电量才用」。routine_tools 补一列 min_tier，
          // 老工具一律按「累也行」——它们以前就是一直摆在那儿的。
          try { await ToolDb.ensureTables(db); } catch (_) {}
        }
        if (oldV.compareTo(26) == -1) {
          // v26：事件可以有几个时段。routines 补 windows_json，
          // 老数据留空就是原来那一段，行为不变。
          try { await RoutineDb.ensureTables(db); } catch (_) {}
        }
        if (oldV.compareTo(27) == -1) {
          // v27：归因的选项从写死的六条搬进 medical_cause_presets，
          // 建表时顺手把原来那六条种进去，老的用法一点没变。
          try { await MedicalDb.ensureTables(db); } catch (_) {}
        }
        if (oldV.compareTo(32) == -1) {
          // v32：反馈补上下文（电量来路 / 从谁轮过来 / 连点合并次数 / 完成来源）。
          // 只加列，老反馈按默认值读；没有回填——猜出来的历史不值钱。
          try { await RoutineDb.ensureTables(db); } catch (_) {}
        }
        if (oldV.compareTo(33) == -1) {
          // v33：事件能挂到规划目标（plan_goal）。只加列，老事件默认没挂 = 规划外。
          try { await RoutineDb.ensureTables(db); } catch (_) {}
        }
        if (oldV.compareTo(34) == -1) {
          // v34：家庭模块记录可选挂日期 + 照片（每日状态删除后，日期/图片能力并到这里）。
          try { await db.execute("ALTER TABLE module_entries ADD COLUMN entry_date TEXT DEFAULT ''"); } catch (_) {}
          try {
            await db.execute('CREATE TABLE IF NOT EXISTS module_entry_images (id INTEGER PRIMARY KEY AUTOINCREMENT, entry_id INTEGER NOT NULL, file_path TEXT NOT NULL, sort_order INTEGER DEFAULT 0)');
          } catch (_) {}
        }
        if (oldV.compareTo(31) == -1) {
          // v31：结局四态。老记录按已有字段回填——只有明确点过按钮的才算
          // 中断；被系统收掉 / 自动回首页的归「未结算」；0 步秒退归「误触」。
          try { await RoutineDb.ensureTables(db); } catch (_) {}
          try { await RoutineDb.backfillEndState(db); } catch (_) {}
        }
        if (oldV.compareTo(30) == -1) {
          // v30：执行记录补「开始那一刻的电量档」（只留记录；V6.19.1 起不再出分档统计）；
          // 老执行记录留 -1（未记录），不猜。
          try { await RoutineDb.ensureTables(db); } catch (_) {}
        }
        if (oldV.compareTo(29) == -1) {
          // v29：反思重建——执行记录补「2 分钟版 / 怎么开始的 / 为什么停 / 每步时间」，
          // 状态记录补写入时间；新增反思对话与实验台账两张表。
          try { await ReflectDb.ensureTables(db); } catch (_) {}
        }
        if (oldV.compareTo(28) == -1) {
          // v28：图标换成 12 枚插画图标。老的 emoji 按事件名自动换成贴的，
          // 换不出来的（自己填的字）原样留着。
          try { await RoutineDb.adoptEventIcons(db); } catch (_) {}
        }
        if (oldV.compareTo(25) == -1) {
          // v25：事件带来源，医疗的「治疗」搬进事件表。
          // 两张表都要先补齐：routines 加 domain/gain/minutes，
          // medical_plans 加 to_event（迁移过的打标记，不重复搬）。
          try { await MedicalDb.ensureTables(db); } catch (_) {}
          try { await RoutineDb.ensureTables(db); } catch (_) {}
        }
        if (oldV.compareTo(22) == -1) {
          // v22：电量改三档，治疗改成「一个动作 + 计时」，只记管不管用。
          try { await MedicalDb.ensureTables(db); } catch (_) {}
        }
        if (oldV.compareTo(21) == -1) {
          // v21：急救之后记归因——医疗加 medical_causes（原因 → 一句对策）。
          try { await MedicalDb.ensureTables(db); } catch (_) {}
        }
        if (oldV.compareTo(20) == -1) {
          // v20：事件下面挂工具库——链接 / 文本 / 别的 App / 图片。
          try { await RoutineDb.ensureTables(db); } catch (_) {}
        }
        if (oldV.compareTo(19) == -1) {
          // v19：事件能「选 App」打开——多存一个给人看的名字。
          try { await RoutineDb.ensureTables(db); } catch (_) {}
        }
        if (oldV.compareTo(18) == -1) {
          // v18：事件可编辑——停用开关 + 2 分钟版脚本。
          try {
            await RoutineDb.ensureTables(db);
            await RoutineDb.fillQuickDefaults(db);
          } catch (_) {}
        }
        if (oldV.compareTo(17) == -1) {
          // v17：文化从「推视频」改成「推事件」——事件、版本、执行记录三张表。
          try { await RoutineDb.ensureTables(db); await RoutineDb.seed(db); } catch (_) {}
        }
        if (oldV.compareTo(16) == -1) {
          // v16：库要挂到「科技树」上——补 hidden / tree_key 两列。
          try { await CultureDb.ensureTables(db); } catch (_) {}
        }
        if (oldV.compareTo(15) == -1) {
          // v15：内置播放器「取正文」要落一列 content_text。
          try { await CultureDb.ensureTables(db); } catch (_) {}
        }
        if (oldV.compareTo(14) == -1) {
          // v14：内容引进要存封面/作者/分级标签，老库补 4 列。
          try { await CultureDb.ensureTables(db); } catch (_) {}
        }
        if (oldV.compareTo(13) == -1) {
          // 分级从医疗搬到文化：ensureTables 会把旧 medical_grades 原样迁到 culture_grades，
          // 用户之前改过的档位文案不会丢。
          try { await CultureDb.ensureTables(db); } catch (_) {}
        }
        if (oldV.compareTo(2) == -1) {
          try { await db.execute("ALTER TABLE schedule_items ADD COLUMN plan_info TEXT DEFAULT ''"); } catch (_) {}
        }
        if (oldV.compareTo(3) == -1) {
          try { await db.execute("ALTER TABLE modules ADD COLUMN parent_id INTEGER"); } catch (_) {}
          try { await db.execute("ALTER TABLE modules ADD COLUMN sort_order INTEGER DEFAULT 0"); } catch (_) {}
          try { await db.execute("ALTER TABLE module_entries ADD COLUMN sort_order INTEGER DEFAULT 0"); } catch (_) {}
        }
        if (oldV.compareTo(4) == -1) {
          try { await db.execute("ALTER TABLE schedule_items ADD COLUMN parent_id INTEGER"); } catch (_) {}
        }
        if (oldV.compareTo(5) == -1) {
          try { await db.execute('CREATE TABLE IF NOT EXISTS ui_states (state_key TEXT PRIMARY KEY, state_val TEXT NOT NULL)'); } catch (_) {}
        }
        if (oldV.compareTo(6) == -1) {
          try { await db.execute("ALTER TABLE status_items ADD COLUMN allow_inherit INTEGER DEFAULT 1"); } catch (_) {}
        }
        if (oldV.compareTo(7) == -1) {
          try { await db.execute("ALTER TABLE modules ADD COLUMN is_member INTEGER DEFAULT 0"); } catch (_) {}
        }
        if (oldV.compareTo(8) == -1) {
          try { await db.execute("ALTER TABLE module_groups ADD COLUMN sort_order INTEGER DEFAULT 0"); } catch (_) {}
        }
        if (oldV.compareTo(9) == -1) {
          try { await db.execute("CREATE TABLE IF NOT EXISTS focus_items (id INTEGER PRIMARY KEY AUTOINCREMENT, date TEXT NOT NULL, title TEXT NOT NULL, next_step TEXT DEFAULT '', done_criteria TEXT DEFAULT '', multiplier REAL DEFAULT 1.0, done INTEGER DEFAULT 0, note TEXT DEFAULT '', rolled INTEGER DEFAULT 0, sort_order INTEGER DEFAULT 0, created_at TEXT NOT NULL)"); } catch (_) {}
        }
        if (oldV.compareTo(12) == -1) {
          try { await MedicalDb.ensureTables(db); } catch (_) {}
        }
        if (oldV.compareTo(11) == -1) {
          try { await CultureDb.ensureTables(db); } catch (_) {}
        }
        if (oldV.compareTo(10) == -1) {
          // 老库里可能已经有重复的聚焦条目（旧版每次重建 FutureBuilder 都会并发跑一次
          // 「顺延」，几条并发同时判断「不存在」就各插一条）。这里先按
          // (日期, 维度, 下一步) 去重，再加唯一索引，从库层面堵死重复。
          try { await dedupeFocusItems(db); } catch (_) {}
        }
        if (oldV < 35) {
          await RoutineDb.ensureReminderColumns(db);
        }
        if (oldV < 36) {
          // V6.24.14 给 focus_dimensions 加了 hidden 列，但当时没升库版本，
          // 老库（version 35）升级后缺列，导致保存聚焦 / 删维度报「no column named hidden」。
          await FocusBoardDb.migrate(db);
        }
        if (oldV < 37) {
          // V6.24.22：执行中断 → 暂停/继续。routine_runs 补 cur_step / timer_end / timer_step。
          // 幂等：已有列就跳过。
          try { await RoutineDb.ensureRunColumns(db); } catch (_) {}
        }
      },
    );
  }

  static Future getUiState(Database db, String key) async {
    try {
      final Database activeDb = await instance.database;
      final rows = await activeDb.query('ui_states', where: 'state_key = ?', whereArgs: [key]);
      if (rows.isNotEmpty) return rows.first['state_val'] as String;
    } catch (_) {}
    return null;
  }

  static Future setUiState(Database db, String key, String val) async {
    try {
      final Database activeDb = await instance.database;
      await activeDb.insert('ui_states', {'state_key': key, 'state_val': val}, conflictAlgorithm: ConflictAlgorithm.replace);
    } catch (_) {}
    return null;
  }

  /// 合并同一天里「维度 + 下一步」完全相同的聚焦条目，并给表加唯一索引。
  /// 旧版并发顺延会插出多条一样的；升级时跑一次，也供以后手动清理用。
  /// 返回被删掉的重复条数。
  static Future<int> dedupeFocusItems(Database db) async {
    await db.execute("UPDATE focus_items SET next_step = '' WHERE next_step IS NULL");
    final rows = await db.query('focus_items',
        orderBy: 'date ASC, title ASC, next_step ASC, done DESC, id ASC');
    final Map<String, int> kept = <String, int>{};
    int removed = 0;
    for (final r in rows) {
      final key = '${r['date']}\u0001${r['title']}\u0001${r['next_step'] ?? ''}';
      final int id = r['id'] as int;
      final int? keptId = kept[key];
      if (keptId == null) {
        kept[key] = id;
        continue;
      }
      // 合并：重复行里更长的备注、已勾选状态，带到保留行上
      final String dupNote = (r['note'] ?? '').toString().trim();
      if (dupNote.isNotEmpty) {
        final cur =
            await db.query('focus_items', where: 'id = ?', whereArgs: [keptId]);
        final String curNote =
            cur.isEmpty ? '' : (cur.first['note'] ?? '').toString().trim();
        if (dupNote.length > curNote.length) {
          await db.update('focus_items', {'note': dupNote, 'done': r['done'] ?? 0},
              where: 'id = ?', whereArgs: [keptId]);
        }
      }
      await db.delete('focus_items', where: 'id = ?', whereArgs: [id]);
      removed++;
    }
    try {
      await db.execute('CREATE UNIQUE INDEX IF NOT EXISTS idx_focus_unique '
          'ON focus_items(date, title, next_step)');
    } catch (_) {}
    return removed;
  }

  /// 战略聚焦：把勾选完成信号聚合成帝国模块可直接读取的键，写入 ui_states。
  /// 取消勾选会重算，因此乘数效应会自动退回。
  static Future<Map> refreshFocusSignals(Database db, String date) async {
    try {
      final Database activeDb = await instance.database;
      final dayRows = await activeDb.query(
        'focus_items', where: 'date = ? AND done = 1', whereArgs: [date]);
      final allRows = await activeDb.query('focus_items', where: 'done = 1');
      double dayMul = 1.0;
      for (final r in dayRows) {
        final v = (r['multiplier'] as num?)?.toDouble() ?? 1.0;
        dayMul *= v > 0 ? v : 1.0;
      }
      double totalMul = 1.0;
      for (final r in allRows) {
        final v = (r['multiplier'] as num?)?.toDouble() ?? 1.0;
        totalMul *= v > 0 ? v : 1.0;
      }
      final ids = dayRows.map((r) => r['id']).toList();
      await setUiState(db, 'focus_multiplier_$date', dayMul.toStringAsFixed(6));
      await setUiState(db, 'focus_multiplier_total', totalMul.toStringAsFixed(6));
      await setUiState(db, 'focus_done_ids_$date', jsonEncode(ids));
      return {'day': dayMul, 'total': totalMul, 'count': dayRows.length};
    } catch (_) {
      return {'day': 1.0, 'total': 1.0, 'count': 0};
    }
  }
}

class TrendLineChart extends StatelessWidget {
  final List points;
  const TrendLineChart({super.key, required this.points});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 220,
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 24, 20, 12),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: CustomPaint(painter: _TrendChartPainter(points)),
    );
  }
}

class _TrendChartPainter extends CustomPainter {
  final List points;
  _TrendChartPainter(this.points);

  @override
  void paint(Canvas canvas, Size size) {
    if (points.isEmpty) return;
    const lPad = 36.0, bPad = 26.0, tPad = 16.0, rPad = 14.0;
    final cw = size.width - lPad - rPad, ch = size.height - tPad - bPad;
    final List vals = points.map((e) => (e as Map)['value'] as double).toList();
    double minV = vals.first as double;
    double maxV = vals.first as double;
    for (final rawV in vals) {
      final v = rawV as double;
      if (v.compareTo(minV) == -1) minV = v;
      if (v.compareTo(maxV) == 1) maxV = v;
    }
    if (minV == maxV) {
      minV -= 5;
      maxV += 5;
    }
    final range = maxV - minV;
    final gridPaint = Paint()
      ..color = const Color(0xFFE2E8F0)
      ..strokeWidth = 1;

    for (int i = 0; i <= 2; i++) {
      final ratio = i / 2.0, y = tPad + ch * (1 - ratio);
      canvas.drawLine(Offset(lPad, y), Offset(size.width - rPad, y), gridPaint);
      final v = minV + range * ratio;
      final tp = TextPainter(
        text: TextSpan(
          text: v == v.roundToDouble() ? '${v.toInt()}' : v.toStringAsFixed(1),
          style: const TextStyle(color: Color(0xFF64748B), fontSize: 10),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(math.max(0, lPad - tp.width - 6), y - tp.height / 2));
    }

    final coords = List.generate(points.length, (i) {
      final pt = points[i] as Map;
      final ptVal = pt['value'] as double;
      final x = points.length == 1 ? lPad + cw / 2 : lPad + (i / (points.length - 1)) * cw;
      final y = tPad + ch - ((ptVal - minV) / range) * ch;
      return Offset(x, y);
    });

    if (coords.length >= 2) {
      final fill = Path()..moveTo(coords.first.dx, tPad + ch);
      for (final c in coords) {
        fill.lineTo(c.dx, c.dy);
      }
      fill
        ..lineTo(coords.last.dx, tPad + ch)
        ..close();
      canvas.drawPath(
        fill,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              const Color(0xFF4F46E5).withOpacity(0.25),
              const Color(0xFF4F46E5).withOpacity(0.0),
            ],
          ).createShader(Rect.fromLTWH(lPad, tPad, cw, ch)),
      );

      final line = Path()..moveTo(coords.first.dx, coords.first.dy);
      for (int i = 1; i != coords.length; i++) {
        line.lineTo(coords[i].dx, coords[i].dy);
      }
      canvas.drawPath(
        line,
        Paint()
          ..color = const Color(0xFF4F46E5)
          ..strokeWidth = 2.5
          ..style = PaintingStyle.stroke,
      );
    }

    final step = math.max(1, (points.length / 6).ceil());
    for (int i = 0; i != coords.length; i++) {
      final isLast = i == coords.length - 1, c = coords[i];
      final pt = points[i] as Map;
      final v = pt['value'] as double;
      final dStr = '${pt['date']}';
      canvas.drawCircle(c, isLast ? 6 : 4.5, Paint()..color = Colors.white);
      canvas.drawCircle(
        c,
        isLast ? 4.5 : 3.2,
        Paint()..color = isLast ? const Color(0xFFEF4444) : const Color(0xFF4F46E5),
      );
      if (i % step == 0 || isLast || i == 0) {
        final vStr = v == v.roundToDouble() ? '${v.toInt()}' : v.toStringAsFixed(1);
        final vTp = TextPainter(
          text: TextSpan(
            text: vStr,
            style: TextStyle(
              color: isLast ? const Color(0xFFEF4444) : const Color(0xFF1E293B),
              fontSize: 10,
              fontWeight: isLast ? FontWeight.bold : FontWeight.w500,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        vTp.paint(canvas, Offset(c.dx - vTp.width / 2, c.dy - vTp.height - 6));

        final dShort = dStr.length >= 10 ? dStr.substring(5) : dStr;
        final dTp = TextPainter(
          text: TextSpan(text: dShort, style: const TextStyle(color: Color(0xFF64748B), fontSize: 9.5)),
          textDirection: TextDirection.ltr,
        )..layout();
        dTp.paint(canvas, Offset(c.dx - dTp.width / 2, tPad + ch + 6));
      }
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}

class DailyTrackerApp extends StatelessWidget {
  final Database db;
  const DailyTrackerApp({super.key, required this.db});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '每日记录',
      debugShowCheckedModeBanner: false,
      // 全局手势层盖在所有路由之上：任何界面右滑家庭、左滑工具箱、
      // 双指上滑聚焦执行。放 builder 里包住 Navigator，子页也生效。
      builder: (context, child) =>
          GlobalSwipeLayer(child: child ?? const SizedBox.shrink()),
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF4F46E5)),
        scaffoldBackgroundColor: const Color(0xFFF1F5F9),
        useMaterial3: true,
      ),
      home: MainShell(db: db),
    );
  }
}

class MainShell extends StatefulWidget {
  final Database db;
  const MainShell({super.key, required this.db});
  @override
  State createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> with WidgetsBindingObserver {
  /// V5.7：打开 App 落在「现在」——先回答「现在干什么」，
  /// 而不是先看昨天的记录。
  int _idx = 0;
  int _empireTick = 0;
  int _cultureTick = 0;

  /// 深链参数：切到某个 tab 之后，那一页要知道自己被叫去干什么。
  /// 例如「今日 · 战略聚焦」、 「医疗 · 急救」。
  String? _navArg;

  /// 左边抽屉（从左边划出来）。右边不挂抽屉了：右滑推进一整页。
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  /// 侧页正在推入。滑动会连着报几次，不加锁会一次推出两页。
  bool _sideBusy = false;

  /// 抽屉里点一个模块。
  ///
  /// 不走底栏了，所以「切过去」这件事只在这里发生；深链（事件里的跳转工具）
  /// 走 [_onNavIntent]，那条路要多带一个 arg。
  /// 右滑推进来的整页模块列表。选完把 tab 带回来。
  Future<void> _openModules() async {
    if (!mounted) return;
    final tab = await Navigator.of(context).push<String>(
      PageRouteBuilder<String>(
        transitionDuration: const Duration(milliseconds: 230),
        reverseTransitionDuration: const Duration(milliseconds: 190),
        pageBuilder: (_, __, ___) =>
            ModulesPage(db: widget.db, current: NavIntent.tabs[_idx]),
        transitionsBuilder: (_, anim, __, child) {
          final t = CurvedAnimation(parent: anim, curve: Curves.easeOutCubic);
          return SlideTransition(
            position: Tween(begin: const Offset(1, 0), end: Offset.zero)
                .animate(t),
            child: child,
          );
        },
      ),
    );
    if (tab != null) _go(tab);
  }

  /// 三个侧页：右滑家庭、左滑工具箱、双指上滑聚焦执行。
  ///
  /// 三个都是「想到就要看/改」的地方，不设按钮、不进模块列表绕一圈——
  /// 滑一下直接把那一页推出来，页里反向滑一下原路回去。
  ///
  /// 家庭从左边推进来、工具箱从右边推进来（方向跟手指一致），
  /// 聚焦执行从底部推上来（呼应「双指上滑」这个动作）。
  Future<void> _openSidePage(String which) async {
    if (_sideBusy) return;
    final family = which == 'family';
    final toolbox = which == 'toolbox';
    // 人已经在家庭页了，右滑就没必要再推一层同样的页。
    if (family && NavIntent.tabs[_idx] == NavIntent.kFamily) return;
    _sideBusy = true;
    sidePageOpen = true;
    try {
      final db = await AppDatabase.instance.database;
      if (!mounted) return;
      await Navigator.of(context).push(PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 240),
        reverseTransitionDuration: const Duration(milliseconds: 200),
        pageBuilder: (rctx, __, ___) => family
            // 家庭从左边推进来，所以「推回去」是向左滑；工具箱反过来。
            ? SwipeBack(
                dir: -1,
                child: Theme(
                  // 这一页是「侧页」，AppBar 上多了一个返回箭头，右角还挤着
                  // 三个按钮。窄一点的手机上（360dp）默认按钮内边距会顶到
                  // 标题，这里收一收——只是这一页，别处不受影响。
                  data: Theme.of(rctx).copyWith(
                    textButtonTheme: TextButtonThemeData(
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        minimumSize: const Size(0, 32),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        visualDensity: VisualDensity.compact,
                        textStyle: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ),
                  child: FamilyPage(db: db),
                ),
              )
            : toolbox
                ? SwipeBack(dir: 1, child: ToolboxPage(db: db))
                : SwipeBack(
                    dir: 1,
                    child: TodayPage(db: db, mode: 'focus'),
                  ),
        transitionsBuilder: (_, anim, __, child) {
          final t = CurvedAnimation(
            parent: anim,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeInCubic,
          );
          final begin = family
              ? const Offset(-1, 0)
              : toolbox
                  ? const Offset(1, 0)
                  : const Offset(0, 1);
          return SlideTransition(
            position: Tween(begin: begin, end: Offset.zero).animate(t),
            child: child,
          );
        },
      ));
      // 在家庭页动能动到事件（比如新建了一条），回来得重排一次推荐。
      if (family && mounted) setState(() => _cultureTick++);
    } finally {
      _sideBusy = false;
      sidePageOpen = false;
    }
  }

  void _go(String tab) {
    if (tab == NavIntent.kReflect) {
      unawaited(_openReflectTarget(const NavIntent(NavIntent.kReflect)));
      return;
    }
    final i = NavIntent.tabs.indexOf(tab);
    if (i < 0) return;
    setState(() {
      _idx = i;
      _navArg = null;
      if (tab == NavIntent.kEmpire) _empireTick++;
      if (tab == NavIntent.kCulture) _cultureTick++;
    });
    // 去文化时顺手查一次剪贴板：人可能刚在别的 App 复制完就划过来。
    if (tab == NavIntent.kCulture) _clip?.checkNow();
  }

  /// 每次深链递增。目标页用它判断「是又来了一次」，而不是上一次的残留。
  int _navTick = 0;

  /// 「去某一块做」推上来的子页用的计数。和 _navTick 分开：
  /// 子页关掉不该把主页面上的深链状态推进一格。
  int _peekTick = 0;

  /// 执行页里那一步要去别的模块做。
  ///
  /// 这里不切 tab，而是把模块页推成一个子页：执行页留在下面，
  /// 退回来时还停在第几步——切 tab 的话执行页会被顶掉，等于重来。
  Future<void> _openPeek(BuildContext context, NavIntent it,
      {required String step}) async {
    final db = await AppDatabase.instance.database;
    if (!context.mounted) return;
    _peekTick++;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => ModulePeekPage(
        step: step,
        where: describeGo(it.encode()),
        child: _peekPage(it, db, _peekTick),
      ),
    ));
  }

  /// 深链里「看昨天」的编码：arg 为 'y' 或 'y:...' 时返回 -1。
  int _dayOffsetOf(String? arg) {
    final raw = '${arg ?? ''}';
    if (raw == 'y' || raw.startsWith('y:')) return -1;
    return 0;
  }

  Widget _peekPage(NavIntent it, Database db, int tick) {
    switch (it.tab) {
      case NavIntent.kRoutine:
        return TodayPage(
          db: db,
          mode: 'routine',
          dayOffset: _dayOffsetOf(it.arg),
          intentTick: tick,
        );
      case NavIntent.kFocusExec:
        return TodayPage(
          db: db,
          mode: 'focus',
          dayOffset: _dayOffsetOf(it.arg),
          intentTick: tick,
        );
      case NavIntent.kToday:
        // 旧版「今日」深链（today / today:focus / today:y:focus）。
        // 今日已拆成常规执行 + 聚焦执行，这里按子板块映射过去。
        final raw = '${it.arg ?? ''}';
        var sec = raw;
        if (raw == 'y') {
          sec = '';
        } else if (raw.startsWith('y:')) {
          sec = raw.substring(2);
        }
        return TodayPage(
          db: db,
          mode: sec == 'focus' ? 'focus' : 'routine',
          dayOffset: _dayOffsetOf(raw),
          intentTick: tick,
        );
      case NavIntent.kSearch:
        return SearchPage(db: db, initialQuery: it.arg, intentTick: tick);
      case NavIntent.kFamily:
        return FamilyPage(db: db, initialMemberId: it.arg, intentTick: tick);
      case NavIntent.kEmpire:
        return EmpirePage(db: db, reloadToken: tick);
      case NavIntent.kPlan:
        return PlanPage(db: db);
      case NavIntent.kCulture:
        // 文化下面两块：素材库是原料，文化事件是脚本。
        if (it.arg == 'routines') {
          return RoutineListPage(db: db, domain: kDomCulture);
        }
        if (it.arg == 'shelf') return CultureShelfPage(db: db);
        return CultureHubPage(db: db);
      case NavIntent.kMedical:
        return MedicalPage(db: db, initialTab: it.arg, intentTick: tick);
      case NavIntent.kReflect:
        return ReflectPage(db: db, initialTab: switch (it.arg) {
          'ask' => 0,
          'experiments' => 2,
          _ => 1,
        });
    }
    return const SizedBox.shrink();
  }

  ClipboardIntakeWatcher? _clip;
  ParsedShare? _pending;
  bool _intakeOpen = false;
  Timer? _pendingTimer;

  StreamSubscription<String>? _nativeSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _clip = ClipboardIntakeWatcher(db: widget.db, onFound: _onShareFound);
    _clip!.start();
    _wireNative();
    _wireQuick();
    EventReminders.channel.setMethodCallHandler((call) async {
      if (call.method == 'openedStep') _readOpenedStep();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _readOpenedStep();
    });
    navIntent.addListener(_onNavIntent);
    // 执行页的「去」要用它推子页。各模块页在这个文件里，只能反过来挂。
    openModulePeek = _openPeek;
    // 全局手势层识别到滑动，调这里盖侧页（家庭/工具箱/聚焦执行）。
    openSidePage = _openSidePage;
  }

  bool _openingStep = false;

  /// 步骤计时到点，原生侧直接把 App 拉到前台：落回那次执行页；页面已不在栈上，
  /// 就按原事件和步骤重新打开执行页，并把「时间到」显示出来。
  Future<void> _readOpenedStep() async {
    if (!mounted || _openingStep) return;
    _openingStep = true;
    try {
      while (mounted) {
        final target = await EventReminders.takeOpenedStep();
        if (target == null || !mounted) break;
        final rid = (target['routineId'] as num?)?.toInt() ?? 0;
        if (rid <= 0) break;
        final runId = (target['runId'] as num?)?.toInt() ?? 0;
        final stepIndex = (target['stepIndex'] as num?)?.toInt() ?? 0;
        final quick = target['quick'] == true;
        final Database db = await AppDatabase.instance.database;
        if (!mounted) break;
        await openStepTimerTarget(context, db, rid,
            stepIndex: stepIndex, quick: quick, runId: runId);
      }
    } on MissingPluginException {
      // Desktop and widget tests have no Android reminder channel.
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('无法回到刚才的步骤')),
        );
      }
    } finally {
      _openingStep = false;
    }
  }

  /// 工具箱小窗里长按「改这一条」：带着 id 回来，直接进那一条的编辑页。
  Future<void> _wireQuick() async {
    QuickEntry.bind(
      onEditTool: (id) {
        if (mounted) _openToolEditor(id);
      },
      onGoTarget: _handleGoTarget,
    );
    final toolId = await QuickEntry.getInitialEditTool();
    if (toolId > 0 && mounted) await _openToolEditor(toolId);
    final goTarget = await QuickEntry.getInitialGoTarget();
    if (goTarget.isNotEmpty && mounted) _handleGoTarget(goTarget);
  }

  /// 工具球里点了「去某处」：回 App 后落到对应位置。
  /// toolbox 走侧页滑出；其它 target 沿用工具条那套 NavIntent。
  void _handleGoTarget(String raw) {
    final target = raw.trim();
    if (target.isEmpty) return;
    if (target == 'toolbox') {
      final op = openSidePage;
      if (op != null) unawaited(op('toolbox'));
      return;
    }
    final it = NavIntent.parse(target);
    if (it != null) requestNav(it);
  }

  /// 从工具球的小窗回来改某一条。
  ///
  /// 只传了 id：routine 名和归属都现查一次。查不到就静默算了——
  /// 人可能刚在别处把那条删了，弹个错只会更糊涂。
  Future<void> _openToolEditor(int toolId) async {
    try {
      final rows = await widget.db.query('routine_tools',
          columns: ['routine_id'],
          where: 'id = ?',
          whereArgs: [toolId],
          limit: 1);
      if (rows.isEmpty) return;
      final rid = (rows.first['routine_id'] as num?)?.toInt() ?? 0;
      if (rid <= 0) return;
      final rr = await widget.db.query('routines',
          columns: ['name'], where: 'id = ?', whereArgs: [rid], limit: 1);
      if (rr.isEmpty || !mounted) return;
      await Navigator.of(context, rootNavigator: true).push(MaterialPageRoute(
        builder: (_) => RoutineToolsPage(
          db: widget.db,
          routineId: rid,
          routineName: '${rr.first['name'] ?? ''}',
          openToolId: toolId,
        ),
      ));
    } catch (_) {}
  }

  void _onNavIntent() {
    final it = navIntent.value;
    if (it == null || !mounted) return;
    navIntent.value = null;
    if (it.tab == NavIntent.kReflect) {
      unawaited(_openReflectTarget(it));
      return;
    }
    final i = NavIntent.tabs.indexOf(it.tab);
    if (i < 0) return;
    setState(() {
      _idx = i;
      _navArg = it.arg;
      _navTick++;
      if (it.tab == NavIntent.kEmpire) _empireTick++;
      if (it.tab == NavIntent.kCulture) _cultureTick++;
    });
  }

  Future<void> _openReflectTarget(NavIntent intent) async {
    final Database db = await AppDatabase.instance.database;
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => _peekPage(intent, db, ++_peekTick),
    ));
  }

  /// 两条路一起用：
  ///   - 原生无障碍服务：复制那一刻就弹悬浮窗，点「整理」把链接带进 App；
  ///   - Flutter 侧前台读取：没开无障碍权限时的兜底（切回 App 时读一次）。
  Future<void> _wireNative() async {
    // 冷启动：悬浮窗点「整理」带进来的链接。
    try {
      final initial = await NativeClip.getInitial();
      if (initial.isNotEmpty) {
        final share = parseShareText(initial);
        if (!share.isEmpty) _onShareFound(share);
      }
    } catch (_) {}
    // 运行中：服务读到新链接时推过来。
    try {
      _nativeSub = NativeClip.events.listen((text) {
        if (text.isEmpty) return;
        final share = parseShareText(text);
        if (!share.isEmpty) _onShareFound(share);
      });
    } catch (_) {}
    // 盲弹（系统不让服务读剪贴板）时，正文要等 Activity 拿到焦点才读到，
    // 这个时间点可能晚于上面的 getInitial，所以补取一次。
    Future.delayed(const Duration(milliseconds: 700), () async {
      if (!mounted) return;
      final late = await NativeClip.getInitial();
      if (late.isEmpty) return;
      final share = parseShareText(late);
      if (!share.isEmpty) _onShareFound(share);
    });
  }

  @override
  void dispose() {
    navIntent.removeListener(_onNavIntent);
    EventReminders.channel.setMethodCallHandler(null);
    if (openModulePeek == _openPeek) openModulePeek = null;
    if (openSidePage == _openSidePage) openSidePage = null;
    sidePageOpen = false;
    WidgetsBinding.instance.removeObserver(this);
    _pendingTimer?.cancel();
    _nativeSub?.cancel();
    _clip?.stop();
    super.dispose();
  }

  /// 后台待了多久。用来判断「回来时还要不要停在原来那一页」。
  DateTime? _leftAt;

  /// 只在前台轮询：后台读剪贴板既没意义，也会被系统拦。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      final left = _leftAt;
      _leftAt = null;
      // 离开半小时以上再回来，退出所有子页面，落回「现在」。
      //
      // 为什么需要这条：从图标或最近任务进来时，Android 会把上次的任务栈原样
      // 恢复，于是人看到的是「停在某个事件第 3 步」——既不像首页，也不知道
      // 该往前还是往后。执行页不记忆步骤（_idx 每次从 0 开始），能停在半路
      // 只可能是页面还在栈上。短时间切出去（看一眼微信）仍然保留现场。
      if (left != null &&
          DateTime.now().difference(left).inMinutes >= 30 &&
          mounted &&
          Navigator.of(context, rootNavigator: true).canPop()) {
        unawaited(_pauseAndReturnHome());
      }
      _clip?.start();
      _clip?.checkNow();
      _readOpenedStep();
      // 从外部 App 回来了：球该收了，改由底部那条工具条接手。
      OverlayBubble.hide();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      // inactive 会频繁触发（下拉通知栏、来电横幅），只记第一次，
      // 否则每次都被重置成「刚离开」，30 分钟永远攒不满。
      _leftAt ??= DateTime.now();
      _clip?.stop();
    }
  }

  /// 离开 30 分钟自动回「现在」：回之前先把正在执行的 run 记为 paused，
  /// 这样首页首屏给的是「继续」，而不是把现场丢掉。
  Future<void> _pauseAndReturnHome() async {
    try {
      final db = await AppDatabase.instance.database;
      await RoutineDb.pauseUnfinishedRuns(db);
    } catch (_) {}
    if (!mounted) return;
    Navigator.of(context, rootNavigator: true).popUntil((r) => r.isFirst);
    if (mounted) setState(() => _idx = 0);
  }

  void _onShareFound(ParsedShare share) {
    if (!mounted || _intakeOpen) return;
    _pendingTimer?.cancel();
    setState(() => _pending = share);
    _pendingTimer = Timer(const Duration(seconds: 18), () {
      if (mounted && _pending?.url == share.url) setState(() => _pending = null);
    });
  }

  Future<void> _dismissPending() async {
    final share = _pending;
    _pendingTimer?.cancel();
    setState(() => _pending = null);
    if (share != null) await CultureDb.addSeenUrl(widget.db, share.url);
  }

  Future<void> _muteClip() async {
    await CultureDb.setClipEnabled(widget.db, false);
    _pendingTimer?.cancel();
    if (!mounted) return;
    setState(() => _pending = null);
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text('已关闭剪贴板自动识别，可在「素材库」右上角菜单重新打开',
          style: TextStyle(fontSize: 12.5)),
      duration: Duration(seconds: 3),
    ));
  }

  Future<void> _importPending() async {
    final share = _pending;
    if (share == null || _intakeOpen) return;
    _intakeOpen = true;
    _pendingTimer?.cancel();
    setState(() => _pending = null);
    try {
      final db = await AppDatabase.instance.database;
      // 导入只认科技树上的库：先收敛一次，别再让内容落进「其他」。
      try {
        await syncLibrariesToTechTree(db);
      } catch (_) {}
      final libs = await db.query('culture_libraries',
          where: 'hidden = 0', orderBy: 'sort_order ASC, id ASC');
      if (libs.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('规划里还没有「科技树」节点，先建好再引进',
                style: TextStyle(fontSize: 12.5)),
            duration: Duration(seconds: 3),
          ));
        }
        return;
      }
      final grades = await db.query('culture_grades',
          orderBy: 'sort_order ASC, tier ASC, id ASC');
      final batteryRaw =
          await AppDatabase.getUiState(db, 'medical_battery_now');
      if (!mounted) return;
      final ok = await showModalBottomSheet<bool>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (_) => ContentIntakeSheet(
          db: db,
          share: share,
          libs: libs,
          grades: grades,
          battery: int.tryParse('${batteryRaw ?? ''}'.trim()),
        ),
      );
      _clip?.remember(share.url);
      if (ok == true && mounted) {
        setState(() {
          _idx = NavIntent.tabs.indexOf(NavIntent.kCulture); // 文化（素材库 / 事件管理）
          _cultureTick++;
        });
      }
    } finally {
      _intakeOpen = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: AppDatabase.instance.database,
      builder: (ctx, snap) {
        final activeDb = (snap.data as Database?) ?? widget.db;
        // V5.7 的顺序：先回答「现在干什么」，其余按「记录 / 找东西 / 人 / 战略 / 规划 / 原料 / 急救」排。
        final pages = [
          CulturePage(
            db: activeDb,
            reloadToken: _cultureTick,
            onOpenMenu: _openModules,
          ),
          TodayPage(db: activeDb, mode: 'routine', intentTick: _navTick),
          TodayPage(db: activeDb, mode: 'focus', intentTick: _navTick),
          SearchPage(db: activeDb, initialQuery: _navArg, intentTick: _navTick),
          FamilyPage(db: activeDb, initialMemberId: _navArg, intentTick: _navTick),
          EmpirePage(db: activeDb, reloadToken: _empireTick),
          PlanPage(db: activeDb),
          CultureHubPage(db: activeDb),
          MedicalPage(db: activeDb, initialTab: _navArg, intentTick: _navTick),
        ];
        // 底栏没了，返回键得有个去处：不在「现在」就回「现在」，
        // 在「现在」才退出 App。否则从「家庭」按一下就直接退出。
        return PopScope(
          canPop: _idx == 0,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            _go(NavIntent.kNow);
          },
          child: Scaffold(
            key: _scaffoldKey,
            // 左边还留着抽屉（左手拇指顺手）。右边不再挂抽屉：
            // 右滑是「整页推进来」，不是拉开一层半透明的。
            drawer: ModulesDrawer(
              db: activeDb,
              current: NavIntent.tabs[_idx],
              onPick: _go,
            ),
            // 左右滑、双指上滑的全局手势已经挪到 MaterialApp.builder 的
            // GlobalSwipeLayer 里（任何界面都生效），这里只放页面堆叠。
            body: Stack(children: [
              pages[_idx],
              if (_pending != null)
                Positioned(
                  left: 10,
                  right: 10,
                  top: MediaQuery.of(context).padding.top + 56,
                  child: IntakeBanner(
                    share: _pending!,
                    onImport: _importPending,
                    onDismiss: _dismissPending,
                    onMute: _muteClip,
                  ),
                ),
              // 正在做的那件事的配件。它在 tab 之外，所以切到「家庭」查完东西，
              // 工具还在手边，不用退回执行页重走一遍。
              //
              // 「现在」页不挂：那一页底边就是「开始」按钮，40 高的工具条会把它压住。
              // 卡面里本来就有同一批工具，没必要在那儿再来一条。
              if (_idx != 0)
                Positioned(
                  left: 10,
                  right: 10,
                  bottom: 8,
                  child: RoutineToolBar(db: activeDb),
                ),
            ]),
          ),
        );
      },
    );
  }

}

class TodayPage extends StatefulWidget {
  final Database db;

  /// 拆成两个一级模块后，用 mode 区分：
  /// 'routine' = 常规执行（日程打卡），'focus' = 聚焦执行（战略聚焦）。
  final String mode;

  /// 深链：summary / status / focus / schedule。
  /// 事件里挂「去今天的战略聚焦」，跳过来时只展开那一块，其余收起来——
  /// 一屏四块，不折叠的话跳过来还要自己找。
  final String? section;

  /// 0 = 今天，-1 = 昨天。事件步骤里「去今日」可以指定看昨天，
  /// 补昨晚没填的日程、回看漏了什么，都是从这一层进去。
  final int dayOffset;

  final int intentTick;

  const TodayPage({
    super.key,
    required this.db,
    this.mode = 'routine',
    this.section,
    this.dayOffset = 0,
    this.intentTick = 0,
  });
  @override
  State createState() => _TodayPageState();
}

class _TodayPageState extends State<TodayPage> {
  String _date = DateFormat('yyyy-MM-dd').format(DateTime.now());
  final Map _expandedPhoto = {};
  final Set _collapsedStatusIds = {};
  final Set _collapsedSchedParents = {};
  bool _foldSummary = false;
  bool _foldStatusSection = false;
  bool _foldSchedSection = false;
  bool _foldFocusSection = false;
  bool _uiLoaded = false;
  Future? _loadingFuture;
  String? _loadingDate;
  List _sectionOrder = ['summary', 'status', 'focus', 'schedule'];

  int? _hoverSchedTargetId;
  String? _hoverSchedZone;

  String get _today => DateFormat('yyyy-MM-dd').format(DateTime.now());

  String get _yesterday => DateFormat('yyyy-MM-dd')
      .format(DateTime.now().subtract(const Duration(days: 1)));

  @override
  void initState() {
    super.initState();
    if (widget.dayOffset != 0) {
      _date = DateFormat('yyyy-MM-dd')
          .format(DateTime.now().add(Duration(days: widget.dayOffset)));
    }
    _focusSection(widget.section);
    _restoreTodayUiState();
  }

  @override
  void didUpdateWidget(covariant TodayPage old) {
    super.didUpdateWidget(old);
    if (old.intentTick != widget.intentTick) {
      if (old.dayOffset != widget.dayOffset) {
        _date = DateFormat('yyyy-MM-dd')
            .format(DateTime.now().add(Duration(days: widget.dayOffset)));
      }
      setState(() => _focusSection(widget.section));
      _saveTodayUiState();
    }
  }

  /// 只留一块展开。section 为空时什么也不做（保留用户自己的折叠偏好）。
  void _focusSection(String? s) {
    if (s == null || s.isEmpty) return;
    _foldSummary = s != 'summary';
    _foldStatusSection = s != 'status';
    _foldFocusSection = s != 'focus';
    _foldSchedSection = s != 'schedule';
  }

  Future _restoreTodayUiState() async {
    final raw = await AppDatabase.getUiState(widget.db, 'today_ui_state');
    if (raw != null && (raw as String).isNotEmpty) {
      try {
        final map = jsonDecode(raw) as Map;
        // 深链过来时以「展开哪一块」为准，别被上次存下的折叠偏好盖掉。
        if (widget.section == null || widget.section!.isEmpty) {
          _foldSummary = map['foldSummary'] == true;
          _foldStatusSection = map['foldStatusSection'] == true;
          _foldSchedSection = map['foldSchedSection'] == true;
          _foldFocusSection = map['foldFocusSection'] == true;
        }
        if (map['sectionOrder'] is List) {
          final loadedOrder = (map['sectionOrder'] as List).map((e) => '$e').toList();
          for (final k in ['summary', 'status', 'focus', 'schedule']) {
            if (!loadedOrder.contains(k)) loadedOrder.add(k);
          }
          _sectionOrder = loadedOrder;
        }
        _collapsedStatusIds
          ..clear()
          ..addAll(((map['collapsedStatusIds'] as List?) ?? []).map((e) => int.parse('$e')));
        _collapsedSchedParents
          ..clear()
          ..addAll(((map['collapsedSchedParents'] as List?) ?? []).map((e) => int.parse('$e')));
      } catch (_) {}
    }
    if (mounted) setState(() => _uiLoaded = true);
    return null;
  }

  Future _saveTodayUiState() async {
    final data = jsonEncode({
      'foldSummary': _foldSummary,
      'foldStatusSection': _foldStatusSection,
      'foldSchedSection': _foldSchedSection,
      'foldFocusSection': _foldFocusSection,
      'sectionOrder': _sectionOrder,
      'collapsedStatusIds': _collapsedStatusIds.toList(),
      'collapsedSchedParents': _collapsedSchedParents.toList(),
    });
    await AppDatabase.setUiState(widget.db, 'today_ui_state', data);
    return null;
  }

  /// FutureBuilder 每次 build 都会调一次 _load；以前是各跑各的，几条并发同时
  /// 判断「昨天这条还没顺延」就各插一条，于是同一条聚焦会重复出现。
  /// 同一日期的加载在飞时复用同一个 Future，顺延逻辑再也不会并发执行。
  Future _load() {
    final cached = _loadingFuture;
    if (cached != null && _loadingDate == _date) return cached;
    late Future f;
    void clear() {
      if (identical(_loadingFuture, f)) {
        _loadingFuture = null;
        _loadingDate = null;
      }
    }

    f = _loadInner();
    _loadingFuture = f;
    _loadingDate = _date;
    f.then((_) => clear(), onError: (Object e, StackTrace s) => clear());
    return f;
  }

  Future _loadInner() async {
    final date = _date;
    if (!_uiLoaded) await _restoreTodayUiState();
    final Database db = await AppDatabase.instance.database;
    final items = List.from(
      await db.query('status_items', orderBy: 'sort_order ASC, id ASC'),
    );
    final Map disp = {};
    final appDir = await getApplicationDocumentsDirectory();

    for (final rawIt in items) {
      final it = rawIt as Map;
      final id = it['id'] as int, type = it['type'] as String;
      final allowInherit = (it['allow_inherit'] as int? ?? 1) == 1;

      final todayRecs = await db.query('status_records', where: 'item_id = ? AND date = ?', whereArgs: [id, date]);
      if (todayRecs.isNotEmpty) {
        final r = todayRecs.first;
        final imgs = await db.query('status_images', where: 'record_id = ?', whereArgs: [r['id']], orderBy: 'sort_order ASC');
        disp[id] = {
          'recordId': r['id'],
          'value': r['value'],
          'images': imgs.map((i) => p.join(appDir.path, i['file_path'] as String)).toList(),
          'isInherited': false,
          'recordedAt': '${r['recorded_at'] ?? ''}',
        };
      } else if (type != 'image' && allowInherit) {
        final prev = await db.query(
          'status_records',
          where: 'item_id = ? AND date \x3c ? AND value != ""',
          whereArgs: [id, date],
          orderBy: 'date DESC',
          limit: 1,
        );
        if (prev.isNotEmpty) {
          disp[id] = {
            'recordId': null,
            'value': prev.first['value'],
            'images': [],
            'isInherited': true,
            'inheritedFrom': prev.first['date'],
          };
        }
      }
    }
    final scheds = List.from(
      await db.query('schedule_items', orderBy: 'sort_order ASC, id ASC'),
    );
    final Map doneMap = {};
    for (final rawS in scheds) {
      final s = rawS as Map;
      final sid = s['id'] as int;
      final r = await db.query('schedule_records', where: 'item_id = ? AND date = ?', whereArgs: [sid, date]);
      doneMap[sid] = r.isNotEmpty && (r.first['done'] as int) == 1;
    }
    // 未完成的战略聚焦顺延到今天：复制今日副本，历史原记录保留并标记已顺延，
    // 这样查看前一天仍能看到并修改，且不会每天重复复制。
    if (date == _today) {
      await FocusBoardDb.carryOver(db, date);
    }
    final focusRows = await FocusBoardDb.tasks(db, date);
    final dimensions = await FocusBoardDb.catalog(db);
    final focusSignal = await AppDatabase.refreshFocusSignals(db, date);
    return {'items': items, 'disp': disp, 'scheds': scheds, 'done': doneMap,
            'focus': focusRows, 'dimensions': dimensions, 'signal': focusSignal};
  }

  List _splitColumns(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return [];
    if (trimmed.contains('\n')) {
      return trimmed.split('\n').map((s) => s.replaceFirst(RegExp(r'^[◦•\-\*]\s*'), '').trim()).where((s) => s.isNotEmpty).toList();
    }
    if (trimmed.contains('|')) {
      return trimmed.split('|').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
    }
    if (trimmed.contains('◦') || trimmed.contains('•')) {
      return trimmed.split(RegExp(r'[◦•]')).map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
    }
    if (trimmed.contains('；') || trimmed.contains(';')) {
      return trimmed.split(RegExp(r'[；;]')).map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
    }
    if (trimmed.contains('。')) {
      final parts = trimmed.split('。').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
      if (parts.length >= 2) return parts;
    }
    return [trimmed];
  }

  String _unescapeXml(String s) {
    return s
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '\x3c')
        .replaceAll('&gt;', '\x3e')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'");
  }

  Future _ensureStatusItem(String name, String type) async {
    final Database db = await AppDatabase.instance.database;
    final existing = await db.query('status_items', where: 'name = ?', whereArgs: [name]);
    if (existing.isNotEmpty) return existing.first['id'] as int;
    // 旧的「AI 深度异状分析」条目直接改名沿用，避免每日状态里留两条重复
    if (name == '反思') {
      final oldAi = await db.query('status_items',
          where: 'name IN (?, ?)', whereArgs: ['AI 深度异状分析', 'AI深度异状分析']);
      if (oldAi.isNotEmpty) {
        await db.update('status_items', {'name': '反思'},
            where: 'id = ?', whereArgs: [oldAi.first['id'] as int]);
        return oldAi.first['id'] as int;
      }
    }
    if (name == '状态与异状' || name == '状态和异状') {
      final alt = await db.query('status_items', where: 'name IN (?, ?)', whereArgs: ['状态与异状', '状态和异状']);
      if (alt.isNotEmpty) return alt.first['id'] as int;
    }
    final all = await db.query('status_items');
    return await db.insert('status_items', {
      'name': name,
      'type': type,
      'allow_inherit': 1,
      'sort_order': all.length,
    });
  }

  bool _isSchedDescendant(int dragId, int targetId, List all) {
    if (dragId == targetId) return true;
    int? cur = targetId;
    final Set visited = {};
    while (cur != null && !visited.contains(cur)) {
      visited.add(cur);
      if (cur == dragId) return true;
      final row = all.where((m) => (m as Map)['id'] == cur).firstOrNull as Map?;
      cur = row?['parent_id'] as int?;
    }
    return false;
  }

  Future _handleScheduleDrop({
    required int dragId,
    required int targetId,
    required String zone,
    required List allScheds,
  }) async {
    if (_isSchedDescendant(dragId, targetId, allScheds)) return null;
    final Database db = await AppDatabase.instance.database;
    final target = allScheds.firstWhere((m) => (m as Map)['id'] == targetId) as Map;

    if (zone == 'inside') {
      final siblings = allScheds.where((m) => (m as Map)['parent_id'] == targetId && m['id'] != dragId).toList();
      await db.update(
        'schedule_items',
        {'parent_id': targetId, 'sort_order': siblings.length},
        where: 'id = ?',
        whereArgs: [dragId],
      );
      _collapsedSchedParents.remove(targetId);
      await _saveTodayUiState();
    } else {
      final newParentId = target['parent_id'] as int?;
      final siblings = allScheds.where((m) => (m as Map)['parent_id'] == newParentId && m['id'] != dragId).toList();
      final tIdx = siblings.indexWhere((m) => (m as Map)['id'] == targetId);
      final insertIdx = zone == 'up' ? math.max(0, tIdx) : math.min(siblings.length, tIdx + 1);

      final dragMap = allScheds.firstWhere((m) => (m as Map)['id'] == dragId);
      siblings.insert(insertIdx, dragMap);

      for (int i = 0; i != siblings.length; i++) {
        await db.update(
          'schedule_items',
          {'parent_id': newParentId, 'sort_order': i},
          where: 'id = ?',
          whereArgs: [(siblings[i] as Map)['id']],
        );
      }
    }
    if (mounted) setState(() {});
    return null;
  }

  Future _toggleScheduleCheckbox(
    int sid,
    bool targetDone,
    List allScheds,
    Map doneMap,
  ) async {
    final Database db = await AppDatabase.instance.database;
    List childrenOf(int pid) =>
        allScheds.where((s) => (s as Map)['parent_id'] == pid).toList();

    doneMap[sid] = targetDone;
    await db.insert(
      'schedule_records',
      {'item_id': sid, 'date': _date, 'done': targetDone ? 1 : 0},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );

    Future cascadeDown(int pId, bool d) async {
      for (final rawSub in childrenOf(pId)) {
        final sub = rawSub as Map;
        final subId = sub['id'] as int;
        doneMap[subId] = d;
        await db.insert(
          'schedule_records',
          {'item_id': subId, 'date': _date, 'done': d ? 1 : 0},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        await cascadeDown(subId, d);
      }
      return null;
    }

    await cascadeDown(sid, targetDone);

    final currentItem = allScheds.where((s) => (s as Map)['id'] == sid).firstOrNull as Map?;
    int? pId = currentItem?['parent_id'] as int?;
    final Set visited = {};
    while (pId != null && !visited.contains(pId)) {
      visited.add(pId);
      final siblings = childrenOf(pId);
      if (siblings.isNotEmpty) {
        final allSiblingsDone = siblings.every((c) => doneMap[(c as Map)['id'] as int] == true);
        doneMap[pId] = allSiblingsDone;
        await db.insert(
          'schedule_records',
          {'item_id': pId, 'date': _date, 'done': allSiblingsDone ? 1 : 0},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      final parentItem = allScheds.where((s) => (s as Map)['id'] == pId).firstOrNull as Map?;
      pId = parentItem?['parent_id'] as int?;
    }

    if (mounted) setState(() {});
    return null;
  }

  /// V6.15：AI 反思不再是「把一段长文写进状态字段」，而是打开复盘页：
  /// 读事实清单 → 生成判断卡与一个实验 → 结果落 reflection_notes。
  Future _openDeepSeekAnalyzerSheet(String summaryText, List focusRows) async {
    await openReflectPage(context, db: widget.db, date: _date, initialTab: 1);
    if (mounted) setState(() {});
  }

  Future _importDailyDocx() async {
    try {
      final res = await FilePicker.platform.pickFiles(type: FileType.any);
      if (res == null || res.files.single.path == null) return null;
      final db = await AppDatabase.instance.database;
      final filePath = res.files.single.path!;
      final bytes = await File(filePath).readAsBytes();
      final archive = ZipDecoder().decodeBytes(bytes);

      ArchiveFile? docXmlFile;
      ArchiveFile? relsXmlFile;
      final Map mediaFiles = {};

      for (final f in archive) {
        if (!f.isFile) continue;
        if (f.name == 'word/document.xml') {
          docXmlFile = f;
        } else if (f.name == 'word/_rels/document.xml.rels') {
          relsXmlFile = f;
        } else if (f.name.startsWith('word/media/')) {
          mediaFiles[f.name] = f;
        }
      }

      if (docXmlFile == null) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('未识别到标准 Word 结构')));
        return null;
      }

      final Map relMap = {};
      if (relsXmlFile != null) {
        final List relsBytes = relsXmlFile.content as List;
        final relsXml = utf8.decode(relsBytes.cast(), allowMalformed: true);
        final relMatches = RegExp(r'\x3cRelationship\b[^\x3e]*\x3e').allMatches(relsXml);
        for (final m in relMatches) {
          final tag = m.group(0)!;
          final idM = RegExp(r'Id="([^"]+)"').firstMatch(tag);
          final targetM = RegExp(r'Target="([^"]+)"').firstMatch(tag);
          if (idM != null && targetM != null) {
            var target = targetM.group(1)!;
            if (target.startsWith('/')) {
              target = target.substring(1);
            } else if (!target.startsWith('word/')) {
              target = 'word/$target';
            }
            relMap[idM.group(1)!] = target;
          }
        }
      }

      final List docBytes = docXmlFile.content as List;
      final docXml = utf8.decode(docBytes.cast(), allowMalformed: true);
      final pMatches = RegExp(r'\x3cw:p\b[^\x3e]*\x3e([\s\S]*?)\x3c\/w:p\x3e').allMatches(docXml);

      String currentDate = _date;
      String? lastimportedDate;
      String? currentField;
      final Map dateTextData = {};
      final Map dateImages = {};

      void addTextLine(String dateKey, String fieldName, String val) {
        final v = val.trim();
        if (v.isEmpty) return;
        dateTextData.putIfAbsent(dateKey, () => {});
        (dateTextData[dateKey] as Map).putIfAbsent(fieldName, () => []);
        ((dateTextData[dateKey] as Map)[fieldName] as List).add(v);
      }

      final dateHeaderRegex = RegExp(r'^【\s*(?:(\d{4})\s*年\s*)?(\d{1,2})\s*月\s*(\d{1,2})\s*[日号]\s*】');
      final topFields = ['基础数据', '核心目标', '饮食记录', '打卡进度', '状态与异状', '状态和异状', 'AI 深度异状分析', 'AI深度异状分析', '反思', '复盘与分析', '今日总结'];

      for (final pm in pMatches) {
        final pXml = pm.group(1)!;
        final tMatches = RegExp(r'\x3cw:t(?:\s[^\x3e]*)?\x3e([\s\S]*?)\x3c\/w:t\x3e').allMatches(pXml);
        final rawText = _unescapeXml(tMatches.map((m) => m.group(1)!).join('')).trim();

        final blipMatches = RegExp(r'r:(?:embed|id)="([^"]+)"').allMatches(pXml);
        for (final bm in blipMatches) {
          final rId = bm.group(1)!;
          final mediaPath = relMap[rId];
          if (mediaPath != null && mediaFiles.containsKey(mediaPath)) {
            dateImages.putIfAbsent(currentDate, () => []);
            if (!(dateImages[currentDate] as List).contains(mediaPath)) {
              (dateImages[currentDate] as List).add(mediaPath);
            }
          }
        }

        if (rawText.isEmpty || rawText == '每日记录') continue;

        final dm = dateHeaderRegex.firstMatch(rawText);
        if (dm != null) {
          final year = dm.group(1) != null ? int.parse(dm.group(1)!) : DateTime.parse(_date).year;
          final month = int.parse(dm.group(2)!);
          final day = int.parse(dm.group(3)!);
          currentDate = '$year-${month.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}';
          lastimportedDate = currentDate;
          currentField = null;
          continue;
        }

        final cleanLine = rawText.replaceFirst(RegExp(r'^[\u25CF\u2022\u25E6\u25AA\u25A1\u25B6\uF0B7\uF0A7\-\*]+\s*'), '').trim();
        if (cleanLine.isEmpty) continue;

        String? matchedField;
        String remainder = '';
        final colonIdx = cleanLine.indexOf(RegExp(r'[:：]'));
        if (colonIdx >= 1 && colonIdx <= 14) {
          final prefix = cleanLine.substring(0, colonIdx).trim();
          final after = cleanLine.substring(colonIdx + 1).trim();
          final isSubItemPrefix = RegExp(r'^([a-zA-Z]{1,4}[\.、]|早餐|午餐|下午茶|晚餐|夜宵|加餐|上午|下午|晚上|\d+[\.、])').hasMatch(cleanLine);
          if (topFields.contains(prefix) || (!isSubItemPrefix && currentField == null)) {
            matchedField = prefix;
            remainder = after;
          }
        }

        if (matchedField != null) {
          if (matchedField == '基础数据') {
            currentField = null;
            final parts = remainder.split(RegExp(r'[|｜；;]'));
            for (final part in parts) {
              final pTrim = part.trim();
              if (pTrim.isEmpty) continue;
              if (pTrim.contains('体重')) {
                final numM = RegExp(r'(\d+(?:\.\d+)?)').firstMatch(pTrim);
                if (numM != null) addTextLine(currentDate, '体重/kg', numM.group(1)!);
              } else if (pTrim.contains('运动')) {
                final subColon = pTrim.indexOf(RegExp(r'[:：]'));
                final sportVal = subColon >= 0 ? pTrim.substring(subColon + 1).trim() : pTrim.replaceFirst('运动', '').trim();
                addTextLine(currentDate, '运动量', sportVal);
              } else {
                final subColon = pTrim.indexOf(RegExp(r'[:：]'));
                if (subColon >= 1) addTextLine(currentDate, pTrim.substring(0, subColon).trim(), pTrim.substring(subColon + 1).trim());
              }
            }
          } else {
            currentField = matchedField;
            if (remainder.isNotEmpty) addTextLine(currentDate, currentField, remainder);
          }
        } else {
          final targetField = currentField ?? '状态与异状';
          addTextLine(currentDate, targetField, cleanLine);
        }
      }

      int importedDays = 0;
      int importedImgs = 0;
      final Set allDates = {...dateTextData.keys, ...dateImages.keys};
      final appDir = await getApplicationDocumentsDirectory();

      for (final rawDKey in allDates) {
        final dKey = '$rawDKey';
        importedDays++;
        final fieldsMap = (dateTextData[dKey] as Map?) ?? {};
        for (final entry in fieldsMap.entries) {
          final fName = '${entry.key}';
          final fLines = (entry.value as List).map((e) => '$e').toList();
          if (fLines.isEmpty) continue;

          final isNumber = fName.contains('体重') && fLines.length == 1 && double.tryParse(fLines.first) != null;
          final itemId = (await _ensureStatusItem(fName, isNumber ? 'number' : 'text')) as int;
          final joinedVal = fLines.join('\n');

          await db.insert(
            'status_records',
            {
              'item_id': itemId,
              'date': dKey,
              'value': joinedVal,
              'recorded_at': dKey == _date ? DateTime.now().toIso8601String() : '',
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }

        final imgList = (dateImages[dKey] as List?) ?? [];
        if (imgList.isNotEmpty) {
          final imgItemId = (await _ensureStatusItem('今日图片', 'image')) as int;
          await db.insert(
            'status_records',
            {
              'item_id': imgItemId,
              'date': dKey,
              'value': '',
              'recorded_at': dKey == _date ? DateTime.now().toIso8601String() : '',
            },
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
          final recs = await db.query('status_records', where: 'item_id = ? AND date = ?', whereArgs: [imgItemId, dKey]);
          final recId = recs.first['id'] as int;

          final dFolder = dKey.replaceAll('-', '');
          final targetDir = Directory(p.join(appDir.path, 'images', 'status', dFolder));
          if (!await targetDir.exists()) await targetDir.create(recursive: true);

          final existingImgs = await db.query('status_images', where: 'record_id = ?', whereArgs: [recId]);
          int nextSort = existingImgs.length;

          for (final rawMediaKey in imgList) {
            final mediaKey = '$rawMediaKey';
            final archFile = mediaFiles[mediaKey] as ArchiveFile;
            final List fileBytes = archFile.content as List;
            final ext = p.extension(mediaKey).isNotEmpty ? p.extension(mediaKey) : '.jpg';
            final fileName = '${recId}_${nextSort}_${DateTime.now().millisecondsSinceEpoch}$ext';
            final relPath = p.join('images', 'status', dFolder, fileName);
            await File(p.join(appDir.path, relPath)).writeAsBytes(fileBytes.cast());
            await db.insert('status_images', {
              'record_id': recId,
              'file_path': relPath,
              'sort_order': nextSort++,
            });
            importedImgs++;
          }
        }
      }

      if (lastimportedDate != null) _date = lastimportedDate;

      if (!mounted) return null;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('🎉 成功导入 $importedDays 天记录、$importedImgs 张图片！')));
      setState(() {});
    } catch (e) {
      if (!mounted) return null;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('导入 Word 失败：$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool isRoutine = widget.mode == 'routine';
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 54,
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.white,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(isRoutine ? '常规执行' : '聚焦执行',
                style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.bold)),
            const SizedBox(height: 1),
            Text(
                isRoutine
                    ? '无阻力且有大作用的事'
                    : '需要分解阻力的有单次重大或持续收益的事',
                style: const TextStyle(fontSize: 10.5, color: Colors.grey)),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () async {
              final d = await showDatePicker(context: context, initialDate: DateTime.parse(_date), firstDate: DateTime(2020), lastDate: DateTime(2035));
              if (d != null) setState(() => _date = DateFormat('yyyy-MM-dd').format(d));
            },
            child: Row(children: [
              const Icon(Icons.date_range, size: 16),
              const SizedBox(width: 4),
              Text(
                  _date == _today
                      ? '今天'
                      : (_date == _yesterday ? '昨天' : _date),
                  style: const TextStyle(fontSize: 13)),
            ]),
          ),
        ],
      ),
      body: FutureBuilder(
        future: _load(),
        builder: (ctx, snap) {
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          final dataMap = snap.data as Map;
          final scheds = dataMap['scheds'] as List;
          final doneMap = dataMap['done'] as Map;
          final focusRows = dataMap['focus'] as List<FocusRow>;
          final dimensions = dataMap['dimensions'] as List<FocusRow>;
          final focusSignal = dataMap['signal'] as Map;
          final focusDoneCount =
              focusRows.where((f) => f['done'] == 1).length;

          for (final rawS in scheds) {
            final s = rawS as Map;
            final sid = s['id'] as int;
            final ch = scheds.where((c) => (c as Map)['parent_id'] == sid).toList();
            if (ch.isNotEmpty) {
              doneMap[sid] = ch.every((c) => doneMap[(c as Map)['id'] as int] == true);
            }
          }

          final doneCount = doneMap.values.where((v) => v == true).length;

          if (isRoutine) {
            return _buildScheduleModule(scheds, doneMap, doneCount);
          }
          return _buildFocusModule(focusRows, dimensions, focusSignal, focusDoneCount);
        },
      ),
    );
  }

  Widget _buildScheduleModule(List scheds, Map doneMap, int doneCount) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 24),
      children: [
        _buildMajorSectionCard(
          showDragHandle: false,
          accentColor: const Color(0xFF0D9488),
          headerBgColor: const Color(0xFFF0FDFA),
          icon: '✅',
          title: '今日事项 ($doneCount/${scheds.length})',
          isFolded: false,
          onToggleFold: () {},
          actionLabel: '新日程',
          onAction: () => _addOrEditSchedDialog(),
          child: scheds.isEmpty
              ? const Padding(
                  padding: EdgeInsets.all(20),
                  child: Center(child: Text('暂无日程，点击右上角「新日程」添加', style: TextStyle(color: Colors.grey, fontSize: 13))),
                )
              : Padding(
                  padding: const EdgeInsets.fromLTRB(8, 8, 8, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Padding(
                        padding: EdgeInsets.only(left: 4, bottom: 6),
                        child: Text(
                          '💡 长按右侧 ☰ 自由拖动：拖到其他日程中央变为其子日程，拖到上下边缘调序或升为主日程',
                          style: TextStyle(fontSize: 11, color: Color(0xFF64748B)),
                        ),
                      ),
                      _buildScheduleTree(scheds, doneMap),
                    ],
                  ),
                ),
        ),
      ],
    );
  }

  Color _dimensionColor(int id) => focusDimensionColor(id);

  // ---------- 聚焦页状态 ----------
  /// 默认每个维度只露出「可推进的下一步」，这里记着哪些维度被展开。
  final Set<String> _expandedDims = {};
  /// 哪些任务卡被点开显示详情（完成标准、乘数、笔记）。
  final Set<int> _expandedFocus = {};
  /// 每张卡在构建时记下自己的 context，点「等待：xxx」时滚过去。
  final Map<int, BuildContext> _focusContexts = {};
  int? _highlightFocusId;
  Timer? _highlightTimer;
  bool _sortingFocus = false;

  bool _focusDone(FocusRow row) => ((row['done'] as int?) ?? 0) == 1;

  /// 有前置、前置还在、而前置没突破 → 这一条被卡住。
  bool _focusBlocked(FocusRow row) {
    if (row['prerequisite_id'] == null) return false;
    if (row['predecessor_dimension'] == null) return false;
    return row['predecessor_done'] != 1;
  }

  String _focusWaitingName(FocusRow f) => FocusBoardDb.taskName({
        'title': f['predecessor_dimension'],
        'next_step': f['predecessor_step'],
      });

  /// 维度默认露出的一条：第一条未完成且可推进的；
  /// 全被卡住就露第一条未完成的；全部完成则全部露出。
  List<FocusRow> _focusDefaultRows(List<FocusRow> group) {
    final pending = group.where((row) => !_focusDone(row)).toList();
    if (pending.isEmpty) return group;
    final ready = pending.where((row) => !_focusBlocked(row));
    if (ready.isNotEmpty) return [ready.first];
    return [pending.first];
  }

  /// 点「等待：xxx」→ 展开前置任务所在维度、滚到那条并闪一下。
  Future<void> _locatePredecessor(FocusRow row) async {
    final pid = row['prerequisite_id'] as int?;
    if (pid == null) return;
    final db = await AppDatabase.instance.database;
    final found = await db.query(
      'focus_items',
      columns: ['id', 'title'],
      where: 'id = ?',
      whereArgs: [pid],
      limit: 1,
    );
    if (!mounted) return;
    if (found.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('这条前置任务已被删除')));
      return;
    }
    final dim = FocusBoardDb.dimension(found.first['title']);
    setState(() {
      _expandedDims.add(dim);
      _highlightFocusId = pid;
    });
    _highlightTimer?.cancel();
    _highlightTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _highlightFocusId = null);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final ctx = _focusContexts[pid];
      if (ctx == null || !ctx.mounted) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('已展开「$dim」维度，前置任务不在当前屏幕内')),
          );
        }
        return;
      }
      await Scrollable.ensureVisible(
        ctx,
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
        alignment: 0.25,
      );
    });
  }

  Widget _buildFocusModule(List<FocusRow> rows, List<FocusRow> dimensions,
      Map signal, int doneCount) {
    final groups = <String, List<FocusRow>>{};
    for (final row in rows) {
      final name = FocusBoardDb.dimension(row['title']);
      (groups[name] ??= []).add(row);
    }
    final byName = {
      for (final dim in dimensions) dim['name'] as String: dim['id'] as int
    };
    final names = [
      ...byName.keys.where(groups.containsKey),
      ...groups.keys.where((name) => !byName.containsKey(name)),
    ];
    final entries = <FocusBoardEntry>[];
    final expandable = <String, bool>{};
    final hiddenCounts = <String, int>{};
    for (final name in names) {
      final group = groups[name]!;
      final defaults = _focusDefaultRows(group);
      final canExpand = defaults.length < group.length;
      final expanded = canExpand && _expandedDims.contains(name);
      final visible = expanded ? group : defaults;
      expandable[name] = canExpand;
      hiddenCounts[name] = canExpand && !expanded ? group.length - defaults.length : 0;
      entries.add(FocusBoardEntry(name));
      entries.addAll(visible.map((row) => FocusBoardEntry(name, row)));
    }

    final dayMul = (signal['day'] as num?)?.toDouble() ?? 1.0;
    final totalMul = (signal['total'] as num?)?.toDouble() ?? 1.0;
    return ReorderableListView(
      key: ValueKey(_date),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 28),
      buildDefaultDragHandles: false,
      onReorder: (from, to) => _reorderFocus(entries, groups, from, to),
      header: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  _date == _today ? '今日聚焦' : '当日聚焦',
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF0F172A),
                  ),
                ),
              ),
              TextButton.icon(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () => _addOrEditFocusDialog(),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('新聚焦'),
              ),
            ],
          ),
          const SizedBox(height: 4),
          _focusSummary(dayMul, totalMul, doneCount, rows.length),
          if (rows.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 18),
              child: Text(
                '点击「新聚焦」添加第一条任务',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12.5, color: Color(0xFF94A3B8)),
              ),
            ),
        ],
      ),
      children: [
        for (var index = 0; index < entries.length; index++)
          _focusEntry(
            entries[index],
            _dimensionColor(byName[entries[index].dimension] ?? 0),
            index,
            groups[entries[index].dimension]!,
            hiddenCount: hiddenCounts[entries[index].dimension] ?? 0,
            expanded: expandable[entries[index].dimension] == true &&
                _expandedDims.contains(entries[index].dimension),
          ),
      ],
    );
  }

  Widget _focusSummary(double day, double total, int done, int all) {
    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.symmetric(vertical: 11),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Row(children: [
        _focusKv('当日乘数', formatFocusPercent(day)),
        _focusDivider(),
        _focusKv('累计乘数', formatFocusPercent(total)),
        _focusDivider(),
        _focusKv('已突破', '$done/$all'),
      ]),
    );
  }

  Widget _focusDivider() =>
      Container(width: 1, height: 26, color: const Color(0xFFE2E8F0));

  Widget _focusKv(String label, String value) {
    return Expanded(
      child: Column(
        children: [
          Text(label,
              style: const TextStyle(
                  fontSize: 10.5, color: Color(0xFF64748B), letterSpacing: .3)),
          const SizedBox(height: 3),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w700,
              color: Color(0xFF0F172A),
            ),
          ),
        ],
      ),
    );
  }

  Widget _focusEntry(
    FocusBoardEntry entry,
    Color color,
    int index,
    List<FocusRow> group, {
    required int hiddenCount,
    required bool expanded,
  }) {
    final row = entry.task;
    final handle = ReorderableDragStartListener(
      enabled: !_sortingFocus && (row == null || group.length > 1),
      index: index,
      child: Tooltip(
        message: row == null ? '拖动维度' : '拖动组内任务',
        child: const Padding(
          padding: EdgeInsets.all(6),
          child: Icon(Icons.drag_indicator, color: Color(0xFF94A3B8), size: 18),
        ),
      ),
    );
    if (row != null) {
      return KeyedSubtree(
        key: ValueKey(row['id']),
        child: _buildFocusRow(
          row,
          color,
          group.length > 1 && hiddenCount == 0 ? handle : null,
        ),
      );
    }
    final done = group.where(_focusDone).length;
    final canToggle = expanded || hiddenCount > 0;
    return Container(
      key: ValueKey(entry.dimension),
      margin: const EdgeInsets.only(top: 10, bottom: 5),
      padding: const EdgeInsets.only(left: 10, right: 2),
      decoration: BoxDecoration(
        color: Color.alphaBlend(color.withOpacity(.07), Colors.white),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 16,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text.rich(
              TextSpan(children: [
                TextSpan(
                  text: entry.dimension,
                  style: TextStyle(
                    color: color,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                TextSpan(
                  text: ' · $done/${group.length}',
                  style: TextStyle(
                    color: color.withOpacity(.7),
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ]),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (canToggle)
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: color,
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () {
                setState(() {
                  if (expanded) {
                    _expandedDims.remove(entry.dimension);
                  } else {
                    _expandedDims.add(entry.dimension);
                  }
                });
              },
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(expanded ? '收起' : '展开 $hiddenCount 条',
                      style: const TextStyle(fontSize: 11.5)),
                  Icon(expanded ? Icons.expand_less : Icons.expand_more,
                      size: 16),
                ],
              ),
            ),
          handle,
        ],
      ),
    );
  }

  Future<void> _reorderFocus(List<FocusBoardEntry> entries,
      Map<String, List<FocusRow>> groups, int from, int to) async {
    if (_sortingFocus) return;
    if (to > from) to--;
    if (to == from) return;
    final source = entries[from];
    final target = entries[to];
    final date = _date;
    setState(() => _sortingFocus = true);
    try {
      final Database db = await AppDatabase.instance.database;
      if (source.task == null) {
        if (source.dimension != target.dimension) {
          await FocusBoardDb.moveDimension(
              db, source.dimension, target.dimension);
        }
      } else {
        final group = groups[source.dimension]!;
        final groupIds = group.map((row) => row['id'] as int).toList();
        final visibleIds = [
          for (final e in entries)
            if (e.dimension == source.dimension && e.task != null)
              e.task!['id'] as int,
        ];
        final first = entries.indexWhere(
                (e) => e.dimension == source.dimension) +
            1;
        final fromRel = (from - first).clamp(0, visibleIds.length - 1).toInt();
        final toRel = (to - first).clamp(0, visibleIds.length).toInt();
        final moved = visibleIds.removeAt(fromRel);
        visibleIds.insert(toRel.clamp(0, visibleIds.length).toInt(), moved);
        // 折叠时只显示一部分：只在这部分可见任务之间调序，
        // 把新顺序填回它们在完整组里原来的槽位，被折叠的任务位置不动。
        final visibleSet = visibleIds.toSet();
        final slots = <int>[];
        for (var i = 0; i < groupIds.length; i++) {
          if (visibleSet.contains(groupIds[i])) slots.add(i);
        }
        for (var i = 0; i < slots.length && i < visibleIds.length; i++) {
          groupIds[slots[i]] = visibleIds[i];
        }
        await FocusBoardDb.sortTasks(db, date, groupIds);
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('排序未保存，请再试一次')));
      }
    } finally {
      if (mounted) setState(() => _sortingFocus = false);
    }
  }

  Widget _buildFocusRow(FocusRow f, Color color, Widget? handle) {
    final id = f['id'] as int;
    final bool done = _focusDone(f);
    final bool blocked = !done && _focusBlocked(f);
    final bool expanded = _expandedFocus.contains(id);
    final bool highlight = _highlightFocusId == id;
    final double mul = (f['multiplier'] as num?)?.toDouble() ?? 1.0;
    final primary = FocusBoardDb.taskName(f);
    final hasPredecessor = f['prerequisite_id'] != null;
    final predecessorMissing = hasPredecessor && f['predecessor_dimension'] == null;
    final predecessorDone = f['predecessor_done'] == 1;

    return Builder(builder: (ctx) {
      _focusContexts[id] = ctx;
      return Container(
      key: ValueKey('focus-row-$id'),
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: highlight
            ? Color.alphaBlend(color.withOpacity(.10), Colors.white)
            : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: highlight ? color.withOpacity(.75) : const Color(0xFFE2E8F0),
          width: highlight ? 1.4 : 1,
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0A0F172A),
            blurRadius: 6,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Stack(
          children: [
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              child: Container(
                width: 4,
                color: done ? color.withOpacity(.30) : color,
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 2, 2, 2),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () {
                      setState(() {
                        if (expanded) {
                          _expandedFocus.remove(id);
                        } else {
                          _expandedFocus.add(id);
                        }
                      });
                    },
                    onLongPress: () => _addOrEditFocusDialog(f),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(4, 4, 2, 6),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          SizedBox(
                            width: 34,
                            height: 34,
                            child: Checkbox(
                              value: done,
                              activeColor: color,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(5),
                              ),
                              materialTapTargetSize:
                                  MaterialTapTargetSize.shrinkWrap,
                              onChanged: (_) {
                                _toggleFocusDone(f);
                              },
                            ),
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  primary,
                                  style: TextStyle(
                                    fontSize: 14,
                                    height: 1.3,
                                    fontWeight: FontWeight.w700,
                                    color: done
                                        ? const Color(0xFF94A3B8)
                                        : const Color(0xFF0F172A),
                                    decoration:
                                        done ? TextDecoration.lineThrough : null,
                                    decorationColor: const Color(0xFF94A3B8),
                                  ),
                                ),
                                const SizedBox(height: 4),
                                _focusStatus(f, done: done, blocked: blocked),
                              ],
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.only(left: 2),
                            child: Icon(
                              expanded ? Icons.expand_less : Icons.expand_more,
                              size: 20,
                              color: const Color(0xFF94A3B8),
                            ),
                          ),
                          if (handle != null) handle,
                        ],
                      ),
                    ),
                  ),
                  if (expanded)
                    _focusDetails(
                      f,
                      color,
                      mul,
                      hasPredecessor: hasPredecessor,
                      predecessorMissing: predecessorMissing,
                      predecessorDone: predecessorDone,
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    });
  }

  /// 卡面第二行：只用品类色之外的文字写状态——可推进 / 等待：xxx / 已突破。
  Widget _focusStatus(FocusRow f,
      {required bool done, required bool blocked}) {
    const base = TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, height: 1.25);
    if (done) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.check_circle_outline,
              size: 12, color: Color(0xFF64748B)),
          const SizedBox(width: 4),
          Text('已突破', style: base.copyWith(color: const Color(0xFF64748B))),
        ],
      );
    }
    if (blocked) {
      return InkWell(
        onTap: () => _locatePredecessor(f),
        borderRadius: BorderRadius.circular(4),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.hourglass_empty,
                  size: 12, color: Color(0xFFB45309)),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  '等待：${_focusWaitingName(f)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: base.copyWith(color: const Color(0xFFB45309)),
                ),
              ),
              const SizedBox(width: 2),
              const Icon(Icons.chevron_right,
                  size: 14, color: Color(0xFFB45309)),
            ],
          ),
        ),
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 6,
          height: 6,
          decoration: const BoxDecoration(
            color: Color(0xFF047857),
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 5),
        Text('可推进', style: base.copyWith(color: const Color(0xFF047857))),
      ],
    );
  }

  Widget _focusDetails(
    FocusRow f,
    Color color,
    double mul, {
    required bool hasPredecessor,
    required bool predecessorMissing,
    required bool predecessorDone,
  }) {
    final criteria = '${f['done_criteria'] ?? ''}'.trim();
    final predecessorText = predecessorMissing
        ? '已删除的任务'
        : '${_focusWaitingName(f)} · ${predecessorDone ? '已突破' : '未完成'}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 8, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(height: 1, color: const Color(0xFFF1F5F9)),
          const SizedBox(height: 8),
          _focusDetailLine('完成标准', criteria.isEmpty ? '—' : criteria),
          const SizedBox(height: 5),
          _focusDetailLine('乘数效应', formatFocusPercent(mul)),
          if (hasPredecessor) ...[
            const SizedBox(height: 5),
            InkWell(
              onTap: predecessorMissing ? null : () => _locatePredecessor(f),
              child: _focusDetailLine('前置任务', predecessorText),
            ),
          ],
          const SizedBox(height: 8),
          TextFormField(
            initialValue: '${f['note'] ?? ''}',
            minLines: 1,
            maxLines: 3,
            style: const TextStyle(fontSize: 12, color: Color(0xFF0F172A)),
            decoration: InputDecoration(
              labelText: '今日记录',
              hintText: '推进过程、卡点或复盘…',
              labelStyle:
                  const TextStyle(fontSize: 11.5, color: Color(0xFF64748B)),
              hintStyle:
                  const TextStyle(fontSize: 12, color: Color(0xFF94A3B8)),
              isDense: true,
              filled: true,
              fillColor: const Color(0xFFF8FAFC),
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide(color: color.withOpacity(.55)),
              ),
            ),
            onChanged: (v) {
              _saveFocusNote(f, v);
            },
          ),
          const SizedBox(height: 2),
          Row(
            children: [
              TextButton.icon(
                style: TextButton.styleFrom(
                  foregroundColor: const Color(0xFF475569),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () {
                  _addOrEditFocusDialog(f);
                },
                icon: const Icon(Icons.edit_outlined, size: 15),
                label: const Text('编辑', style: TextStyle(fontSize: 12)),
              ),
              TextButton.icon(
                style: TextButton.styleFrom(
                  foregroundColor: const Color(0xFF94A3B8),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () {
                  _deleteFocus(f);
                },
                icon: const Icon(Icons.delete_outline, size: 15),
                label: const Text('删除', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _focusDetailLine(String label, String value) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 62,
          child: Text(label,
              style: const TextStyle(fontSize: 11.5, color: Color(0xFF64748B))),
        ),
        Expanded(
          child: Text(
            value,
            style: const TextStyle(
              fontSize: 11.5,
              height: 1.4,
              color: Color(0xFF334155),
            ),
          ),
        ),
      ],
    );
  }

  Future _toggleFocusDone(Map row) async {
    final db = await AppDatabase.instance.database;
    final int cur = (row['done'] as int?) ?? 0;
    await db.update('focus_items', {'done': cur == 1 ? 0 : 1},
        where: 'id = ?', whereArgs: [row['id'] as int]);
    await AppDatabase.refreshFocusSignals(db, _date);
    if (mounted) setState(() {});
    return null;
  }

  Future _saveFocusNote(Map row, String text) async {
    final db = await AppDatabase.instance.database;
    await db.update('focus_items', {'note': text},
        where: 'id = ?', whereArgs: [row['id'] as int]);
    return null;
  }

  Future _deleteFocus(Map row) async {
    final String name = '${row['next_step'] ?? ''}'.trim().isEmpty
        ? '${row['title'] ?? ''}'
        : '${row['next_step']}';
    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: const Text('删除这条战略聚焦？', style: TextStyle(fontSize: 16)),
        content: Text('「$name」将被删除，其乘数效应也会从帝国信号中退回。',
            style: const TextStyle(fontSize: 13, height: 1.5)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dctx, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFFBE185D)),
            onPressed: () => Navigator.pop(dctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true) return null;
    final db = await AppDatabase.instance.database;
    await db.delete('focus_items', where: 'id = ?', whereArgs: [row['id'] as int]);
    await AppDatabase.refreshFocusSignals(db, _date);
    if (mounted) setState(() {});
    return null;
  }

  Future<void> _addOrEditFocusDialog([FocusRow? existing]) async {
    final date = _date;
    final Database db = await AppDatabase.instance.database;
    final dimensions = await FocusBoardDb.catalog(db);
    final tasks = await FocusBoardDb.tasks(db, date);
    if (!mounted) return;
    final merged = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      barrierColor: const Color(0x660F172A),
      builder: (_) => FocusEditor(
        db: db,
        date: date,
        existing: existing,
        dimensions: dimensions,
        tasks: tasks,
      ),
    );
    if (merged == null) return;
    await AppDatabase.refreshFocusSignals(db, date);
    if (!mounted) return;
    if (merged) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('这条「下一步」已经存在，已更新原任务')),
      );
    }
    setState(() {});
  }

  Widget _buildMajorSectionCard({
    int dragIndex = 0,
    bool showDragHandle = true,
    required Color accentColor,
    required Color headerBgColor,
    required String icon,
    required String title,
    required bool isFolded,
    required VoidCallback onToggleFold,
    required String actionLabel,
    required VoidCallback onAction,
    required Widget child,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accentColor.withOpacity(0.32), width: 1.3),
        boxShadow: [
          BoxShadow(
            color: accentColor.withOpacity(0.06),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: headerBgColor,
              borderRadius: BorderRadius.vertical(
                top: const Radius.circular(12.5),
                bottom: isFolded ? const Radius.circular(12.5) : Radius.zero,
              ),
              border: isFolded
                  ? null
                  : Border(bottom: BorderSide(color: accentColor.withOpacity(0.18), width: 1)),
            ),
            child: Row(
              children: [
                Container(
                  width: 4,
                  height: 16,
                  decoration: BoxDecoration(
                    color: accentColor,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: onToggleFold,
                    child: Row(
                      children: [
                        Icon(isFolded ? Icons.chevron_right : Icons.expand_more, size: 20, color: accentColor),
                        const SizedBox(width: 2),
                        Flexible(
                          child: Text(
                            '$icon $title',
                            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: Color(0xFF0F172A)),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                SizedBox(
                  height: 28,
                  child: FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: accentColor,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      minimumSize: Size.zero,
                    ),
                    onPressed: onAction,
                    icon: const Icon(Icons.add, size: 15),
                    label: Text(actionLabel, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold)),
                  ),
                ),
                const SizedBox(width: 4),
                if (showDragHandle)
                  ReorderableDragStartListener(
                    index: dragIndex,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                      child: Icon(Icons.drag_indicator, size: 20, color: accentColor.withOpacity(0.7)),
                    ),
                  ),
              ],
            ),
          ),
          if (!isFolded)
            ClipRRect(
              borderRadius: const BorderRadius.vertical(bottom: Radius.circular(12.5)),
              child: child,
            ),
        ],
      ),
    );
  }

  Widget _buildSummaryCard(
    int dragIndex,
    List items,
    Map disp,
    List scheds,
    Map doneMap,
    List focusRows,
  ) {
    final List copyLines = [];
    final List summaryRows = [];

    for (final rawIt in items) {
      final it = rawIt as Map;
      final d = disp[it['id'] as int] as Map?;
      if (d == null) continue;
      final name = '${it['name']}';
      if (it['type'] == 'image') {
        final imgs = d['images'] as List;
        if (imgs.isNotEmpty) {
          copyLines.add('$name：[${imgs.length}张图片]');
          summaryRows.add(_buildSummarySingleLine(name, '[${imgs.length}张图片]'));
        }
      } else {
        final rawVal = '${d['value'] ?? ''}'.trim();
        if (rawVal.isEmpty) continue;
        final cols = _splitColumns(rawVal);
        final inheritedTag = d['isInherited'] == true
            ? '（沿用自 ${'${d['inheritedFrom'] ?? ''}'.length >= 10 ? '${d['inheritedFrom']}'.substring(5) : d['inheritedFrom']}，非今日填报）'
            : '';
        if (cols.length <= 1) {
          copyLines.add('$name：${cols.first}$inheritedTag');
          summaryRows.add(_buildSummarySingleLine(name, '${cols.first}$inheritedTag'));
        } else {
          copyLines.add('$name：$inheritedTag\n${cols.map((c) => '  • $c').join('\n')}');
          summaryRows.add(_buildSummaryMultiColRow(name, cols));
        }
      }
    }

    String fmtSched(Map s) {
      final p = '${s['plan_info'] ?? ''}'.trim();
      return p.isEmpty ? '${s['title']}' : '${s['title']} ($p)';
    }

    final Set validIds = scheds.map((s) => (s as Map)['id'] as int).toSet();
    final roots = scheds.where((s) {
      final pid = (s as Map)['parent_id'] as int?;
      return pid == null || !validIds.contains(pid);
    }).toList();

    List childrenOf(int pid) =>
        scheds.where((s) => (s as Map)['parent_id'] == pid).toList();

    List buildHierarchicalList(bool targetDone) {
      final List res = [];
      bool hasMatchInSubtree(Map node) {
        final id = node['id'] as int;
        if ((doneMap[id] == true) == targetDone) return true;
        for (final c in childrenOf(id)) {
          if (hasMatchInSubtree(c as Map)) return true;
        }
        return false;
      }

      void walk(Map node, int depth) {
        if (!hasMatchInSubtree(node)) return;
        final id = node['id'] as int;
        final selfMatches = (doneMap[id] == true) == targetDone;
        res.add({
          'text': fmtSched(node),
          'depth': depth,
          'isGroupHeaderOnly': !selfMatches,
        });
        for (final c in childrenOf(id)) {
          walk(c as Map, depth + 1);
        }
      }

      for (final r in roots) {
        walk(r as Map, 0);
      }
      return res;
    }

    final doneHierarchical = buildHierarchicalList(true);
    final todoHierarchical = buildHierarchicalList(false);
    final doneActualCount = scheds.where((s) => doneMap[(s as Map)['id']] == true).length;
    final todoActualCount = scheds.where((s) => doneMap[(s as Map)['id']] != true).length;

    String formatTreeForCopy(List list) {
      if (list.isEmpty) return '无';
      return '\n' +
          list.map((rawE) {
            final e = rawE as Map;
            final depth = e['depth'] as int;
            final indent = '  ' * (depth + 1);
            final prefix = depth == 0 ? '• ' : '↳ ';
            return '$indent$prefix${e['text']}';
          }).join('\n');
    }

    var copyText = '📋 $_date 状态记录';
    if (copyLines.isNotEmpty) copyText += '\n${copyLines.join('\n')}';
    if (scheds.isNotEmpty) {
      copyText += '\n\n✅ 已完成日程 ($doneActualCount)：${formatTreeForCopy(doneHierarchical)}';
      copyText += '\n⬜ 未完成日程 ($todoActualCount)：${formatTreeForCopy(todoHierarchical)}';
    }

    const accentColor = Color(0xFFD97706);
    const headerBgColor = Color(0xFFFFFBEB);

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accentColor.withOpacity(0.35), width: 1.3),
        boxShadow: [
          BoxShadow(
            color: accentColor.withOpacity(0.06),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: headerBgColor,
              borderRadius: BorderRadius.vertical(
                top: const Radius.circular(12.5),
                bottom: _foldSummary ? const Radius.circular(12.5) : Radius.zero,
              ),
              border: _foldSummary
                  ? null
                  : Border(bottom: BorderSide(color: accentColor.withOpacity(0.2), width: 1)),
            ),
            child: Row(
              children: [
                Container(
                  width: 4,
                  height: 16,
                  decoration: BoxDecoration(color: accentColor, borderRadius: BorderRadius.circular(2)),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      setState(() => _foldSummary = !_foldSummary);
                      _saveTodayUiState();
                    },
                    child: Row(
                      children: [
                        Icon(_foldSummary ? Icons.chevron_right : Icons.expand_more, size: 20, color: accentColor),
                        const SizedBox(width: 2),
                        Flexible(
                          child: Text(
                            '📋 今日状态摘要 · $_date',
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14.5, color: Color(0xFF0F172A)),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                SizedBox(
                  height: 28,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF4F46E5),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      minimumSize: Size.zero,
                    ),
                    onPressed: () => _openDeepSeekAnalyzerSheet(copyText, focusRows),
                    icon: const Icon(Icons.auto_awesome, size: 13),
                    label: const Text('AI 反思', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                  ),
                ),
                const SizedBox(width: 4),
                ReorderableDragStartListener(
                  index: dragIndex,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                    child: Icon(Icons.drag_indicator, size: 20, color: accentColor.withOpacity(0.75)),
                  ),
                ),
              ],
            ),
          ),
          if (!_foldSummary)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              child: (summaryRows.isEmpty && scheds.isEmpty)
                  ? const Center(
                      child: Padding(
                        padding: EdgeInsets.all(8.0),
                        child: Text('今日暂无状态或日程记录', style: TextStyle(fontSize: 12.5, color: Colors.grey)),
                      ),
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ...summaryRows,
                        if (scheds.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          _buildSummaryScheduleTreeBlock('✅ 已完成日程', doneActualCount, doneHierarchical, const Color(0xFF10B981)),
                          const SizedBox(height: 6),
                          _buildSummaryScheduleTreeBlock('⬜ 未完成日程', todoActualCount, todoHierarchical, const Color(0xFF64748B)),
                        ],
                      ],
                    ),
            ),
        ],
      ),
    );
  }

  Widget _buildSummarySingleLine(String name, String val) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2.5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 82,
            child: Text('$name：', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold, color: Color(0xFF334155))),
          ),
          Expanded(
            child: Text(val, style: const TextStyle(fontSize: 12.5, color: Color(0xFF1E293B), height: 1.35)),
          ),
        ],
      ),
    );
  }

  Widget _buildSummaryMultiColRow(String name, List cols) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3.5),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('$name：', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold, color: Color(0xFF334155))),
          const SizedBox(height: 3),
          Padding(
            padding: const EdgeInsets.only(left: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: cols.map((rawCol) {
                final colText = '$rawCol';
                final colonIdx = colText.indexOf(RegExp(r'[:：]'));
                Widget content;
                if (colonIdx >= 1 && colonIdx < 14) {
                  final k = colText.substring(0, colonIdx);
                  final v = colText.substring(colonIdx + 1).trim();
                  content = RichText(
                    text: TextSpan(
                      style: const TextStyle(fontSize: 12, height: 1.35, color: Color(0xFF1E293B)),
                      children: [
                        TextSpan(text: '$k：', style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF4F46E5))),
                        TextSpan(text: v),
                      ],
                    ),
                  );
                } else {
                  content = Text(colText, style: const TextStyle(fontSize: 12, height: 1.35, color: Color(0xFF1E293B)));
                }
                return Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(bottom: 3),
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF8FAFC),
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(color: const Color(0xFFE2E8F0)),
                  ),
                  child: content,
                );
              }).toList(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSummaryScheduleTreeBlock(
    String label,
    int count,
    List nodes,
    Color accentColor,
  ) {
    if (nodes.isEmpty) {
      return Row(
        children: [
          Text('$label：', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Color(0xFF475569))),
          const Text('无', style: TextStyle(fontSize: 12, color: Colors.grey)),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('$label ($count)：', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Color(0xFF475569))),
        const SizedBox(height: 3),
        Padding(
          padding: const EdgeInsets.only(left: 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: nodes.map((rawItem) {
              final item = rawItem as Map;
              final depth = item['depth'] as int;
              final isSub = depth >= 1;
              final isGroupHeaderOnly = item['isGroupHeaderOnly'] == true;
              return Padding(
                padding: EdgeInsets.only(left: depth * 16.0, bottom: 3),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    if (isSub)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: Icon(Icons.subdirectory_arrow_right, size: 14, color: accentColor.withOpacity(0.8)),
                      ),
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: isSub ? Colors.white : const Color(0xFFF8FAFC),
                          borderRadius: BorderRadius.circular(5),
                          border: Border(
                            left: BorderSide(color: accentColor, width: isSub ? 2.0 : 3.5),
                            top: const BorderSide(color: Color(0xFFE2E8F0), width: 0.6),
                            right: const BorderSide(color: Color(0xFFE2E8F0), width: 0.6),
                            bottom: const BorderSide(color: Color(0xFFE2E8F0), width: 0.6),
                          ),
                        ),
                        child: Text(
                          '${item['text']}',
                          style: TextStyle(
                            fontSize: isSub ? 11.8 : 12.2,
                            fontWeight: isSub ? FontWeight.normal : FontWeight.w600,
                            color: isGroupHeaderOnly ? const Color(0xFF64748B) : const Color(0xFF1E293B),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }).toList(),
          ),
        ),
      ],
    );
  }

  Widget _buildCompactStatusRow(Map it, Map? d, int dragIndex) {
    final id = it['id'] as int, name = '${it['name']}', type = '${it['type']}';
    final inh = d?['isInherited'] == true, val = '${d?['value'] ?? ''}';
    final imgs = (d?['images'] as List?)?.map((e) => '$e').toList() ?? [];
    final recId = (d?['recordId'] as int?) ?? id;
    final cols = type == 'image' ? [] : _splitColumns(val);
    final isItemFolded = _collapsedStatusIds.contains(id);

    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              if (cols.length >= 2 || val.length >= 23 || imgs.isNotEmpty)
                GestureDetector(
                  onTap: () {
                    setState(() => isItemFolded ? _collapsedStatusIds.remove(id) : _collapsedStatusIds.add(id));
                    _saveTodayUiState();
                  },
                  child: Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: Icon(isItemFolded ? Icons.chevron_right : Icons.expand_more, size: 17, color: Colors.grey[600]),
                  ),
                ),
              GestureDetector(
                onTap: () => _addOrEditStatusItemDialog(editItem: it),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: Color(0xFF1E293B))),
                    const SizedBox(width: 3),
                    Icon(Icons.edit_note, size: 14, color: Colors.grey[400]),
                  ],
                ),
              ),
              if (inh) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                  decoration: BoxDecoration(color: Colors.amber[100], borderRadius: BorderRadius.circular(4)),
                  child: Text('承自${'${d!['inheritedFrom']}'.substring(5)}', style: TextStyle(fontSize: 10, color: Colors.amber[900])),
                ),
              ],
              const SizedBox(width: 8),
              if (type != 'image' && cols.length <= 1 && val.length <= 18 && !isItemFolded)
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _editValDialog(id, name, type, val),
                    child: Text(
                      val.isEmpty ? '点击填写...' : val,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontStyle: inh ? FontStyle.italic : FontStyle.normal,
                        color: val.isEmpty ? Colors.grey[400] : (inh ? Colors.grey[700] : const Color(0xFF0F172A)),
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                )
              else
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => type == 'image' ? _pickImgs(id) : _editValDialog(id, name, type, val),
                    child: Text(
                      isItemFolded ? '已折叠 (${cols.isNotEmpty ? "${cols.length}栏" : "${imgs.length}图"})' : '',
                      style: const TextStyle(fontSize: 11.5, color: Colors.grey),
                    ),
                  ),
                ),
              if (type == 'number')
                InkWell(
                  onTap: () => _showTrend(id, name),
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                    child: Icon(Icons.show_chart, size: 18, color: Color(0xFF4F46E5)),
                  ),
                ),
              InkWell(
                onTap: () => type == 'image' ? _pickImgs(id) : _editValDialog(id, name, type, val),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                  child: Icon(
                    type == 'image' ? Icons.add_a_photo_outlined : Icons.edit_outlined,
                    size: 17,
                    color: const Color(0xFF4F46E5),
                  ),
                ),
              ),
              InkWell(
                onTap: () => _confirmDeleteStatusItem(id, name),
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                  child: Icon(Icons.delete_outline, size: 17, color: Colors.redAccent),
                ),
              ),
              ReorderableDragStartListener(
                index: dragIndex,
                child: const Padding(
                  padding: EdgeInsets.only(left: 4, right: 2, top: 2, bottom: 2),
                  child: Icon(Icons.drag_handle, size: 18, color: Colors.grey),
                ),
              ),
            ],
          ),
          if (!isItemFolded && type != 'image' && (cols.length >= 2 || val.length >= 19))
            Padding(
              padding: const EdgeInsets.only(top: 6, right: 6),
              child: GestureDetector(
                onTap: () => _editValDialog(id, name, type, val),
                child: LayoutBuilder(
                  builder: (ctx, constraints) {
                    final useTwoCols = cols.length >= 2 && cols.every((c) => '$c'.length <= 16);
                    final itemWidth = useTwoCols ? (constraints.maxWidth - 6) / 2 : constraints.maxWidth;
                    return Wrap(
                      spacing: 6,
                      runSpacing: 5,
                      children: cols.map((rawCol) {
                        final colText = '$rawCol';
                        final colonIdx = colText.indexOf(RegExp(r'[:：]'));
                        Widget inner;
                        if (colonIdx >= 1 && colonIdx < 14) {
                          final label = colText.substring(0, colonIdx);
                          final body = colText.substring(colonIdx + 1).trim();
                          inner = RichText(
                            text: TextSpan(
                              style: TextStyle(
                                fontSize: 13,
                                height: 1.35,
                                fontStyle: inh ? FontStyle.italic : FontStyle.normal,
                                color: const Color(0xFF1E293B),
                              ),
                              children: [
                                TextSpan(text: '$label：', style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF4F46E5))),
                                TextSpan(text: body),
                              ],
                            ),
                          );
                        } else {
                          inner = Text(
                            colText,
                            style: TextStyle(
                              fontSize: 13,
                              height: 1.35,
                              fontStyle: inh ? FontStyle.italic : FontStyle.normal,
                              color: const Color(0xFF1E293B),
                            ),
                          );
                        }
                        return Container(
                          width: itemWidth,
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF8FAFC),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: const Color(0xFFE2E8F0)),
                          ),
                          child: inner,
                        );
                      }).toList(),
                    );
                  },
                ),
              ),
            ),
          if (!isItemFolded && type == 'image' && imgs.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6, right: 6),
              child: _buildGrid(recId, imgs),
            ),
        ],
      ),
    );
  }

  Widget _buildScheduleTree(List allScheds, Map doneMap) {
    final Set validIds = allScheds.map((s) => (s as Map)['id'] as int).toSet();
    final roots = allScheds.where((s) {
      final pid = (s as Map)['parent_id'] as int?;
      return pid == null || !validIds.contains(pid);
    }).toList();

    List childrenOf(int pid) {
      return allScheds.where((s) => (s as Map)['parent_id'] == pid).toList();
    }

    Widget buildNode(Map s, int depth) {
      final sid = s['id'] as int;
      final children = childrenOf(sid);
      final hasChildren = children.isNotEmpty;
      final done = doneMap[sid] == true;
      final plan = '${s['plan_info'] ?? ''}'.trim();
      final isCollapsed = _collapsedSchedParents.contains(sid);
      final doneChildrenCount = children.where((c) => doneMap[(c as Map)['id'] as int] == true).length;

      final isHover = _hoverSchedTargetId == sid;
      final zone = isHover ? _hoverSchedZone : null;

      return Column(
        key: ValueKey('sched_tree_$sid'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.only(left: depth * 18.0, bottom: 5),
            child: Builder(
              builder: (itemCtx) => DragTarget(
                onWillAcceptWithDetails: (details) {
                  final dragId = details.data as int;
                  return !_isSchedDescendant(dragId, sid, allScheds);
                },
                onMove: (details) {
                  final box = itemCtx.findRenderObject() as RenderBox?;
                  if (box == null) return;
                  final localY = box.globalToLocal(details.offset).dy;
                  final h = box.size.height;
                  String z;
                  if (localY.compareTo(h * 0.28) <= 0) {
                    z = 'up';
                  } else if (localY.compareTo(h * 0.72) >= 0) {
                    z = 'down';
                  } else {
                    z = 'inside';
                  }
                  if (_hoverSchedTargetId != sid || _hoverSchedZone != z) {
                    setState(() {
                      _hoverSchedTargetId = sid;
                      _hoverSchedZone = z;
                    });
                  }
                },
                onLeave: (_) {
                  if (_hoverSchedTargetId == sid) {
                    setState(() {
                      _hoverSchedTargetId = null;
                      _hoverSchedZone = null;
                    });
                  }
                },
                onAcceptWithDetails: (details) async {
                  final z = _hoverSchedZone ?? 'inside';
                  setState(() {
                    _hoverSchedTargetId = null;
                    _hoverSchedZone = null;
                  });
                  await _handleScheduleDrop(
                    dragId: details.data as int,
                    targetId: sid,
                    zone: z,
                    allScheds: allScheds,
                  );
                },
                builder: (ctx, cand, rej) {
                  return Container(
                    decoration: BoxDecoration(
                      color: zone == 'inside'
                          ? const Color(0xFFCCFBF1)
                          : (depth == 0 ? const Color(0xFFF8FAFC) : Colors.white),
                      borderRadius: BorderRadius.circular(10),
                      border: Border(
                        top: BorderSide(
                          color: zone == 'up' ? const Color(0xFF0D9488) : const Color(0xFFE2E8F0),
                          width: zone == 'up' ? 3.0 : 1.0,
                        ),
                        bottom: BorderSide(
                          color: zone == 'down' ? const Color(0xFF0D9488) : const Color(0xFFE2E8F0),
                          width: zone == 'down' ? 3.0 : 1.0,
                        ),
                        left: BorderSide(
                          color: zone == 'inside'
                              ? const Color(0xFF0D9488)
                              : (depth == 0 ? const Color(0xFF0D9488) : const Color(0xFFE2E8F0)),
                          width: zone == 'inside' ? 2.0 : (depth == 0 ? 3.5 : 1.0),
                        ),
                        right: BorderSide(
                          color: zone == 'inside' ? const Color(0xFF0D9488) : const Color(0xFFE2E8F0),
                          width: zone == 'inside' ? 2.0 : 1.0,
                        ),
                      ),
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        if (hasChildren)
                          GestureDetector(
                            onTap: () {
                              setState(() => isCollapsed ? _collapsedSchedParents.remove(sid) : _collapsedSchedParents.add(sid));
                              _saveTodayUiState();
                            },
                            child: Padding(
                              padding: const EdgeInsets.only(right: 2),
                              child: Icon(isCollapsed ? Icons.chevron_right : Icons.expand_more, size: 19, color: const Color(0xFF0D9488)),
                            ),
                          )
                        else if (depth >= 1)
                          const Padding(
                            padding: EdgeInsets.only(right: 4),
                            child: Icon(Icons.subdirectory_arrow_right, size: 15, color: Colors.grey),
                          )
                        else
                          const SizedBox(width: 4),
                        SizedBox(
                          width: 26,
                          height: 26,
                          child: Checkbox(
                            value: done,
                            activeColor: const Color(0xFF0D9488),
                            visualDensity: const VisualDensity(horizontal: -4, vertical: -4),
                            onChanged: (v) => _toggleScheduleCheckbox(sid, v ?? false, allScheds, doneMap),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => _addOrEditSchedDialog(editSched: s),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        '${s['title']}',
                                        style: TextStyle(
                                          fontSize: depth == 0 ? 14 : 13,
                                          fontWeight: depth == 0 ? FontWeight.w600 : FontWeight.normal,
                                          decoration: done ? TextDecoration.lineThrough : null,
                                          color: done ? Colors.grey : const Color(0xFF1E293B),
                                        ),
                                      ),
                                    ),
                                    if (hasChildren)
                                      Container(
                                        margin: const EdgeInsets.only(left: 4),
                                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFFCCFBF1),
                                          borderRadius: BorderRadius.circular(4),
                                        ),
                                        child: Text(
                                          '$doneChildrenCount/${children.length}',
                                          style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: Color(0xFF0F766E)),
                                        ),
                                      ),
                                  ],
                                ),
                                if (plan.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 2),
                                    child: Text(
                                      '🎯 $plan',
                                      style: const TextStyle(fontSize: 11, color: Color(0xFF4F46E5), height: 1.3),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        InkWell(
                          onTap: () => _addOrEditSchedDialog(parentId: sid, parentTitle: '${s['title']}'),
                          child: const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 4, vertical: 3),
                            child: Icon(Icons.add_circle_outline, size: 17, color: Color(0xFF0D9488)),
                          ),
                        ),
                        InkWell(
                          onTap: () => _addOrEditSchedDialog(editSched: s),
                          child: const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 3, vertical: 3),
                            child: Icon(Icons.edit_outlined, size: 16, color: Colors.blueGrey),
                          ),
                        ),
                        InkWell(
                          onTap: () async {
                            final Database db = await AppDatabase.instance.database;
                            final List subIds = [sid];
                            void collect(int p) {
                              for (final c in childrenOf(p)) {
                                final cid = (c as Map)['id'] as int;
                                subIds.add(cid);
                                collect(cid);
                              }
                            }
                            collect(sid);
                            for (final did in subIds) {
                              await db.delete('schedule_records', where: 'item_id = ?', whereArgs: [did]);
                              await db.delete('schedule_items', where: 'id = ?', whereArgs: [did]);
                            }
                            setState(() {});
                          },
                          child: const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 3, vertical: 3),
                            child: Icon(Icons.delete_outline, size: 17, color: Colors.redAccent),
                          ),
                        ),
                        LongPressDraggable(
                          data: sid,
                          feedback: Material(
                            elevation: 8,
                            borderRadius: BorderRadius.circular(10),
                            child: Container(
                              width: 220,
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                              decoration: BoxDecoration(
                                color: const Color(0xFFCCFBF1),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: const Color(0xFF0D9488), width: 1.5),
                              ),
                              child: Text('${s['title']}', style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.bold)),
                            ),
                          ),
                          child: const Padding(
                            padding: EdgeInsets.only(left: 4, right: 2, top: 3, bottom: 3),
                            child: Icon(Icons.drag_handle, size: 18, color: Colors.grey),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
          if (hasChildren && !isCollapsed)
            ...children.map((c) => buildNode(c as Map, depth + 1)),
        ],
      );
    }

    return Column(
      children: roots.map((r) => buildNode(r as Map, 0)).toList(),
    );
  }

  Widget _buildGrid(int recId, List paths) {
    final exp = _expandedPhoto[recId] == true, total = paths.length;
    final show = exp ? total : math.min(3, total);
    final cols = total == 1 ? 1 : (total == 2 ? 2 : 3);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: show,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: cols, crossAxisSpacing: 6, mainAxisSpacing: 6),
          itemBuilder: (_, i) => GestureDetector(
            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => Scaffold(backgroundColor: Colors.black, appBar: AppBar(backgroundColor: Colors.black, foregroundColor: Colors.white), body: PageView.builder(controller: PageController(initialPage: i), itemCount: total, itemBuilder: (_, idx) => InteractiveViewer(child: Center(child: Image.file(File('${paths[idx]}')))))))),
            child: Stack(
              fit: StackFit.expand,
              children: [
                ClipRRect(borderRadius: BorderRadius.circular(6), child: Image.file(File('${paths[i]}'), fit: BoxFit.cover)),
                if (!exp && total >= 4 && i == 2)
                  Container(decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(6)), alignment: Alignment.center, child: Text('+${total - 3}', style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold))),
              ],
            ),
          ),
        ),
        if (total >= 4) TextButton(onPressed: () => setState(() => _expandedPhoto[recId] = !exp), child: Text(exp ? '收起' : '展开全部 $total 张')),
      ],
    );
  }

  Future _pickImgs(int itemId) async {
    final picked = await ImagePicker().pickMultiImage(imageQuality: 100);
    if (picked.isEmpty) return null;
    final Database db = await AppDatabase.instance.database;
    await db.insert('status_records', {
      'item_id': itemId,
      'date': _date,
      'value': '',
      'recorded_at': DateTime.now().toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    final recs = await db.query('status_records', where: 'item_id = ? AND date = ?', whereArgs: [itemId, _date]);
    final recId = recs.first['id'] as int;
    final appDir = await getApplicationDocumentsDirectory();
    final dStr = _date.replaceAll('-', '');
    final dir = Directory(p.join(appDir.path, 'images', 'status', dStr));
    if (!await dir.exists()) await dir.create(recursive: true);
    for (int i = 0; i != picked.length; i++) {
      final rel = p.join('images', 'status', dStr, '${recId}_${i}_${DateTime.now().millisecondsSinceEpoch}.jpg');
      await File(picked[i].path).copy(p.join(appDir.path, rel));
      await db.insert('status_images', {'record_id': recId, 'file_path': rel, 'sort_order': i});
    }
    setState(() {});
    return null;
  }

  void _confirmDeleteStatusItem(int id, String name) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认删除'),
        content: Text('确定删除「$name」及其所有历史记录吗？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(
            onPressed: () async {
              final Database db = await AppDatabase.instance.database;
              await db.delete('status_records', where: 'item_id = ?', whereArgs: [id]);
              await db.delete('status_items', where: 'id = ?', whereArgs: [id]);
              if (mounted) Navigator.pop(ctx);
              setState(() {});
            },
            child: const Text('删除'),
          ),
        ],
      ),
    );
  }

  void _addOrEditStatusItemDialog({Map? editItem}) {
    final isEdit = editItem != null;
    final ctrl = TextEditingController(text: isEdit ? '${editItem['name']}' : '');
    String type = isEdit ? '${editItem['type']}' : 'text';
    bool allowInherit = isEdit ? ((editItem['allow_inherit'] as int? ?? 1) == 1) : true;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text(isEdit ? '编辑状态条目' : '新建状态条目', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: ctrl,
                autofocus: true,
                decoration: const InputDecoration(labelText: '条目名称'),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField(
                value: type,
                isExpanded: true,
                decoration: const InputDecoration(labelText: '数据类型', isDense: true),
                items: const [
                  DropdownMenuItem(value: 'text', child: Text('文本（支持多行与分列展示）')),
                  DropdownMenuItem(value: 'number', child: Text('数字（支持趋势折线图）')),
                  DropdownMenuItem(value: 'image', child: Text('图片（九宫格原图）')),
                ],
                onChanged: (v) => setS(() => type = '$v'),
              ),
              const SizedBox(height: 6),
              CheckboxListTile(
                value: allowInherit,
                contentPadding: EdgeInsets.zero,
                title: const Text('允许跨天继承历史数据', style: TextStyle(fontSize: 13.5)),
                onChanged: (v) => setS(() => allowInherit = v ?? true),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            FilledButton(
              onPressed: () async {
                final txt = ctrl.text.trim();
                if (txt.isEmpty) return;
                final Database db = await AppDatabase.instance.database;
                if (isEdit) {
                  await db.update('status_items', {'name': txt, 'type': type, 'allow_inherit': allowInherit ? 1 : 0}, where: 'id = ?', whereArgs: [editItem['id']]);
                } else {
                  final all = await db.query('status_items');
                  await db.insert('status_items', {'name': txt, 'type': type, 'allow_inherit': allowInherit ? 1 : 0, 'sort_order': all.length});
                }
                if (mounted) Navigator.pop(ctx);
                setState(() {});
              },
              child: Text(isEdit ? '保存' : '创建'),
            ),
          ],
        ),
      ),
    );
  }

  void _editValDialog(int id, String name, String type, String init) {
    String formattedInit = init;
    if (type == 'text' && !init.contains('\n')) {
      final cols = _splitColumns(init);
      if (cols.length >= 2) formattedInit = cols.join('\n');
    }
    final ctrl = TextEditingController(text: formattedInit);

    void appendTemplate(String tpl) {
      final cur = ctrl.text.trimRight();
      ctrl.text = cur.isEmpty ? tpl : '$cur\n$tpl';
      ctrl.selection = TextSelection.fromPosition(TextPosition(offset: ctrl.text.length));
    }

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        titlePadding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
        contentPadding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
        title: Text('填写：$name', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        content: SizedBox(
          width: double.maxFinite,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (type == 'text') ...[
                const Text('💡 每一行会自动分列展示：', style: TextStyle(fontSize: 11.5, color: Colors.grey)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    ActionChip(visualDensity: const VisualDensity(horizontal: -4, vertical: -4), label: const Text('+ 新增分列行'), onPressed: () => appendTemplate('项目：')),
                    ActionChip(visualDensity: const VisualDensity(horizontal: -4, vertical: -4), label: const Text('早/午/晚模板'), onPressed: () => appendTemplate('早餐：\n午餐：\n晚餐：')),
                    ActionChip(visualDensity: const VisualDensity(horizontal: -4, vertical: -4), label: const Text('上/下/晚模板'), onPressed: () => appendTemplate('上午：\n下午：\n晚上：')),
                  ],
                ),
                const SizedBox(height: 8),
              ],
              TextField(
                controller: ctrl,
                minLines: type == 'number' ? 1 : 4,
                maxLines: type == 'number' ? 1 : 10,
                keyboardType: type == 'number' ? const TextInputType.numberWithOptions(decimal: true) : TextInputType.multiline,
                autofocus: true,
                style: const TextStyle(fontSize: 14, height: 1.45),
                decoration: const InputDecoration(contentPadding: EdgeInsets.all(10), border: OutlineInputBorder()),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(
            onPressed: () async {
              final Database db = await AppDatabase.instance.database;
              await db.insert('status_records', {
                'item_id': id,
                'date': _date,
                'value': ctrl.text.trim(),
                'recorded_at': DateTime.now().toIso8601String(),
              }, conflictAlgorithm: ConflictAlgorithm.replace);
              if (mounted) Navigator.pop(ctx);
              setState(() {});
            },
            child: const Text('保存'),
          ),
        ],
      ),
    );
  }

  Future _addOrEditSchedDialog({Map? editSched, int? parentId, String? parentTitle}) async {
    final Database db = await AppDatabase.instance.database;
    final mms = await db.query('mindmaps', orderBy: 'id DESC');
    if (!mounted) return null;

    final isEdit = editSched != null;
    final ctrl = TextEditingController(text: isEdit ? '${editSched['title']}' : '');
    String selPlan = isEdit ? ('${editSched['plan_info'] ?? ''}') : '';
    final Set expandedPaths = {};

    for (final rawM in mms) {
      final m = rawM as Map;
      try {
        final root = jsonDecode('${m['root_json']}') as Map;
        final rt = '${root['text'] ?? ''}'.trim();
        if (rt.isNotEmpty) expandedPaths.add(rt);
      } catch (_) {}
    }
    if (selPlan.isNotEmpty) {
      final parts = selPlan.split(' > ');
      String acc = '';
      for (int i = 0; i != parts.length - 1; i++) {
        acc = acc.isEmpty ? parts[i] : '$acc > ${parts[i]}';
        expandedPaths.add(acc);
      }
    }

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          Widget buildTreePickerNode(Map node, String currentPath, int depth) {
            final t = '${node['text'] ?? ''}'.trim();
            if (t.isEmpty) return const SizedBox.shrink();
            final path = currentPath.isEmpty ? t : '$currentPath > $t';
            final children = (node['children'] as List? ?? []);
            final hasChildren = children.isNotEmpty;
            final isExpanded = expandedPaths.contains(path);
            final isSelected = selPlan == path;

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () {
                    setS(() => selPlan = path);
                    if (ctrl.text.trim().isEmpty) ctrl.text = t;
                  },
                  child: Container(
                    width: double.infinity,
                    margin: EdgeInsets.only(left: depth * 14.0, bottom: 3),
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                    decoration: BoxDecoration(
                      color: isSelected ? const Color(0xFFEEF2FF) : Colors.transparent,
                      borderRadius: BorderRadius.circular(8),
                      border: isSelected ? Border.all(color: const Color(0xFF4F46E5)) : null,
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (hasChildren)
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => setS(() => isExpanded ? expandedPaths.remove(path) : expandedPaths.add(path)),
                            child: Padding(
                              padding: const EdgeInsets.only(right: 4, top: 1),
                              child: Icon(
                                isExpanded ? Icons.arrow_drop_down_circle : Icons.arrow_right,
                                size: 19,
                                color: const Color(0xFF4F46E5),
                              ),
                            ),
                          )
                        else
                          Padding(
                            padding: const EdgeInsets.only(right: 4, top: 2),
                            child: Icon(
                              depth == 0 ? Icons.folder_outlined : Icons.subdirectory_arrow_right,
                              size: 15,
                              color: Colors.blueGrey,
                            ),
                          ),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                t,
                                softWrap: true,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  height: 1.3,
                                  fontWeight: isSelected || depth == 0 ? FontWeight.bold : FontWeight.normal,
                                  color: isSelected ? const Color(0xFF4F46E5) : const Color(0xFF1E293B),
                                ),
                              ),
                              if (depth >= 1)
                                Padding(
                                  padding: const EdgeInsets.only(top: 2),
                                  child: Text(
                                    path,
                                    softWrap: true,
                                    style: const TextStyle(fontSize: 10.5, color: Color(0xFF64748B), height: 1.25),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        if (hasChildren)
                          GestureDetector(
                            onTap: () => setS(() => isExpanded ? expandedPaths.remove(path) : expandedPaths.add(path)),
                            child: Container(
                              margin: const EdgeInsets.only(left: 4, right: 4),
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: const Color(0xFFF1F5F9),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text('子项(${children.length})', style: const TextStyle(fontSize: 10.5, color: Color(0xFF475569))),
                            ),
                          ),
                        Icon(
                          isSelected ? Icons.check_box : Icons.check_box_outline_blank,
                          size: 19,
                          color: isSelected ? const Color(0xFF4F46E5) : Colors.grey[400],
                        ),
                      ],
                    ),
                  ),
                ),
                if (hasChildren && isExpanded)
                  ...children.map((c) => buildTreePickerNode(c as Map, path, depth + 1)),
              ],
            );
          }

          return AlertDialog(
            insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 20),
            title: Text(
              isEdit ? '编辑日程' : (parentId != null ? '在「$parentTitle」下添加子日程' : '添加日程'),
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            content: SizedBox(
              width: double.maxFinite,
              height: MediaQuery.of(ctx).size.height * 0.68,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: ctrl,
                    autofocus: true,
                    minLines: 1,
                    maxLines: 3,
                    decoration: const InputDecoration(
                      labelText: '日程内容（支持多行自动换行）',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (selPlan.isNotEmpty)
                    Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: const Color(0xFFEEF2FF),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: const Color(0xFFC7D2FE)),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('🎯 已选规划：', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Color(0xFF4F46E5))),
                          Expanded(
                            child: Text(
                              selPlan,
                              softWrap: true,
                              style: const TextStyle(fontSize: 12, color: Color(0xFF1E293B), height: 1.3),
                            ),
                          ),
                          InkWell(
                            onTap: () => setS(() => selPlan = ''),
                            child: const Icon(Icons.clear, size: 16, color: Colors.grey),
                          ),
                        ],
                      ),
                    ),
                  const Text(
                    '💡 选择关联规划（点击左侧箭头分级展开，长路径自动换行显示）：',
                    style: TextStyle(fontSize: 11.5, color: Colors.grey),
                  ),
                  const Divider(height: 10),
                  Expanded(
                    child: ListView(
                      children: [
                        InkWell(
                          borderRadius: BorderRadius.circular(8),
                          onTap: () => setS(() => selPlan = ''),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                            decoration: BoxDecoration(
                              color: selPlan.isEmpty ? const Color(0xFFEEF2FF) : Colors.transparent,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Row(
                              children: [
                                const Text('🚫 不关联规划', style: TextStyle(fontSize: 13, color: Colors.blueGrey)),
                                const Spacer(),
                                Icon(
                                  selPlan.isEmpty ? Icons.check_box : Icons.check_box_outline_blank,
                                  size: 19,
                                  color: selPlan.isEmpty ? const Color(0xFF4F46E5) : Colors.grey[400],
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 4),
                        if (mms.isEmpty)
                          const Padding(
                            padding: EdgeInsets.all(16),
                            child: Text('暂无规划，请先在「规划」页创建或导入 XMind', style: TextStyle(fontSize: 12.5, color: Colors.grey)),
                          )
                        else
                          ...mms.map((rawM) {
                            final m = rawM as Map;
                            try {
                              final root = jsonDecode('${m['root_json']}') as Map;
                              return buildTreePickerNode(root, '', 0);
                            } catch (_) {
                              return const SizedBox.shrink();
                            }
                          }),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
              FilledButton(
                onPressed: () async {
                  if (ctrl.text.trim().isEmpty) return;
                  if (isEdit) {
                    await db.update(
                      'schedule_items',
                      {'title': ctrl.text.trim(), 'plan_info': selPlan},
                      where: 'id = ?',
                      whereArgs: [editSched['id']],
                    );
                  } else {
                    final all = await db.query('schedule_items');
                    await db.insert('schedule_items', {
                      'title': ctrl.text.trim(),
                      'plan_info': selPlan,
                      'parent_id': parentId,
                      'sort_order': all.length,
                    });
                    if (parentId != null) {
                      _collapsedSchedParents.remove(parentId);
                      _saveTodayUiState();
                    }
                  }
                  if (mounted) Navigator.pop(ctx);
                  setState(() {});
                },
                child: Text(isEdit ? '保存' : '添加'),
              ),
            ],
          );
        },
      ),
    );
    return null;
  }

  Future _showTrend(int itemId, String name) async {
    final Database db = await AppDatabase.instance.database;
    final recs = await db.query('status_records', where: 'item_id = ? AND value != ""', whereArgs: [itemId], orderBy: 'date ASC');
    final List pts = [];
    for (final rawR in recs) {
      final r = rawR as Map;
      final v = double.tryParse('${r['value']}');
      if (v != null) pts.add({'date': '${r['date']}', 'value': v});
    }
    if (!mounted) return null;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.65,
        builder: (_, sc) => ListView(
          controller: sc,
          padding: const EdgeInsets.all(16),
          children: [
            Text('$name · 历史趋势折线图', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
            const SizedBox(height: 14),
            if (pts.isEmpty)
              const Padding(padding: EdgeInsets.all(32), child: Center(child: Text('暂无有效数值记录')))
            else ...[
              TrendLineChart(points: pts),
              const SizedBox(height: 14),
              ...pts.reversed.map((rawP) {
                final p = rawP as Map;
                return ListTile(dense: true, title: Text('${p['date']}'), trailing: Text('${p['value']}', style: const TextStyle(fontWeight: FontWeight.bold)));
              }),
            ],
          ],
        ),
      ),
    );
    return null;
  }
}
