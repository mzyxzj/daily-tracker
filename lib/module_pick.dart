// 事件步骤的「去处」：从别的模块里挑一小块。
//
// 以前步骤只能是一句话；跳转另存在工具库里，而且只能跳到模块这一级。
// 可真实情况是「这一步就是去家庭里跟老婆说几句」——去处应该长在步骤上：
// 录的时候只编辑这一段，做的时候只打开这一块，回来接着下一步。
//
// 编码直接复用 NavIntent（`today:focus`、`family:12`），和工具库的老数据同一套，
// 不用再学一个格式，也不用迁移。

import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';

import 'nav_intent.dart';

const Color _kCard = Color(0xFF151B26);
const Color _kInk = Color(0xFFF8FAFC);
const Color _kSub = Color(0xFF94A3B8);
const Color _kBlue = Color(0xFF7DD3FC);

class _Mod {
  final String tab;
  final String name;
  final String icon;
  final String hint;
  const _Mod(this.tab, this.name, this.icon, this.hint);
}

const List<_Mod> _mods = [
  _Mod(NavIntent.kRoutine, '常规执行', '◉', '日程打卡'),
  _Mod(NavIntent.kFocusExec, '聚焦执行', '◎', '战略聚焦'),
  _Mod(NavIntent.kSearch, '查找', '⌕', '带一个关键词'),
  _Mod(NavIntent.kFamily, '家庭', '♡', '具体某个人'),
  _Mod(NavIntent.kEmpire, '帝国', '♜', '就到首页'),
  _Mod(NavIntent.kPlan, '规划', '▤', '就到首页'),
  _Mod(NavIntent.kCulture, '文化', '▣', '素材库 / 事件管理'),
  _Mod(NavIntent.kMedical, '医疗', '✚', '急救 / 治疗 / 预防'),
  _Mod(NavIntent.kReflect, '反思', '↺', '问一句 / 今日复盘 / 实验'),
];

_Mod? _modOf(String tab) {
  for (final m in _mods) {
    if (m.tab == tab) return m;
  }
  return null;
}

/// 今日那四个小模块的名字。和 TodayPage 的 section 参数一一对应。
const Map<String, String> _todaySections = {
  'summary': '概览',
  'status': '状态',
  'focus': '焦点',
  'schedule': '日程',
};

/// 医疗那三件事，和 MedicalPage 的 initialTab 对应。
const Map<String, String> _medicalTabs = {
  'emergency': '急救',
  'treat': '治疗',
  'prevent': '预防',
};

/// 文化那两块。素材库是原料，事件管理是脚本——做一件事时两处都可能要翻。
const Map<String, String> _cultureParts = {
  'shelf': '素材库',
  'routines': '事件管理',
};

const Map<String, String> _reflectParts = {
  'ask': '问一句',
  'review': '今日复盘',
  'experiments': '实验',
};

/// `today:focus` → 「今日 · 焦点」。给工具卡、步骤副标题用。
///
/// 家庭 / 文化带的是 id，这里查不到名字——所以步骤里另存了 goLabel，
/// 显示时优先用它。这个函数只负责「不上数据库也能读出个大概」。
String describeGo(String go) {
  final it = NavIntent.parse(go);
  if (it == null) return '';
  final m = _modOf(it.tab);
  final name = m?.name ?? NavIntent.labelOf(it.tab);
  var a = '${it.arg ?? ''}'.trim();
  if (it.tab == NavIntent.kRoutine || it.tab == NavIntent.kFocusExec) {
    final y = a == 'y' || a.startsWith('y:');
    return y ? '$name · 昨天' : name;
  }
  if (it.tab == NavIntent.kToday) {
    // 今日的 arg 可能是「y」或「y:focus」——开头带 y 表示昨天。
    // 老数据 today:focus 没有前缀，仍然是今天。
    var day = '';
    if (a == 'y') {
      day = '昨天';
      a = '';
    } else if (a.startsWith('y:')) {
      day = '昨天';
      a = a.substring(2);
    }
    if (a.isEmpty) return day.isEmpty ? name : '$name · $day';
    final sec = _todaySections[a] ?? a;
    return day.isEmpty ? '$name · $sec' : '$name · $day · $sec';
  }
  if (a.isEmpty) return name;
  if (it.tab == NavIntent.kMedical) return '$name · ${_medicalTabs[a] ?? a}';
  if (it.tab == NavIntent.kCulture) return '$name · ${_cultureParts[a] ?? a}';
  if (it.tab == NavIntent.kReflect) return '$name · ${_reflectParts[a] ?? a}';
  if (it.tab == NavIntent.kSearch) return '$name · $a';
  return name;
}

/// 挑出来的去处：编码 + 人话。
class ModuleTarget {
  final NavIntent nav;

  /// 「家庭 · 老婆」。存进 RoutineStep.goLabel，改名后旧步骤仍读得懂。
  final String label;
  const ModuleTarget(this.nav, this.label);
}

/// 弹一层选去处。用户在任意一层取消都返回 null。
Future<ModuleTarget?> pickModuleTarget(BuildContext context, Database db) {
  return showModalBottomSheet<ModuleTarget>(
    context: context,
    backgroundColor: _kCard,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
    builder: (_) => _PickSheet(db: db),
  );
}

class _PickSheet extends StatefulWidget {
  final Database db;
  const _PickSheet({required this.db});
  @override
  State<_PickSheet> createState() => _PickSheetState();
}

class _PickSheetState extends State<_PickSheet> {
  _Mod? _cur;

  /// 今日那块选了「昨天」。默认今天；只在今日的二级页里有效。
  bool _yesterday = false;

  /// 今日 / 常规执行 / 聚焦执行：都能切「昨天」。
  static bool _isDayTab(String tab) =>
      tab == NavIntent.kToday ||
      tab == NavIntent.kRoutine ||
      tab == NavIntent.kFocusExec;

  /// 二级列表：家庭的人、文化的素材要查库，别的直接在内存里给。
  bool _loading = false;
  List<MapEntry<String, String>> _items = const [];
  final TextEditingController _q = TextEditingController();

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  Future<void> _open(_Mod m) async {
    setState(() {
      _cur = m;
      _yesterday = false;
      _items = const [];
      _loading = true;
    });
    final items = <MapEntry<String, String>>[];
    if (m.tab == NavIntent.kToday) {
      items.addAll(_todaySections.entries.map((e) => MapEntry(e.key, e.value)));
    } else if (m.tab == NavIntent.kMedical) {
      items.addAll(_medicalTabs.entries.map((e) => MapEntry(e.key, e.value)));
    } else if (m.tab == NavIntent.kFamily) {
      try {
        final rows = await widget.db.query('modules',
            columns: ['id', 'title'],
            where: 'is_member = 1',
            orderBy: 'sort_order ASC, id ASC');
        for (final r in rows) {
          items.add(MapEntry('${r['id']}', '${r['title'] ?? ''}'));
        }
      } catch (_) {}
    } else if (m.tab == NavIntent.kCulture) {
      items.addAll(_cultureParts.entries);
    } else if (m.tab == NavIntent.kReflect) {
      items.addAll(_reflectParts.entries);
    }
    if (!mounted) return;
    setState(() {
      _items = items;
      _loading = false;
    });
  }

  void _take(_Mod m, String? arg, String? name) {
    var a = arg ?? '';
    final parts = <String>[m.name];
    if (m.tab == NavIntent.kToday && _yesterday) {
      // 今天保持老编码（today:focus），昨天加前缀（today:y:focus），
      // 这样旧版本的事件、旧工具里的 today:focus 不用动。
      a = a.isEmpty ? 'y' : 'y:$a';
      parts.add('昨天');
    } else if (_isDayTab(m.tab) && _yesterday) {
      a = a.isEmpty ? 'y' : 'y:$a';
      parts.add('昨天');
    }
    if (name != null && name.isNotEmpty) parts.add(name);
    Navigator.pop(
        context,
        ModuleTarget(
          NavIntent(m.tab, a.isEmpty ? null : a),
          parts.join(' · '),
        ));
  }

  Widget _header(String title, {bool back = false}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 10, 6),
      child: Row(children: [
        if (back)
          IconButton(
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            icon: const Icon(Icons.chevron_left, size: 20, color: _kSub),
            onPressed: () => setState(() {
              _cur = null;
              _items = const [];
            }),
          ),
        Expanded(
          child: Text(title,
              style: const TextStyle(
                  fontSize: 13.5, fontWeight: FontWeight.w700, color: _kInk)),
        ),
        if (back)
          TextButton(
            onPressed: () => _take(_cur!, null, null),
            child: Text(
                _isDayTab(_cur!.tab) && _yesterday
                    ? '就打开昨天'
                    : '就打开${_cur!.name}',
                style: const TextStyle(fontSize: 11.5, color: _kBlue)),
          ),
      ]),
    );
  }

  /// 今天 / 昨天。看昨天的今日页是常事：补昨晚没填的日程、回看昨天漏了什么。
  Widget _dayChip(String label, bool y) {
    final on = _yesterday == y;
    return Material(
      color: on ? _kBlue.withOpacity(0.16) : Colors.white.withOpacity(0.03),
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        borderRadius: BorderRadius.circular(9),
        onTap: () => setState(() => _yesterday = y),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 9),
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: on ? FontWeight.w600 : FontWeight.w400,
                  color: on ? _kBlue : _kSub),
            ),
          ),
        ),
      ),
    );
  }

  Widget _tile({
    required String title,
    String sub = '',
    VoidCallback? onTap,
  }) {
    return Material(
      color: Colors.white.withOpacity(0.03),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          child: Row(children: [
            Expanded(
              child: Text(title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13, color: _kInk)),
            ),
            if (sub.isNotEmpty)
              Text(sub, style: const TextStyle(fontSize: 10.5, color: _kSub)),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final m = _cur;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.78),
        child: Padding(
          padding:
              EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
          child: m == null ? _grid() : _list(m),
        ),
      ),
    );
  }

  Widget _grid() {
    return Column(mainAxisSize: MainAxisSize.min, children: [
      _header('这一步去哪儿做'),
      const Padding(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 10),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text('只开出那一小块，做完回来接着下一步',
              style: TextStyle(fontSize: 11, color: _kSub)),
        ),
      ),
      Flexible(
        child: GridView.count(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 18),
          crossAxisCount: 2,
          mainAxisSpacing: 8,
          crossAxisSpacing: 8,
          childAspectRatio: 2.5,
          children: [
            for (final m in _mods)
              Material(
                color: Colors.white.withOpacity(0.03),
                borderRadius: BorderRadius.circular(12),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => _open(m),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(children: [
                      Text(m.icon,
                          style: const TextStyle(fontSize: 15, color: _kBlue)),
                      const SizedBox(width: 9),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(m.name,
                                style: const TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: _kInk)),
                            Text(m.hint,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 10, color: _kSub)),
                          ],
                        ),
                      ),
                    ]),
                  ),
                ),
              ),
          ],
        ),
      ),
    ]);
  }

  Widget _list(_Mod m) {
    if (m.tab == NavIntent.kSearch) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(0, 0, 0, 12),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          _header('查找 · 搜什么', back: true),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
            child: TextField(
              controller: _q,
              autofocus: true,
              style: const TextStyle(fontSize: 14, color: _kInk),
              decoration: InputDecoration(
                hintText: '一个词就够，比如「睡眠」',
                hintStyle:
                    const TextStyle(fontSize: 12.5, color: Colors.white24),
                filled: true,
                fillColor: Colors.white.withOpacity(0.04),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide.none,
                ),
              ),
              onSubmitted: (v) => _take(m, v.trim(), v.trim()),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: () => _take(m, _q.text.trim(), _q.text.trim()),
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: Colors.black87,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                child: const Text('定了', style: TextStyle(fontSize: 13)),
              ),
            ),
          ),
        ]),
      );
    }
    return Column(mainAxisSize: MainAxisSize.min, children: [
      _header('${m.name} · 哪一块', back: true),
      if (_isDayTab(m.tab))
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
          child: Row(children: [
            Expanded(child: _dayChip('今天', false)),
            const SizedBox(width: 6),
            Expanded(child: _dayChip('昨天', true)),
          ]),
        ),
      if (_loading)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 26),
          child: SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2, color: _kBlue)),
        )
      else if (_items.isEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 20),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              m.tab == NavIntent.kFamily
                  ? '家庭里还没添加人。先加一个，或者只打开家庭页。'
                  : (m.tab == NavIntent.kCulture
                      ? '素材库还是空的。先存几条，或者只打开文化页。'
                      : '这里没有更细的划分，只能到首页。'),
              style: const TextStyle(fontSize: 11.5, height: 1.6, color: _kSub),
            ),
          ),
        )
      else
        Flexible(
          child: ListView.separated(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(14, 2, 14, 18),
            itemCount: _items.length,
            separatorBuilder: (_, __) => const SizedBox(height: 6),
            itemBuilder: (c, i) {
              final e = _items[i];
              return _tile(
                title: e.value,
                onTap: () => _take(m, e.key, e.value),
              );
            },
          ),
        ),
    ]);
  }
}

/// 执行页点「去」时怎么打开那个子页。
///
/// 放在这里当全局钩子，是因为各模块页都定义在 main.dart 里，
/// 执行页直接 import 它会绕成一团。MainShell 启动时把实现挂上来。
///
/// [step] 是顶部那条要显示的话：「第 2 步 · 和家里聊几句」。
typedef ModulePeekOpener = Future<void>
    Function(BuildContext context, NavIntent intent, {required String step});

ModulePeekOpener? openModulePeek;
