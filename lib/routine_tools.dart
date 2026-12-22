// 工具库的管理面。
//
// 执行页只负责「点开」，这里负责「攒」：加链接、贴一段规划、挂另一个 App、存张图。
// 每条事件各有一份，但同一个工具不必录两遍——右上角可以从别的事件搬过来。
//
// 这一页刻意不做拖拽排序：排序交给使用次数，人只需要负责往里放东西。

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:sqflite/sqflite.dart';

import 'app_picker.dart';
import 'app_update.dart';
import 'nav_intent.dart';
import 'native_clip.dart';
import 'overlay_bubble.dart';
import 'routine.dart';
import 'routine_tool.dart';

const Color _kBg = Color(0xFF0B0F17);
const Color _kInk = Color(0xFFF8FAFC);
const Color _kSub = Color(0xFF94A3B8);
const Color _kCard = Color(0xFF151B26);
const Color _kLine = Color(0xFF243044);
const Color _kAmber = Color(0xFFFBBF24);
const Color _kGreen = Color(0xFF4ADE80);
const Color _kBlue = Color(0xFF7DD3FC);
const Color _kRed = Color(0xFFF87171);

/// 「游戏·蓝色星原」→「蓝色星原」。搜攻略时前面那截是噪音。
String toolKeywordOf(String routineName) {
  final parts = routineName.split('·');
  var s = parts.last.trim();
  if (s.isEmpty) s = routineName.trim();
  return s;
}

/// 空库时最省事的一步：拿事件名去 B 站搜一次，链接直接落进来。
/// 不硬编码任何 wiki 域名——那些站会挂、会换，搜索框不会。
String toolSearchUrl(String routineName) {
  final q = Uri.encodeQueryComponent('${toolKeywordOf(routineName)} 攻略');
  return 'https://search.bilibili.com/all?keyword=$q';
}

class RoutineToolsPage extends StatefulWidget {
  final Database db;
  final int routineId;
  final String routineName;
  final DateTime? now; // 测试注入，别让「3 天前」跟着真实日期漂

  /// 从工具箱空事件那一行进来时，落地就把「加」摊开——
  /// 那一行的意思就是「给这件事配个东西」，再让人自己点一下加号是白走一步。
  final bool autoAdd;

  /// 从工具球的小窗长按「改这一条」进来：落地就把这条的编辑摊开。
  /// 0 = 不是这个入口。
  final int openToolId;

  const RoutineToolsPage({
    super.key,
    required this.db,
    required this.routineId,
    required this.routineName,
    this.now,
    this.autoAdd = false,
    this.openToolId = 0,
  });

  @override
  State<RoutineToolsPage> createState() => _RoutineToolsPageState();
}

class _RoutineToolsPageState extends State<RoutineToolsPage> {
  List<RoutineTool> _tools = [];
  bool _loading = true;
  bool _staleOpen = false;
  /// 有没有「显示在其他应用上层」。没有的话，跳到外部 App 时球出不来。
  /// 默认 true（先不显示提示），查完再决定，避免每次进来闪一下红条。
  bool _overlayOk = true;
  /// 从球上带进来的那条已经开过编辑了，别每刷新一次就再弹一遍。
  bool _openToolDone = false;

  DateTime get _now => widget.now ?? DateTime.now();

  @override
  void initState() {
    super.initState();
    _load();
    _checkOverlay();
    if (widget.autoAdd) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _addSheet();
      });
    }
  }

  Future<void> _checkOverlay() async {
    final ok = await OverlayBubble.canDraw();
    if (mounted) setState(() => _overlayOk = ok);
  }

  Future<void> _load() async {
    try {
      final list = await ToolDb.list(widget.db, widget.routineId);
      if (!mounted) return;
      setState(() {
        _tools = list;
        _loading = false;
      });
      _openRequested(list);
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// 小窗里长按「改这一条」——落地就是那一张编辑，不用再翻一遍列表。
  void _openRequested(List<RoutineTool> list) {
    final id = widget.openToolId;
    if (id <= 0 || _openToolDone) return;
    _openToolDone = true;
    RoutineTool? hit;
    for (final t in list) {
      if (t.id == id) {
        hit = t;
        break;
      }
    }
    final t = hit;
    if (t == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _editTool(t);
    });
  }

  Future<void> _refresh() async {
    final list = await ToolDb.list(widget.db, widget.routineId);
    if (mounted) setState(() => _tools = list);
  }

  // ---------- 加 ----------

  Future<void> _addSheet() async {
    final pick = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: _kCard,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(height: 10),
          Container(
            width: 36,
            height: 3,
            decoration: BoxDecoration(
              color: Colors.white24,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 14),
          _sheetItem(ctx, 'link', '🔗', '网页链接',
              '地图工具、wiki、攻略站，粘进来就能点'),
          _sheetItem(ctx, 'note', '📝', '一段文本',
              '今天要刷什么、配装思路，只读不编辑'),
          _sheetItem(ctx, 'app', '📱', '另一个 App',
              '从装了的应用里选，当作辅助程序'),
          _sheetItem(ctx, 'image', '🖼', '图片', '地图截图、路线图，存在本地'),
          _sheetItem(ctx, 'go', '➡️', '跳到 App 里',
              '已挪到步骤里：编辑事件 → 加一步 → 去某个模块做'),
          _sheetItem(ctx, 'search', '🔍', '按名字搜攻略',
              '用「${toolKeywordOf(widget.routineName)}」生成一条搜索链接'),
          const SizedBox(height: 8),
        ]),
      ),
    );
    if (!mounted || pick == null) return;
    switch (pick) {
      case 'link':
        await _addLink();
        break;
      case 'note':
        await _addNote();
        break;
      case 'app':
        await _addApp();
        break;
      case 'image':
        await _addImage();
        break;
      case 'go':
        await _explainGoMoved();
        break;
      case 'search':
        await _addSearch();
        break;
    }
  }

  Widget _sheetItem(
      BuildContext ctx, String value, String icon, String title, String sub) {
    return InkWell(
      onTap: () => Navigator.of(ctx).pop(value),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
        child: Row(children: [
          Text(icon, style: const TextStyle(fontSize: 20)),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: _kInk)),
                  const SizedBox(height: 2),
                  Text(sub,
                      style: const TextStyle(fontSize: 10.5, color: _kSub)),
                ]),
          ),
        ]),
      ),
    );
  }

  Future<void> _addLink() async {
    final title = TextEditingController();
    final url = TextEditingController();
    // 剪贴板里已经是链接，就别让人再粘一次。
    try {
      final clip = await Clipboard.getData(Clipboard.kTextPlain);
      final t = (clip?.text ?? '').trim();
      if (t.startsWith('http://') || t.startsWith('https://')) url.text = t;
    } catch (_) {}

    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _kCard,
        title: const Text('加一个链接', style: TextStyle(fontSize: 15)),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          _field(title, '名字，比如：互动地图'),
          const SizedBox(height: 10),
          _field(url, 'https://…', lines: 2),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('算了', style: TextStyle(color: _kSub))),
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('加进去', style: TextStyle(color: _kGreen))),
        ],
      ),
    );
    if (ok != true) return;
    var u = url.text.trim();
    if (u.isEmpty) return;
    if (!u.contains('://')) u = 'https://$u';
    await ToolDb.add(
      widget.db,
      routineId: widget.routineId,
      kind: kToolUrl,
      title: title.text.trim().isEmpty ? RoutineTool.hostOf(u) : title.text,
      target: u,
    );
    await _refresh();
  }

  Future<void> _addNote() async {
    if (!mounted) return;
    final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => ToolNoteEditPage(
        title: '一段文本',
        initial: '',
        onSave: (text) async {
          final first = text.trim().split('\n').first.trim();
          await ToolDb.add(
            widget.db,
            routineId: widget.routineId,
            kind: kToolNote,
            title: first.isEmpty
                ? '没标题的一段'
                : (first.length > 20 ? '${first.substring(0, 20)}…' : first),
            target: text,
          );
        },
      ),
    ));
    if (ok == true) await _refresh();
  }

  Future<void> _addApp() async {
    final app = await Navigator.of(context).push<InstalledApp>(
      MaterialPageRoute(builder: (_) => const AppPickerPage()),
    );
    if (app == null || !mounted) return;
    await ToolDb.add(
      widget.db,
      routineId: widget.routineId,
      kind: kToolApp,
      title: app.name,
      target: app.package,
      note: app.package,
    );
    await _refresh();
  }

  Future<void> _addImage() async {
    try {
      final x = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        maxWidth: 2000,
        imageQuality: 88,
      );
      if (x == null) return;
      final kept = await ToolImages.keep(x.path);
      await ToolDb.add(
        widget.db,
        routineId: widget.routineId,
        kind: kToolImage,
        title: '图 · ${_now.month}/${_now.day}',
        target: kept,
      );
      await _refresh();
    } catch (_) {
      _toast('读不到这张图，换一张试试');
    }
  }

  Future<void> _addSearch() async {
    final url = toolSearchUrl(widget.routineName);
    await ToolDb.add(
      widget.db,
      routineId: widget.routineId,
      kind: kToolUrl,
      title: '${toolKeywordOf(widget.routineName)} 攻略',
      target: url,
      note: 'bilibili 搜索',
    );
    await _refresh();
  }

  /// 第 5 类：跳到本 App 里。
  ///
  /// V6.0 起「跳转」挪进了步骤：一件事的第二步要是去家庭找老婆，
  /// 那它就该长在第二步上，而不是躺在工具架上等人想起来点。
  /// 这里只剩一句说明和老数据的入口（旧记录仍可点、可改门槛、可删）。
  ///
  /// 每天最多挂几个工具是有上限的，跳转占了名额，步骤那边就空了。
  Future<void> _explainGoMoved() async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _kCard,
        title: const Text('跳转挪到步骤里了', style: TextStyle(fontSize: 15)),
        content: const Text(
          '现在录事件时，「加一步 → 去某个模块做」就能选到家庭某个人、'
          '今日的焦点、医疗的急救、文化的素材库。\n\n'
          '好处是这一步做完了会自己往下走，回来还停在原来的位置。\n\n'
          '以前挂在这儿的跳转还能点，不影响。',
          style: TextStyle(fontSize: 12.5, height: 1.7, color: _kSub),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('知道了', style: TextStyle(color: _kGreen))),
        ],
      ),
    );
  }

  // ignore: unused_element
  Future<void> _addGo() async {
    // 先查好候选，再弹窗。在 sheet 里现查会让列表闪一下空。
    final rows = <Map<String, String>>[];
    // 家庭：成员
    try {
      final members = await widget.db.query('modules',
          where: 'is_member = 1', orderBy: 'sort_order ASC, id ASC');
      for (final m in members) {
        rows.add({
          'label': '家庭 · ${m['title']}',
          'target': 'family:${m['id']}',
          'icon': '🏠',
        });
      }
    } catch (_) {}
    // 今日：四个板块
    for (final s in const [
      ['summary', '今日小结'],
      ['status', '每日状态'],
      ['focus', '战略聚焦'],
      ['schedule', '日程打卡'],
    ]) {
      rows.add({
        'label': '今日 · ${s[1]}',
        'target': 'today:${s[0]}',
        'icon': '📅',
      });
    }
    // 医疗：三个 tab
    for (final s in const [
      ['emergency', '急救'],
      ['treat', '治疗'],
      ['prevent', '预防'],
    ]) {
      rows.add({
        'label': '医疗 · ${s[1]}',
        'target': 'medical:${s[0]}',
        'icon': '🩺',
      });
    }
    // 文化：最近 8 条素材
    try {
      final items = await widget.db.query('culture_items',
          columns: ['id', 'title'],
          orderBy: 'COALESCE(last_open_at, created_at) DESC, id DESC',
          limit: 8);
      for (final i in items) {
        final title = '${i['title'] ?? ''}'.trim();
        if (title.isEmpty) continue;
        rows.add({
          'label': '文化 · $title',
          'target': 'culture:${i['id']}',
          'icon': '📚',
        });
      }
    } catch (_) {}
    rows.add({'label': '帝国 · 总览', 'target': 'empire', 'icon': '🏛'});
    rows.add({'label': '规划 · 科技树', 'target': 'plan', 'icon': '🌳'});
    rows.add({'label': '查找 · 搜一个词…', 'target': 'search', 'icon': '🔍'});

    if (!mounted) return;
    final picked = await showModalBottomSheet<Map<String, String>>(
      context: context,
      backgroundColor: _kCard,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
              maxHeight: MediaQuery.of(ctx).size.height * 0.7),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const SizedBox(height: 14),
            const Text('跳到 App 里的某一处',
                style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: _kInk)),
            const SizedBox(height: 2),
            const Text('只列能直接落到具体位置的地方',
                style: TextStyle(fontSize: 10.5, color: _kSub)),
            const SizedBox(height: 8),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: rows.length,
                itemBuilder: (c, i) {
                  final r = rows[i];
                  return ListTile(
                    dense: true,
                    leading: Text(r['icon'] ?? '•',
                        style: const TextStyle(fontSize: 17)),
                    title: Text(r['label'] ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 13, color: _kInk)),
                    onTap: () => Navigator.pop(c, r),
                  );
                },
              ),
            ),
            const SizedBox(height: 8),
          ]),
        ),
      ),
    );
    if (picked == null || !mounted) return;
    // 「查找」没有具体条目可列——要搜的词得当场问。
    var title = picked['label'] ?? '跳转';
    var target = picked['target'] ?? '';
    if (target == 'search') {
      final kw = await _askKeyword();
      if (kw == null || kw.trim().isEmpty) return;
      final k = kw.trim();
      target = 'search:$k';
      title = '查找 · $k';
    }
    // 跳到哪里定了，再定「什么时候去」。同一件事里，点开地图和跟人深聊
    // 不是一回事——前者累了也行，后者得清醒。
    final minTier = await _pickMinTier();
    if (minTier == null || !mounted) return;
    await ToolDb.add(
      widget.db,
      routineId: widget.routineId,
      kind: kToolGo,
      title: title,
      target: target,
      note: 'App 内跳转',
      minTier: minTier,
    );
    await _refresh();
  }

  /// 搜什么词。返回 null 是「算了」。
  Future<String?> _askKeyword() async {
    final ctrl = TextEditingController();
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _kCard,
        title: const Text('搜什么', style: TextStyle(fontSize: 15)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          style: const TextStyle(fontSize: 14, color: _kInk),
          decoration: const InputDecoration(
            hintText: '比如「地图」「开局」',
            hintStyle: TextStyle(fontSize: 12.5, color: _kSub),
          ),
          onSubmitted: (s) => Navigator.pop(ctx, s),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('算了', style: TextStyle(color: _kSub))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, ctrl.text),
              child: const Text('用这个', style: TextStyle(color: _kBlue))),
        ],
      ),
    );
    ctrl.dispose();
    return v;
  }

  /// 三档，和事件的「至少要剩多少电才推它」同一套词。
  Future<int?> _pickMinTier() {
    return showModalBottomSheet<int>(
      context: context,
      backgroundColor: _kCard,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (c) => SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(height: 14),
          const Text('什么电量下值得去',
              style: TextStyle(
                  fontSize: 13.5, fontWeight: FontWeight.w700, color: _kInk)),
          const SizedBox(height: 2),
          const Text('配低了，累了也会看到它；配高了，力气不够时它自己藏起来',
              style: TextStyle(fontSize: 10.5, color: _kSub)),
          const SizedBox(height: 8),
          for (final o in const [
            [0, '累也行', '点开就能看，不用动脑'],
            [1, '一般以上', '还有点力气再看'],
            [2, '得清醒', '要谈、要想、要做决定'],
          ])
            ListTile(
              dense: true,
              leading: Text('${o[0] == 0 ? '🌙' : (o[0] == 1 ? '🌤' : '☀️')}',
                  style: const TextStyle(fontSize: 17)),
              title: Text('${o[1]}',
                  style: const TextStyle(fontSize: 13, color: _kInk)),
              subtitle: Text('${o[2]}',
                  style: const TextStyle(fontSize: 10.5, color: _kSub)),
              onTap: () => Navigator.pop(c, o[0] as int),
            ),
          const SizedBox(height: 8),
        ]),
      ),
    );
  }

  // ---------- 改 / 删 ----------

  Future<void> _menuFor(RoutineTool t) async {
    final act = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: _kCard,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 6),
            child: Row(children: [
              Text(toolKindIcon(t.kind),
                  style: const TextStyle(fontSize: 18)),
              const SizedBox(width: 10),
              Expanded(
                child: Text(t.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: _kInk)),
              ),
            ]),
          ),
          _menuItem(ctx, 'edit', '改一下', Icons.edit_outlined),
          _menuItem(ctx, 'tier',
              '什么时候用：${t.minTier == 0 ? '累也行' : t.needLabel()}',
              Icons.battery_std_outlined),
          _menuItem(ctx, 'pin', t.pinned ? '取消钉住' : '钉在最前面',
              Icons.push_pin_outlined),
          _menuItem(ctx, 'copy', '复制到别的事件', Icons.copy_all_outlined),
          _menuItem(ctx, 'del', '删掉', Icons.delete_outline, danger: true),
          const SizedBox(height: 6),
        ]),
      ),
    );
    if (!mounted || act == null) return;
    switch (act) {
      case 'edit':
        await _editTool(t);
        break;
      case 'tier':
        final v = await _pickMinTier();
        if (v == null) return;
        await ToolDb.update(widget.db, t.id, minTier: v);
        await _refresh();
        break;
      case 'pin':
        await ToolDb.setPinned(widget.db, t.id, !t.pinned);
        await _refresh();
        break;
      case 'copy':
        await _copyOne(t);
        break;
      case 'del':
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            backgroundColor: _kCard,
            title: const Text('删掉这个工具？', style: TextStyle(fontSize: 15)),
            content: Text('「${t.title}」会从这条事件里移走，别的事件不受影响。',
                style: const TextStyle(fontSize: 12, height: 1.6, color: _kSub)),
            actions: [
              TextButton(
                  onPressed: () => Navigator.of(ctx).pop(false),
                  child: const Text('留着', style: TextStyle(color: _kSub))),
              TextButton(
                  onPressed: () => Navigator.of(ctx).pop(true),
                  child: const Text('删', style: TextStyle(color: _kRed))),
            ],
          ),
        );
        if (ok == true) {
          await ToolDb.remove(widget.db, t.id);
          await _refresh();
        }
        break;
    }
  }

  Widget _menuItem(BuildContext ctx, String value, String label, IconData icon,
      {bool danger = false}) {
    return InkWell(
      onTap: () => Navigator.of(ctx).pop(value),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 13),
        child: Row(children: [
          Icon(icon, size: 17, color: danger ? _kRed : _kSub),
          const SizedBox(width: 12),
          Text(label,
              style: TextStyle(fontSize: 13, color: danger ? _kRed : _kInk)),
        ]),
      ),
    );
  }

  Future<void> _editTool(RoutineTool t) async {
    if (t.isNote) {
      final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(
        builder: (_) => ToolNoteEditPage(
          title: '改这一段',
          initial: t.target,
          onSave: (text) async {
            final first = text.trim().split('\n').first.trim();
            await ToolDb.update(
              widget.db,
              t.id,
              title: first.length > 20 ? '${first.substring(0, 20)}…' : first,
              target: text,
            );
          },
        ),
      ));
      if (ok == true) await _refresh();
      return;
    }
    if (t.isImage) {
      await Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => ToolImageViewer(path: t.target, title: t.title)));
      return;
    }
    // 链接 / App：改名字，链接顺手也能改。
    final title = TextEditingController(text: t.title);
    final target = TextEditingController(
        text: t.isUrl ? t.target : '');
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _kCard,
        title: const Text('改一下', style: TextStyle(fontSize: 15)),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          _field(title, '名字'),
          if (t.isUrl) ...[
            const SizedBox(height: 10),
            _field(target, 'https://…', lines: 2),
          ],
          if (t.isApp) ...[
            const SizedBox(height: 10),
            Text(t.target,
                style: const TextStyle(fontSize: 10.5, color: _kSub)),
            const SizedBox(height: 6),
            TextButton(
              onPressed: () async {
                Navigator.of(ctx).pop(false);
                await _repointApp(t);
              },
              child: const Text('换成别的 App',
                  style: TextStyle(fontSize: 12, color: _kBlue)),
            ),
          ],
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('算了', style: TextStyle(color: _kSub))),
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('存', style: TextStyle(color: _kGreen))),
        ],
      ),
    );
    if (ok != true) return;
    await ToolDb.update(
      widget.db,
      t.id,
      title: title.text,
      target: t.isUrl ? target.text.trim() : null,
    );
    await _refresh();
  }

  Future<void> _repointApp(RoutineTool t) async {
    final app = await Navigator.of(context).push<InstalledApp>(
      MaterialPageRoute(builder: (_) => const AppPickerPage()),
    );
    if (app == null || !mounted) return;
    await ToolDb.update(widget.db, t.id,
        title: app.name, target: app.package, note: app.package);
    await _refresh();
  }

  Future<void> _copyOne(RoutineTool t) async {
    final target = await _pickRoutine(exclude: widget.routineId, title: '复制到哪条事件？');
    if (target == null || !mounted) return;
    await ToolDb.copyTo(widget.db, ids: [t.id], toRoutine: target.id);
    _toast('已经放到「${target.name}」里了');
  }

  /// 从别的事件整批搬：先选源事件，再勾工具。
  Future<void> _copyIn() async {
    final src = await _pickRoutine(exclude: widget.routineId, title: '从哪条事件搬？');
    if (src == null || !mounted) return;
    final tools = await ToolDb.list(widget.db, src.id);
    if (!mounted) return;
    if (tools.isEmpty) {
      _toast('「${src.name}」还没有工具');
      return;
    }
    final picked = await showModalBottomSheet<List<int>>(
      context: context,
      backgroundColor: _kCard,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => _ToolPickSheet(tools: tools, sourceName: src.name),
    );
    if (picked == null || picked.isEmpty || !mounted) return;
    final n = await ToolDb.copyTo(widget.db,
        ids: picked, toRoutine: widget.routineId);
    await _refresh();
    _toast('搬过来 $n 个');
  }

  Future<RoutineDef?> _pickRoutine(
      {required int exclude, required String title}) async {
    final all = await RoutineDb.load(widget.db);
    final list = all.where((r) => r.id != exclude).toList();
    if (!mounted) return null;
    if (list.isEmpty) {
      _toast('只有这一条事件，没得搬');
      return null;
    }
    return showModalBottomSheet<RoutineDef>(
      context: context,
      backgroundColor: _kCard,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 10),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(title,
                  style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: _kInk)),
            ),
          ),
          Flexible(
            child: ListView(shrinkWrap: true, children: [
              for (final r in list)
                InkWell(
                  onTap: () => Navigator.of(ctx).pop(r),
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 20, vertical: 13),
                    child: Row(children: [
                      SizedBox(
                        width: 26,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(r.icon.trim().isEmpty ? '·' : r.icon,
                              style: const TextStyle(fontSize: 17)),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(r.name,
                            style: const TextStyle(
                                fontSize: 13, color: _kInk)),
                      ),
                    ]),
                  ),
                ),
            ]),
          ),
          const SizedBox(height: 10),
        ]),
      ),
    );
  }

  // ---------- 打开 ----------

  Future<void> _use(RoutineTool t) async {
    switch (t.kind) {
      case kToolUrl:
        final ok = await AppNative.openUrl(t.target);
        if (!ok) {
          _toast('这个链接打不开，可能是域名变了');
          return;
        }
        break;
      case kToolApp:
        final ok = await AppNative.openApp(t.target);
        if (!ok) {
          _toast('这个 App 好像卸了，换一个吧');
          return;
        }
        break;
      case kToolNote:
        await Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => ToolNoteReadPage(tool: t, routineName: widget.routineName)));
        break;
      case kToolImage:
        await Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => ToolImageViewer(path: t.target, title: t.title)));
        break;
      case kToolGo:
        final it = NavIntent.parse(t.target);
        await ToolDb.touch(widget.db, t.id);
        if (!mounted) return;
        Navigator.of(context).pop();
        if (it != null) requestNav(it);
        return;
    }
    await ToolDb.touch(widget.db, t.id);
    await _refresh();
  }

  void _toast(String s) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(s, style: const TextStyle(fontSize: 12)),
        duration: const Duration(seconds: 2)));
  }

  Widget _field(TextEditingController c, String hint, {int lines = 1}) {
    return TextField(
      controller: c,
      maxLines: lines,
      style: const TextStyle(fontSize: 13, color: _kInk),
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: const TextStyle(fontSize: 12, color: Colors.white24),
        filled: true,
        fillColor: Colors.white.withOpacity(0.04),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(9),
            borderSide: BorderSide.none),
      ),
    );
  }

  // ---------- 界面 ----------

  @override
  Widget build(BuildContext context) {
    final stale = _tools.where((t) => t.isStale(_now)).toList();
    final fresh = _tools.where((t) => !t.isStale(_now)).toList();

    return Scaffold(
      backgroundColor: _kBg,
      appBar: AppBar(
        backgroundColor: _kBg,
        elevation: 0,
        titleSpacing: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('工具库',
                style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700)),
            Text('${widget.routineName} · ${_tools.length} 个',
                style: const TextStyle(fontSize: 10.5, color: _kSub)),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.copy_all_outlined, size: 19),
            tooltip: '从别的事件搬',
            onPressed: _copyIn,
          ),
          IconButton(
            icon: const Icon(Icons.add, size: 21),
            tooltip: '加一个',
            onPressed: _addSheet,
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(children: [
        if (!_overlayOk && _tools.isNotEmpty) _overlayHint(),
        Expanded(
          child: _loading
              ? const Center(
                  child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                          strokeWidth: 1.6, color: _kSub)))
              : (_tools.isEmpty
                  ? _empty()
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(14, 8, 14, 30),
                      children: [
                    _introLine(),
                    const SizedBox(height: 12),
                    for (final t in fresh) _row(t),
                    if (stale.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      _staleHeader(stale.length),
                      if (_staleOpen)
                        for (final t in stale) _row(t, dim: true),
                    ],
                    const SizedBox(height: 10),
                    _addTile(),
                  ],
                )),
        ),
      ]),
    );
  }

  /// 没开悬浮窗权限时说一句——不然「跳到外部 App 也有工具」这个功能
  /// 会静默失效，人只会觉得「说好的球呢」。
  Widget _overlayHint() {
    return GestureDetector(
      onTap: () async {
        await NativeClip.openOverlaySettings();
        // 从系统设置回来会重建，这里再查一次能及时把条收掉。
        await _checkOverlay();
      },
      child: Container(
        margin: const EdgeInsets.fromLTRB(14, 8, 14, 0),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xFF1F2937),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: const Color(0xFF374151)),
        ),
        child: const Row(children: [
          Icon(Icons.layers_outlined, size: 14, color: _kAmber),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              '想让工具跟到别的 App 上：去开「显示在其他应用上层」',
              style: TextStyle(fontSize: 11, color: _kInk),
            ),
          ),
          Icon(Icons.chevron_right, size: 15, color: _kSub),
        ]),
      ),
    );
  }

  Widget _introLine() => const Padding(
        padding: EdgeInsets.fromLTRB(2, 0, 2, 0),
        child: Text('主程序还是「打开 App」，这些是围着它转的配件',
            style: TextStyle(fontSize: 10.5, color: _kSub)),
      );

  Widget _staleHeader(int n) {
    return InkWell(
      onTap: () => setState(() => _staleOpen = !_staleOpen),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 8),
        child: Row(children: [
          Text('$n 个一个月没碰过',
              style: const TextStyle(fontSize: 10.5, color: Colors.white38)),
          const SizedBox(width: 4),
          Icon(_staleOpen ? Icons.expand_less : Icons.expand_more,
              size: 15, color: Colors.white38),
          const Spacer(),
          if (_staleOpen)
            GestureDetector(
              onTap: _purgeStale,
              child: const Text('都清掉',
                  style: TextStyle(fontSize: 10.5, color: _kRed)),
            ),
        ]),
      ),
    );
  }

  Future<void> _purgeStale() async {
    final stale = _tools.where((t) => t.isStale(_now)).toList();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _kCard,
        title: Text('清掉这 ${stale.length} 个？', style: const TextStyle(fontSize: 15)),
        content: const Text('一个月没点过，说明它们没进过场。删了随时能再加。',
            style: TextStyle(fontSize: 12, height: 1.6, color: _kSub)),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('算了', style: TextStyle(color: _kSub))),
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('清掉', style: TextStyle(color: _kRed))),
        ],
      ),
    );
    if (ok != true) return;
    for (final t in stale) {
      await ToolDb.remove(widget.db, t.id);
    }
    await _refresh();
  }

  Widget _row(RoutineTool t, {bool dim = false}) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: _kCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _kLine),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _use(t),
        // V6.9.1：长按就是「改一下」。
        // 以前长按弹一张菜单，改东西还要再点一次；真要删 / 钉 / 搬运，
        // 右边那颗 ⋯ 里有全套，不必占着长按这个最顺手的手势。
        onLongPress: () => _editTool(t),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 11, 4, 11),
          child: Row(children: [
            _thumb(t, dim: dim),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Flexible(
                        child: Text(t.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                color: dim ? _kSub : _kInk)),
                      ),
                      if (t.pinned) ...[
                        const SizedBox(width: 5),
                        const Icon(Icons.push_pin, size: 11, color: _kAmber),
                      ],
                    ]),
                    const SizedBox(height: 3),
                    Text(
                      '${t.kindLabel}${t.minTier > 0 ? ' · ${t.needLabel()}' : ''} · ${t.useCount > 0 ? '点过 ${t.useCount} 次' : t.lastUsedLabel(_now)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 10, color: Color(0xFF64748B)),
                    ),
                  ]),
            ),
            IconButton(
              icon: const Icon(Icons.more_vert, size: 18, color: _kSub),
              onPressed: () => _menuFor(t),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _thumb(RoutineTool t, {bool dim = false}) {
    final box = Container(
      width: 38,
      height: 38,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.04),
        borderRadius: BorderRadius.circular(9),
      ),
      child: Text(toolKindIcon(t.kind),
          style: TextStyle(fontSize: 17, color: dim ? _kSub : _kInk)),
    );
    if (!t.isImage) return box;
    return ClipRRect(
      borderRadius: BorderRadius.circular(9),
      child: Image.file(
        File(t.target),
        width: 38,
        height: 38,
        fit: BoxFit.cover,
        cacheWidth: 114,
        errorBuilder: (_, __, ___) => box,
      ),
    );
  }

  Widget _empty() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 40, 24, 30),
      children: [
        const Text('还没有辅助工具',
            style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w700,
                color: _kInk,
                letterSpacing: -0.3)),
        const SizedBox(height: 10),
        const Text(
          '玩的时候真正卡住人的，往往不是「进不去」，是「进去了不知道去哪」——\n'
          '地图工具、今天要刷的清单、上次记的配装，原来都散在收藏夹和截图里。',
          style: TextStyle(fontSize: 12, height: 1.8, color: _kSub),
        ),
        const SizedBox(height: 26),
        _bigButton('加第一个', Icons.add, _addSheet, primary: true),
        const SizedBox(height: 10),
        _bigButton(
          '先用「${toolKeywordOf(widget.routineName)} 攻略」开个头',
          Icons.search,
          _addSearch,
        ),
      ],
    );
  }

  Widget _bigButton(String label, IconData icon, VoidCallback onTap,
      {bool primary = false}) {
    return SizedBox(
      width: double.infinity,
      child: primary
          ? FilledButton.icon(
              onPressed: onTap,
              icon: Icon(icon, size: 17),
              label: Text(label,
                  style: const TextStyle(
                      fontSize: 13.5, fontWeight: FontWeight.w600)),
              style: FilledButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: Colors.black87,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(11)),
              ),
            )
          : OutlinedButton.icon(
              onPressed: onTap,
              icon: Icon(icon, size: 16, color: _kSub),
              label: Text(label,
                  style: const TextStyle(fontSize: 12, color: _kSub)),
              style: OutlinedButton.styleFrom(
                side: const BorderSide(color: Colors.white12),
                padding: const EdgeInsets.symmetric(vertical: 13),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(11)),
              ),
            ),
    );
  }

  Widget _addTile() {
    return InkWell(
      onTap: _addSheet,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 15),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.white12),
        ),
        child: const Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.add, size: 16, color: _kSub),
          SizedBox(width: 6),
          Text('再加一个', style: TextStyle(fontSize: 12, color: _kSub)),
        ]),
      ),
    );
  }
}

/// 勾选一批工具（从一个事件搬到另一个事件用）。
class _ToolPickSheet extends StatefulWidget {
  final List<RoutineTool> tools;
  final String sourceName;
  const _ToolPickSheet({required this.tools, required this.sourceName});

  @override
  State<_ToolPickSheet> createState() => _ToolPickSheetState();
}

class _ToolPickSheetState extends State<_ToolPickSheet> {
  final Set<int> _on = {};

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
          child: Row(children: [
            Expanded(
              child: Text('从「${widget.sourceName}」搬',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: _kInk)),
            ),
            Text('${_on.length} 个',
                style: const TextStyle(fontSize: 10.5, color: _kSub)),
          ]),
        ),
        Flexible(
          child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                for (final t in widget.tools)
                  CheckboxListTile(
                    value: _on.contains(t.id),
                    onChanged: (v) => setState(() {
                      if (v == true) {
                        _on.add(t.id);
                      } else {
                        _on.remove(t.id);
                      }
                    }),
                    dense: true,
                    activeColor: _kBlue,
                    checkColor: Colors.black,
                    title: Text(t.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12.5, color: _kInk)),
                    subtitle: Text('${t.kindLabel} · ${t.subtitle}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 10, color: _kSub)),
                    controlAffinity: ListTileControlAffinity.leading,
                  ),
              ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: _on.isEmpty
                  ? null
                  : () => Navigator.of(context).pop(_on.toList()),
              style: FilledButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: Colors.black87,
                disabledBackgroundColor: Colors.white10,
                padding: const EdgeInsets.symmetric(vertical: 13),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(11)),
              ),
              child: Text('搬 ${_on.length} 个过来',
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w600)),
            ),
          ),
        ),
      ]),
    );
  }
}

// ==================== 文本 / 图片 ====================

/// 只读看一段规划。执行页点进来，不让人误编辑。
/// 读一条笔记。
///
/// 复制在这里只做「节选」：整段抄走很少是想要的，想要的往往是其中一句——
/// 一句口令、一串坐标、一行注意事项。所以正文可选中，按钮只复制选中的那一段。
class ToolNoteReadPage extends StatefulWidget {
  final RoutineTool tool;
  final String routineName;
  const ToolNoteReadPage(
      {super.key, required this.tool, this.routineName = ''});

  @override
  State<ToolNoteReadPage> createState() => _ToolNoteReadPageState();
}

class _ToolNoteReadPageState extends State<ToolNoteReadPage> {
  /// 当前选区。
  TextSelection _sel = const TextSelection.collapsed(offset: 0);

  /// 最近一次真的选了一段。
  ///
  /// 点右上角那颗按钮会让正文失焦，有的机型会顺手把选区收掉；
  /// 记一份，人刚拖出来的那段就不会白拖。
  TextSelection _picked = const TextSelection.collapsed(offset: 0);

  TextSelection get _range =>
      (_sel.isValid && _sel.end > _sel.start) ? _sel : _picked;

  bool get _hasRange => _range.end > _range.start;

  Future<void> _copyPicked() async {
    final body = widget.tool.target;
    final a = _range.start.clamp(0, body.length);
    final b = _range.end.clamp(a, body.length);
    if (!_hasRange || b <= a) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('长按正文，拖出要复制的一段'),
          duration: Duration(seconds: 2)));
      return;
    }
    await Clipboard.setData(ClipboardData(text: body.substring(a, b)));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('复制了选中的 ${b - a} 个字'),
        duration: const Duration(seconds: 1)));
  }

  @override
  Widget build(BuildContext context) {
    final n = _hasRange ? _range.end - _range.start : 0;
    return Scaffold(
      backgroundColor: _kBg,
      appBar: AppBar(
        backgroundColor: _kBg,
        elevation: 0,
        title: Text(widget.tool.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 14)),
        actions: [
          TextButton(
            onPressed: _copyPicked,
            child: Text(
              n > 0 ? '复制这段 $n 字' : '选一段复制',
              style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: n > 0 ? FontWeight.w600 : FontWeight.w400,
                  color: n > 0 ? _kGreen : _kSub),
            ),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(22, 8, 22, 40),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText(
              widget.tool.target,
              onSelectionChanged: (sel, cause) {
                if (sel.start == _sel.start && sel.end == _sel.end) return;
                setState(() {
                  _sel = sel;
                  if (sel.end > sel.start) _picked = sel;
                });
              },
              style:
                  const TextStyle(fontSize: 13.5, height: 1.9, color: _kInk),
            ),
            const Padding(
              padding: EdgeInsets.only(top: 22),
              child: Text('长按正文拖出一段，右上角就只复制这一段',
                  style: TextStyle(fontSize: 10.5, color: Color(0xFF64748B))),
            ),
          ],
        ),
      ),
    );
  }
}

class ToolNoteEditPage extends StatefulWidget {
  final String title;
  final String initial;
  final Future<void> Function(String text) onSave;
  const ToolNoteEditPage({
    super.key,
    required this.title,
    required this.initial,
    required this.onSave,
  });

  @override
  State<ToolNoteEditPage> createState() => _ToolNoteEditPageState();
}

class _ToolNoteEditPageState extends State<ToolNoteEditPage> {
  late final TextEditingController _c =
      TextEditingController(text: widget.initial);
  bool _saving = false;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _kBg,
      appBar: AppBar(
        backgroundColor: _kBg,
        elevation: 0,
        title: Text(widget.title, style: const TextStyle(fontSize: 14)),
        actions: [
          TextButton(
            onPressed: _saving || _c.text.trim().isEmpty
                ? null
                : () async {
                    setState(() => _saving = true);
                    await widget.onSave(_c.text);
                    if (mounted) Navigator.of(context).pop(true);
                  },
            child: const Text('存',
                style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: _kGreen)),
          ),
          const SizedBox(width: 6),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.fromLTRB(18, 4, 18, 18),
        child: TextField(
          controller: _c,
          maxLines: null,
          expands: true,
          textAlignVertical: TextAlignVertical.top,
          autofocus: widget.initial.isEmpty,
          onChanged: (_) => setState(() {}),
          style: const TextStyle(fontSize: 13.5, height: 1.9, color: _kInk),
          decoration: const InputDecoration(
            hintText: '比如：今天只刷主线，体力留着晚上副本\n每天先领邮件再做日常',
            hintStyle: TextStyle(fontSize: 12.5, height: 1.8, color: Colors.white24),
            border: InputBorder.none,
          ),
        ),
      ),
    );
  }
}

class ToolImageViewer extends StatelessWidget {
  final String path;
  final String title;
  const ToolImageViewer({super.key, required this.path, this.title = ''});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        elevation: 0,
        title: Text(title, style: const TextStyle(fontSize: 13)),
      ),
      body: Center(
        child: InteractiveViewer(
          maxScale: 5,
          child: Image.file(
            File(path),
            errorBuilder: (_, __, ___) => const Padding(
              padding: EdgeInsets.all(24),
              child: Text('这张图读不到了，可能被清理了',
                  style: TextStyle(fontSize: 12, color: _kSub)),
            ),
          ),
        ),
      ),
    );
  }
}
