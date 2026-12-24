// 工具箱：所有事件挂的工具，一屏看全。
//
// 单件事的工具库在推荐卡上长按就能开，但那要「先刚好被推送到那件事」。
// 想给某件事补个链接、或者临时翻一下上周存的配装图，路径不该经过推荐算法。
// 所以主界面左滑到这里：按事件排，谁最近动过谁在上面，点一行就进它的工具库。
//
// 这不是「工具总列表」——工具离开事件就没有意义（一张地图只对某个本有用）。
// 所以排序和分组都按事件走，工具只做预览。

import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';

import 'event_domain.dart';
import 'event_icons.dart';
import 'routine.dart';
import 'routine_tool.dart';
import 'routine_tools.dart';

const Color _kTbBg = Color(0xFFF8FAFC);
const Color _kTbInk = Color(0xFF0F172A);
const Color _kTbSub = Color(0xFF64748B);
const Color _kTbLine = Color(0xFFE2E8F0);
const Color _kTbAccent = Color(0xFF0D9488);

class ToolboxPage extends StatefulWidget {
  final Database db;

  /// 测试注入，别让「3 天前」跟着真实日期漂。
  final DateTime? now;

  const ToolboxPage({super.key, required this.db, this.now});

  @override
  State<ToolboxPage> createState() => _ToolboxPageState();
}

/// 一行 = 一件事 + 它挂着的工具。
class _TbRow {
  final RoutineDef r;
  final List<RoutineTool> tools;
  final String lastUsed;
  const _TbRow(this.r, this.tools, this.lastUsed);
}

class _ToolboxPageState extends State<ToolboxPage> {
  List<RoutineDef> _routines = [];
  Map<int, List<RoutineTool>> _byRoutine = {};
  bool _loading = true;
  final TextEditingController _q = TextEditingController();
  String _query = '';

  DateTime get _now => widget.now ?? DateTime.now();

  @override
  void initState() {
    super.initState();
    _q.addListener(_onQuery);
    _load();
  }

  void _onQuery() {
    final v = _q.text.trim();
    if (v == _query) return;
    setState(() => _query = v);
  }

  @override
  void dispose() {
    _q
      ..removeListener(_onQuery)
      ..dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final rs = await RoutineDb.load(widget.db);
      final ts = await ToolDb.listAll(widget.db);
      if (!mounted) return;
      final m = <int, List<RoutineTool>>{};
      for (final t in ts) {
        m.putIfAbsent(t.routineId, () => []).add(t);
      }
      setState(() {
        _routines = rs.where((r) => r.enabled).toList();
        _byRoutine = m;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  int get _toolCount {
    var n = 0;
    for (final r in _routines) {
      n += _byRoutine[r.id]?.length ?? 0;
    }
    return n;
  }

  List<_TbRow> get _rows {
    final q = _query.toLowerCase();
    final out = <_TbRow>[];
    for (final r in _routines) {
      final tools = _byRoutine[r.id] ?? const <RoutineTool>[];
      if (q.isNotEmpty) {
        final hit = r.name.toLowerCase().contains(q) ||
            domainName(r.domain).contains(q) ||
            tools.any((t) =>
                t.title.toLowerCase().contains(q) ||
                t.note.toLowerCase().contains(q));
        if (!hit) continue;
      }
      var last = '';
      for (final t in tools) {
        if (t.lastUsedAt.compareTo(last) > 0) last = t.lastUsedAt;
      }
      out.add(_TbRow(r, tools, last));
    }
    out.sort((a, b) {
      // 有东西的在前：这里来的人多半是「去某件事那儿翻点什么」，
      // 空事件留着是为了能新建，不该占开头的位置。
      if (a.tools.isEmpty != b.tools.isEmpty) return a.tools.isEmpty ? 1 : -1;
      final c = b.lastUsed.compareTo(a.lastUsed);
      if (c != 0) return c;
      final d = b.tools.length.compareTo(a.tools.length);
      if (d != 0) return d;
      return a.r.name.compareTo(b.r.name);
    });
    return out;
  }

  Future<void> _open(RoutineDef r, {bool add = false}) async {
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => RoutineToolsPage(
        db: widget.db,
        routineId: r.id,
        routineName: r.name,
        autoAdd: add,
        now: widget.now,
      ),
    ));
    if (mounted) await _load();
  }

  String _ago(String iso) {
    final t = DateTime.tryParse(iso);
    if (t == null) return '';
    final d = _now.difference(t);
    if (d.isNegative) return '';
    if (d.inMinutes < 1) return '刚动过';
    if (d.inMinutes < 60) return '${d.inMinutes} 分钟前';
    if (d.inHours < 24) return '${d.inHours} 小时前';
    if (d.inDays < 30) return '${d.inDays} 天前';
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final rows = _loading ? const <_TbRow>[] : _rows;
    return Scaffold(
      backgroundColor: _kTbBg,
      appBar: AppBar(
        backgroundColor: _kTbBg,
        surfaceTintColor: _kTbBg,
        elevation: 0,
        toolbarHeight: 48,
        titleSpacing: 16,
        title: const Row(children: [
          Text('🧰 工具箱',
              style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: _kTbInk)),
        ]),
      ),
      body: _loading
          ? const Center(
              child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: _kTbSub)))
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _searchBar(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 10, 18, 4),
                  child: Row(children: [
                    Text('${_routines.length} 件事 · $_toolCount 件工具',
                        style: const TextStyle(
                            fontSize: 11, color: _kTbSub)),
                    const Spacer(),
                    if (_query.isEmpty)
                      const Text('最近动过在上',
                          style: TextStyle(fontSize: 10.5, color: _kTbSub)),
                  ]),
                ),
                Expanded(
                  child: rows.isEmpty ? _empty() : _list(rows),
                ),
                const Padding(
                  padding: EdgeInsets.only(bottom: 6),
                  child: Text('向右滑回「现在」',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 10, color: Color(0xFF94A3B8))),
                ),
              ],
            ),
    );
  }

  Widget _searchBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 0),
      child: TextField(
        controller: _q,
        textInputAction: TextInputAction.search,
        style: const TextStyle(fontSize: 13.5, color: _kTbInk),
        decoration: InputDecoration(
          isDense: true,
          filled: true,
          fillColor: Colors.white,
          prefixIcon:
              const Icon(Icons.search, size: 18, color: Color(0xFF94A3B8)),
          prefixIconConstraints:
              const BoxConstraints(minWidth: 36, minHeight: 36),
          hintText: '搜事件，或工具名（「地图」「配装」）',
          hintStyle: const TextStyle(fontSize: 12.5, color: Color(0xFF9CA3AF)),
          contentPadding: const EdgeInsets.symmetric(vertical: 11),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: _kTbLine),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: _kTbLine),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: _kTbAccent, width: 1.2),
          ),
        ),
      ),
    );
  }

  Widget _list(List<_TbRow> rows) {
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(0, 2, 0, 10),
      itemCount: rows.length,
      itemBuilder: (_, i) => _row(rows[i]),
    );
  }

  Widget _row(_TbRow row) {
    final r = row.r;
    final n = row.tools.length;
    final ago = _ago(row.lastUsed);
    final sub = n == 0
        ? '${domainIcon(r.domain)} ${domainName(r.domain)} · 还没工具'
        : '${domainIcon(r.domain)} ${domainName(r.domain)} · $n 件'
            '${ago.isEmpty ? '' : ' · $ago'}';
    final icon = r.icon.trim().isEmpty ? domainIcon(r.domain) : r.icon.trim();
    return InkWell(
      onTap: () => _open(r, add: n == 0),
      child: Container(
        margin: const EdgeInsets.fromLTRB(14, 5, 14, 5),
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: _kTbLine),
        ),
        child: Row(children: [
          Container(
            width: 34,
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
                color: const Color(0xFFF1F5F9),
                borderRadius: BorderRadius.circular(9)),
            // 事件图标可能是 ev:xxx（插画）也可能是老 emoji，统一交给
            // EventIcon 判断——直接 Text 会把 ev:update 当字打出来。
            child: EventIcon(icon, size: 26, fallbackFontSize: 16),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(r.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: _kTbInk)),
                const SizedBox(height: 2),
                Text(sub,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11, color: _kTbSub)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (n == 0)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: _kTbLine)),
              child: const Text('＋ 加',
                  style: TextStyle(fontSize: 11, color: _kTbAccent)),
            )
          else ...[
            Text('$n',
                style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: _kTbAccent)),
            const Icon(Icons.chevron_right, size: 17, color: Color(0xFFCBD5E1)),
          ],
        ]),
      ),
    );
  }

  Widget _empty() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(30),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('🧰', style: TextStyle(fontSize: 32)),
            const SizedBox(height: 12),
            Text(_query.isEmpty ? '还没有事件' : '没有匹配的事件',
                style: const TextStyle(
                    fontSize: 14, fontWeight: FontWeight.w600, color: _kTbInk)),
            const SizedBox(height: 6),
            Text(
              _query.isEmpty
                  ? '工具挂在事件上。先去「现在」加一件，再回来给它配东西。'
                  : '换个词试试，或者清空搜索看全部。',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 11.5, height: 1.6, color: _kTbSub),
            ),
          ],
        ),
      ),
    );
  }
}
