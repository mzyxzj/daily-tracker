// 素材库：视频流删掉之后，内容退到这里。
//
// 它不再承担「现在看什么」——那是事件的事。这里只回答一个很土的问题：
// 「我收的那些东西，放在哪，还剩多少没看」。
//
// 所以没有一屏一条、没有上下滑、没有自动播放。就是一列库，点进去是目录。
// 能做的就三件：粘链接进来、点开去原 App 看、长按改/删/换库。

import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';

import 'app_update.dart';
import 'content_fetch.dart';
import 'content_intake.dart';
import 'culture_focus.dart';
import 'culture_library.dart';
import 'culture_page.dart';
import 'culture_techtree.dart';

const Color _kBg = Color(0xFF0B0F17);
const Color _kInk = Color(0xFFF8FAFC);
const Color _kSub = Color(0xFF94A3B8);
const Color _kCard = Color(0xFF151B26);
const Color _kLine = Color(0xFF243044);
const Color _kBlue = Color(0xFF7DD3FC);
const Color _kAmber = Color(0xFFFBBF24);

class CultureShelfPage extends StatefulWidget {
  final Database db;
  const CultureShelfPage({super.key, required this.db});

  @override
  State<CultureShelfPage> createState() => _CultureShelfPageState();
}

class _CultureShelfPageState extends State<CultureShelfPage> {
  List<Map<String, dynamic>> _libs = [];
  List<Map<String, dynamic>> _hidden = [];
  Map<int, int> _total = {};
  Map<int, int> _unread = {};
  List _grades = [];
  int? _battery;
  bool _clipOn = true;
  int _hiddenItems = 0;
  bool _loading = true;

  int get _allItems => _total.values.fold(0, (a, b) => a + b);
  int get _allUnread => _unread.values.fold(0, (a, b) => a + b);

  @override
  void initState() {
    super.initState();
    _load(sync: true);
  }

  Future<void> _load({bool sync = false}) async {
    final db = widget.db;
    try {
      if (sync) {
        try {
          await syncLibrariesToTechTree(db);
        } catch (_) {}
      }
      final libs = await visibleLibs(db);
      final hidden = await hiddenLibs(db);
      final counts = await db.rawQuery('''
        SELECT lib_id, COUNT(*) total,
               SUM(CASE WHEN COALESCE(state, 0) <> 2 THEN 1 ELSE 0 END) unread
        FROM culture_items GROUP BY lib_id
      ''');
      final total = <int, int>{};
      final unread = <int, int>{};
      for (final r in counts) {
        final id = (r['lib_id'] as num?)?.toInt() ?? 0;
        total[id] = (r['total'] as num?)?.toInt() ?? 0;
        unread[id] = (r['unread'] as num?)?.toInt() ?? 0;
      }
      final grades =
          await db.query('culture_grades', orderBy: 'sort_order ASC, tier ASC');
      final batteryRaw = await CultureDb.getState(db, 'medical_battery_now');
      var clipOn = true;
      try {
        clipOn = await CultureDb.isClipEnabled(db);
      } catch (_) {}
      final visibleIds = {
        for (final l in libs) (l['id'] as num?)?.toInt() ?? 0
      };
      var hiddenItems = 0;
      for (final l in hidden) {
        final id = (l['id'] as num?)?.toInt() ?? 0;
        if (!visibleIds.contains(id)) hiddenItems += total[id] ?? 0;
      }
      if (!mounted) return;
      setState(() {
        _libs = libs;
        _hidden = hidden;
        _total = total;
        _unread = unread;
        _grades = grades;
        _battery = int.tryParse('${batteryRaw ?? ''}'.trim());
        _clipOn = clipOn;
        _hiddenItems = hiddenItems;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _snack(String s) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(s, style: const TextStyle(fontSize: 12.5)),
        backgroundColor: const Color(0xFF1B2230),
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.fromLTRB(14, 0, 14, 18),
        duration: const Duration(seconds: 2),
      ));
  }

  Future<void> _openLib(Map<String, dynamic> lib) async {
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => CultureLibraryPage(
        db: widget.db,
        lib: Map<String, dynamic>.from(lib),
        grades: _grades,
      ),
    ));
    await _load();
  }

  /// 粘链接进来。识别不出平台也能存，只是没有封面。
  Future<void> _import() async {
    if (_libs.isEmpty) {
      _snack('规划里还没有「科技树」节点，先建库再引进');
      return;
    }
    final ctrl = TextEditingController();
    final raw = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: _kCard,
        title: const Text('粘一条链接', style: TextStyle(fontSize: 15.5)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLines: 3,
          minLines: 1,
          style: const TextStyle(fontSize: 13, color: _kInk),
          decoration: InputDecoration(
            hintText: 'B站 / 抖音 / 小红书 / 公众号 都行',
            hintStyle: const TextStyle(fontSize: 12, color: Colors.white24),
            filled: true,
            fillColor: Colors.white.withOpacity(0.04),
            border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide.none),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('取消', style: TextStyle(color: _kSub))),
          TextButton(
              onPressed: () => Navigator.pop(c, ctrl.text.trim()),
              child: const Text('下一步', style: TextStyle(color: _kBlue))),
        ],
      ),
    );
    ctrl.dispose();
    if (raw == null || raw.isEmpty) return;
    final share = parseShareText(raw);
    if (share.url.isEmpty) {
      _snack('这段里没有链接');
      return;
    }
    if (!mounted) return;
    final libs = await widget.db.query('culture_libraries',
        where: 'hidden = 0', orderBy: 'sort_order ASC, id ASC');
    if (libs.isEmpty) {
      _snack('规划里还没有「科技树」节点，先建库再引进');
      return;
    }
    if (!mounted) return;
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ContentIntakeSheet(
        db: widget.db,
        share: share,
        libs: libs,
        grades: _grades,
        battery: _battery,
      ),
    );
    if (ok == true) {
      _snack('收进库了');
      await _load();
    }
  }

  /// 手动填一条：链接不标准、或者只是记一句话时用。
  Future<void> _manual() async {
    if (_libs.isEmpty) {
      _snack('先去规划里建一个科技树节点');
      return;
    }
    final libId = (_libs.first['id'] as num?)?.toInt() ?? 0;
    // 这个表单本来就是「从底部升起来」的样子，push 成整页会变成一张没有返回键的白纸。
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => CultureItemSheet(
        db: widget.db,
        libs: _libs,
        grades: _grades,
        libId: libId,
      ),
    );
    await _load();
  }

  Future<void> _syncTree() async {
    try {
      final r = await syncLibrariesToTechTree(widget.db);
      await _load();
      final bits = <String>[];
      if (r.created > 0) bits.add('补建 ${r.created} 个');
      if (r.shown > 0) bits.add('放回 ${r.shown} 个');
      if (r.hidden > 0) bits.add('收起 ${r.hidden} 个');
      if (r.removed > 0) bits.add('清掉 ${r.removed} 个空库');
      _snack(bits.isEmpty ? '和科技树一致' : bits.join(' · '));
    } catch (_) {
      _snack('同步没跑通，稍后再试');
    }
  }

  /// 关掉容易，打开也得有路——之前那个开关跟着视频流一起被删了。
  Future<void> _toggleClip() async {
    final next = !_clipOn;
    await CultureDb.setClipEnabled(widget.db, next);
    if (!mounted) return;
    setState(() => _clipOn = next);
    _snack(next ? '复制链接后切回来，会问你要不要收' : '不再自动问，粘链接仍可手动收');
  }

  Future<void> _openHidden() async {
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => CultureHiddenLibsPage(db: widget.db, onChanged: _load),
    ));
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _kBg,
      appBar: AppBar(
        backgroundColor: _kBg,
        elevation: 0,
        title: const Text('素材库',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        actions: [
          IconButton(
            onPressed: _import,
            icon: const Icon(Icons.add_link, size: 20),
            color: _kSub,
            tooltip: '粘链接',
          ),
          PopupMenuButton<String>(
            color: _kCard,
            icon: const Icon(Icons.more_vert, size: 19, color: _kSub),
            onSelected: (v) {
              if (v == 'manual') _manual();
              if (v == 'sync') _syncTree();
              if (v == 'hidden') _openHidden();
              if (v == 'clip') _toggleClip();
              if (v == 'update') showUpdateDialog(context);
            },
            itemBuilder: (_) => [
              const PopupMenuItem(
                  value: 'manual',
                  child: Text('手动填一条',
                      style: TextStyle(fontSize: 13, color: _kInk))),
              const PopupMenuItem(
                  value: 'sync',
                  child: Text('对一遍科技树',
                      style: TextStyle(fontSize: 13, color: _kInk))),
              PopupMenuItem(
                  value: 'clip',
                  child: Row(children: [
                    Icon(_clipOn ? Icons.content_paste : Icons.content_paste_off,
                        size: 15, color: _kSub),
                    const SizedBox(width: 10),
                    Text(_clipOn ? '剪贴板识别：开' : '剪贴板识别：关',
                        style: const TextStyle(fontSize: 13, color: _kInk)),
                  ])),
              if (_hidden.isNotEmpty)
                const PopupMenuItem(
                    value: 'hidden',
                    child: Text('不在树上的库',
                        style: TextStyle(fontSize: 13, color: _kInk))),
              const PopupMenuDivider(),
              PopupMenuItem(
                  value: 'update',
                  child: Row(children: const [
                    Icon(Icons.system_update_alt, size: 15, color: _kSub),
                    SizedBox(width: 10),
                    Text('检查更新',
                        style: TextStyle(fontSize: 13, color: _kInk)),
                  ])),
            ],
          ),
        ],
      ),
      body: _loading
          ? const Center(
              child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2, color: _kSub)))
          : RefreshIndicator(
              onRefresh: () => _load(),
              color: _kSub,
              backgroundColor: _kCard,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 28),
                children: [
                  Text(
                    '${_libs.length} 个库 · $_allItems 条 · 还没看 $_allUnread',
                    style: const TextStyle(fontSize: 11, color: _kSub),
                  ),
                  const SizedBox(height: 4),
                  const Text('素材只服务事件。想刷的时候，回「今天」看它给你安排了什么。',
                      style: TextStyle(
                          fontSize: 10.5, height: 1.6, color: Colors.white30)),
                  const SizedBox(height: 16),
                  if (_libs.isEmpty) _empty() else ..._libRows(),
                  const SizedBox(height: 18),
                  Row(children: [
                    TextButton.icon(
                      onPressed: _syncTree,
                      icon: const Icon(Icons.account_tree_outlined,
                          size: 15, color: _kSub),
                      label: const Text('对一遍科技树',
                          style: TextStyle(fontSize: 12, color: _kSub)),
                    ),
                    const Spacer(),
                    if (_hidden.isNotEmpty)
                      TextButton(
                        onPressed: _openHidden,
                        child: Text(
                            '${_hidden.length} 个库不在树上 · $_hiddenItems 条',
                            style: const TextStyle(
                                fontSize: 11.5, color: _kAmber)),
                      ),
                  ]),
                ],
              ),
            ),
    );
  }

  List<Widget> _libRows() {
    return [
      for (final lib in _libs)
        _libRow(
          icon: '${lib['icon'] ?? '📚'}',
          name: '${lib['name'] ?? ''}',
          note: '${lib['note'] ?? ''}',
          total: _total[(lib['id'] as num?)?.toInt() ?? 0] ?? 0,
          unread: _unread[(lib['id'] as num?)?.toInt() ?? 0] ?? 0,
          onTap: () => _openLib(lib),
        ),
    ];
  }

  Widget _libRow({
    required String icon,
    required String name,
    required String note,
    required int total,
    required int unread,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: _kCard,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 13, 10, 13),
            child: Row(children: [
              Text(icon.isEmpty ? '📚' : icon,
                  style: const TextStyle(fontSize: 19)),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name,
                        style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: _kInk)),
                    if (note.trim().isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(note,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style:
                              const TextStyle(fontSize: 10.5, color: _kSub)),
                    ],
                  ],
                ),
              ),
              Text(total == 0 ? '空' : '$total 条',
                  style: const TextStyle(fontSize: 11, color: _kSub)),
              if (unread > 0) ...[
                const SizedBox(width: 6),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: _kBlue.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Text('未看 $unread',
                      style: const TextStyle(fontSize: 9.5, color: _kBlue)),
                ),
              ],
              const Icon(Icons.chevron_right, size: 18, color: Colors.white24),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _empty() {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 26, horizontal: 16),
      decoration: BoxDecoration(
        color: _kCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _kLine),
      ),
      child: Column(children: [
        const Text('还没有库',
            style: TextStyle(fontSize: 14, color: _kInk)),
        const SizedBox(height: 6),
        const Text('库是从「规划 → 科技树」长出来的。先去建一个节点，再回来收东西。',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 11, height: 1.7, color: _kSub)),
        const SizedBox(height: 14),
        FilledButton(
          onPressed: _syncTree,
          style: FilledButton.styleFrom(
            backgroundColor: Colors.white,
            foregroundColor: Colors.black87,
          ),
          child: const Text('对一遍科技树', style: TextStyle(fontSize: 12.5)),
        ),
      ]),
    );
  }
}
