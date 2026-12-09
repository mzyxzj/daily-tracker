// 事件里的工具库：主程序是那个 App，这些是围着它转的「次程序」。
//
// 「打开 App」只解决「去哪儿」，不解决「进去以后怎么打」。真卡人的是
// 「地图工具在哪」「今天该刷哪几个本」——这些东西平时散在浏览器收藏、
// 相册截图、备忘录里，用的时候全靠回忆。
//
// 所以工具库只收四类轻指针：链接 / 一段文本 / 另一个 App / 一张图。
// 不做编辑器、不做下载、不做同步——它不是笔记软件，是场景的配件架。
//
// 排序不让人操心：点一次记一次，常用的自己往上浮，30 天没碰的沉到下面。

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

/// url / note / app / image / go。
/// 用字符串而不是 enum：DB 里存的就是它，跨版本加类型不用迁移。
const String kToolUrl = 'url';
const String kToolNote = 'note';
const String kToolApp = 'app';
const String kToolImage = 'image';

/// V5.7：跳到本 App 的某个地方。target 形如 `family:12`、`today:focus`。
const String kToolGo = 'go';

String toolKindLabel(String kind) {
  switch (kind) {
    case kToolUrl:
      return '链接';
    case kToolNote:
      return '文本';
    case kToolApp:
      return 'App';
    case kToolImage:
      return '图片';
    case kToolGo:
      return '跳转';
    default:
      return '条目';
  }
}

String toolKindIcon(String kind) {
  switch (kind) {
    case kToolUrl:
      return '🔗';
    case kToolNote:
      return '📝';
    case kToolApp:
      return '📱';
    case kToolImage:
      return '🖼';
    case kToolGo:
      return '➡️';
    default:
      return '•';
  }
}

class RoutineTool {
  final int id;
  final int routineId;
  final String kind;
  final String title;

  /// url → 网址；note → 正文；app → 包名；image → 本地文件路径。
  final String target;

  /// 副标题式的补充：App 的显示名、「这版只刷主线」这类备注。
  final String note;
  final int sort;
  final bool pinned;
  final int useCount;
  final String lastUsedAt;
  final String createdAt;

  /// V5.9：这个工具「得什么电量才值得动」。
  ///
  /// 同一个事件里，工具并不等价：累了还能点开一张地图，但「和家里聊 20 分钟」
  /// 那种事得清醒。0 累也行 / 1 一般以上 / 2 得清醒，和事件本身的 minEnergy
  /// 用同一套词，省得再学一遍。
  final int minTier;

  const RoutineTool({
    required this.id,
    required this.routineId,
    required this.kind,
    required this.title,
    required this.target,
    this.note = '',
    this.sort = 0,
    this.pinned = false,
    this.useCount = 0,
    this.lastUsedAt = '',
    this.createdAt = '',
    this.minTier = 0,
  });

  static RoutineTool fromRow(Map row) => RoutineTool(
        id: (row['id'] as num?)?.toInt() ?? 0,
        routineId: (row['routine_id'] as num?)?.toInt() ?? 0,
        kind: '${row['kind'] ?? kToolUrl}',
        title: '${row['title'] ?? ''}',
        target: '${row['target'] ?? ''}',
        note: '${row['note'] ?? ''}',
        sort: (row['sort'] as num?)?.toInt() ?? 0,
        pinned: (row['pinned'] as num?)?.toInt() == 1,
        useCount: (row['use_count'] as num?)?.toInt() ?? 0,
        lastUsedAt: '${row['last_used_at'] ?? ''}',
        createdAt: '${row['created_at'] ?? ''}',
        minTier: (row['min_tier'] as num?)?.toInt() ?? 0,
      );

  /// 现在这个电量能不能用它。
  bool usableAt(int tier) => tier >= minTier;

  /// 差着档的时候给一句人话，别只让按钮变灰。
  String needLabel() => minTier <= 0
      ? ''
      : (minTier == 1 ? '一般以上再用' : '得清醒才用');

  bool get isUrl => kind == kToolUrl;
  bool get isNote => kind == kToolNote;
  bool get isApp => kind == kToolApp;
  bool get isImage => kind == kToolImage;
  bool get isGo => kind == kToolGo;

  String get kindLabel => toolKindLabel(kind);

  /// 卡片上第二行显示什么。链接给域名，正文给开头，App 给包名。
  String get subtitle {
    if (note.trim().isNotEmpty) return note.trim();
    if (isUrl) return hostOf(target);
    if (isApp) return target;
    if (isNote) {
      final one = target.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (one.length <= 26) return one;
      return '${one.substring(0, 26)}…';
    }
    if (isImage) return '点开看大图';
    return '';
  }

  /// 上次用是什么时候。管理页靠这个判断该不该收起来。
  String lastUsedLabel(DateTime now) {
    final t = DateTime.tryParse(lastUsedAt);
    if (t == null) return '还没用过';
    final d = now.difference(t);
    if (d.inMinutes < 1) return '刚用过';
    if (d.inHours < 1) return '${d.inMinutes} 分钟前';
    if (d.inDays < 1) return '${d.inHours} 小时前';
    if (d.inDays < 30) return '${d.inDays} 天前';
    return '很久没用了';
  }

  /// 30 天没点过：没进过场的工具就是噪音，管理页把它折起来。
  bool isStale(DateTime now, {int days = 30}) {
    if (pinned) return false;
    final t = DateTime.tryParse(lastUsedAt) ?? DateTime.tryParse(createdAt);
    if (t == null) return false;
    return now.difference(t).inDays >= days;
  }

  static String hostOf(String url) {
    try {
      final u = Uri.parse(url);
      if (u.host.isNotEmpty) return u.host;
      // 自定义 scheme（bilibili://、taptap://）没有 host 的情况
      return url.length > 34 ? '${url.substring(0, 34)}…' : url;
    } catch (_) {
      return url;
    }
  }
}

class ToolDb {
  static const String table = 'routine_tools';

  static Future<void> ensureTables(Database db) async {
    await db.execute('''CREATE TABLE IF NOT EXISTS routine_tools (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      routine_id INTEGER NOT NULL,
      kind TEXT NOT NULL DEFAULT 'url',
      title TEXT NOT NULL,
      target TEXT NOT NULL DEFAULT '',
      note TEXT DEFAULT '',
      sort INTEGER DEFAULT 0,
      pinned INTEGER DEFAULT 0,
      use_count INTEGER DEFAULT 0,
      last_used_at TEXT DEFAULT '',
      created_at TEXT NOT NULL DEFAULT '',
      min_tier INTEGER DEFAULT 0
    )''');
    // 老库补列。CREATE IF NOT EXISTS 对已存在的表什么也不做，
    // 所以 5.8 及以前装过的人必须走这一句。
    try {
      await db.execute(
          'ALTER TABLE routine_tools ADD COLUMN min_tier INTEGER DEFAULT 0');
    } catch (_) {}
    await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_tool_routine ON routine_tools(routine_id)');
  }

  /// 排序就是「不断优化」的全部：钉住的在最前，然后谁用得多谁靠前。
  static Future<List<RoutineTool>> list(Database db, int routineId) async {
    final rows = await db.query(
      table,
      where: 'routine_id = ?',
      whereArgs: [routineId],
      orderBy: 'pinned DESC, use_count DESC, sort ASC, id ASC',
    );
    return rows.map(RoutineTool.fromRow).toList();
  }

  static Future<int> add(
    Database db, {
    required int routineId,
    required String kind,
    required String title,
    required String target,
    String note = '',
    int minTier = 0,
  }) async {
    final maxSort = Sqflite.firstIntValue(await db.rawQuery(
          'SELECT MAX(sort) FROM $table WHERE routine_id = ?',
          [routineId],
        )) ??
        0;
    return db.insert(table, {
      'routine_id': routineId,
      'kind': kind,
      'title': title.trim(),
      'target': target,
      'note': note,
      'sort': maxSort + 10,
      'pinned': 0,
      'use_count': 0,
      'last_used_at': '',
      'created_at': DateTime.now().toIso8601String(),
      'min_tier': minTier.clamp(0, 2),
    });
  }

  static Future<void> update(
    Database db,
    int id, {
    String? title,
    String? target,
    String? note,
    int? minTier,
  }) async {
    final v = <String, Object?>{};
    if (title != null) v['title'] = title.trim();
    if (target != null) v['target'] = target;
    if (note != null) v['note'] = note;
    if (minTier != null) v['min_tier'] = minTier.clamp(0, 2);
    if (v.isEmpty) return;
    await db.update(table, v, where: 'id = ?', whereArgs: [id]);
  }

  /// 点开一次就算用了一次。这条记录是自动排序的唯一依据。
  static Future<void> touch(Database db, int id) async {
    await db.rawUpdate(
      'UPDATE $table SET use_count = use_count + 1, last_used_at = ? WHERE id = ?',
      [DateTime.now().toIso8601String(), id],
    );
  }

  static Future<void> setPinned(Database db, int id, bool on) async {
    await db.update(table, {'pinned': on ? 1 : 0},
        where: 'id = ?', whereArgs: [id]);
  }

  static Future<void> remove(Database db, int id) async {
    final rows = await db.query(table, columns: ['kind', 'target'],
        where: 'id = ?', whereArgs: [id]);
    await db.delete(table, where: 'id = ?', whereArgs: [id]);
    // 图片文件是自己目录里的副本，条目没了就一起清掉。
    if (rows.isNotEmpty && '${rows.first['kind']}' == kToolImage) {
      await ToolImages.forget('${rows.first['target']}');
    }
  }

  static Future<void> removeAllOf(Database db, int routineId) async {
    final rows = await db.query(table,
        columns: ['kind', 'target'], where: 'routine_id = ?', whereArgs: [routineId]);
    await db.delete(table, where: 'routine_id = ?', whereArgs: [routineId]);
    for (final r in rows) {
      if ('${r['kind']}' == kToolImage) {
        await ToolImages.forget('${r['target']}');
      }
    }
  }

  /// 每条事件各有一份，但同一个工具不该录两遍。用「复制到…」搬。
  static Future<int> copyTo(
    Database db, {
    required List<int> ids,
    required int toRoutine,
  }) async {
    if (ids.isEmpty) return 0;
    final holes = List.filled(ids.length, '?').join(',');
    final rows = await db.query(table,
        where: 'id IN ($holes)', whereArgs: ids, orderBy: 'id ASC');
    var n = 0;
    for (final r in rows) {
      final kind = '${r['kind']}';
      var target = '${r['target']}';
      if (kind == kToolImage) target = await ToolImages.keep(target);
      await add(
        db,
        routineId: toRoutine,
        kind: kind,
        title: '${r['title']}',
        target: target,
        note: '${r['note'] ?? ''}',
      );
      n++;
    }
    return n;
  }

  /// 全部工具，按「最近动过」排。
  ///
  /// 工具箱那页要一次看全所有事件挂的东西，一次查完在内存里分组，
  /// 比按事件循环查 N 次省事，也省得事件一多就卡一下。
  static Future<List<RoutineTool>> listAll(Database db) async {
    final rows = await db.query(
      table,
      orderBy: 'last_used_at DESC, use_count DESC, sort ASC, id ASC',
    );
    return rows.map(RoutineTool.fromRow).toList();
  }

  static Future<Map<int, int>> counts(Database db) async {
    final rows = await db.rawQuery(
        'SELECT routine_id, COUNT(*) AS c FROM $table GROUP BY routine_id');
    return {
      for (final r in rows)
        (r['routine_id'] as num?)?.toInt() ?? 0: (r['c'] as num?)?.toInt() ?? 0
    };
  }
}

/// 图片存自己目录里的一份副本。
/// 相册原图会被清理、会被用户删、会被 iCloud 挪走，指着它迟早裂图。
class ToolImages {
  static Future<Directory> _dir() async {
    final base = await getApplicationDocumentsDirectory();
    final d = Directory(p.join(base.path, 'tool_images'));
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  static Future<String> keep(String srcPath) async {
    try {
      final src = File(srcPath);
      if (!await src.exists()) return srcPath;
      final d = await _dir();
      final ext = p.extension(srcPath);
      final name =
          '${DateTime.now().microsecondsSinceEpoch}${ext.isEmpty ? '.jpg' : ext}';
      final dst = p.join(d.path, name);
      await src.copy(dst);
      return dst;
    } catch (_) {
      return srcPath;
    }
  }

  static Future<void> forget(String path) async {
    try {
      final f = File(path);
      // 只删自己目录里的，别把用户相册原件删了。
      if (!path.contains('tool_images')) return;
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }
}
