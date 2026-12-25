// 十个模块，收进一个抽屉里。
//
// 底部那排 tab 去掉了：主页面只回答一件事——「现在干什么」。其余的
// 常规执行、聚焦执行、查找、家庭、帝国、规划、反思、文化、医疗不是并排的功能，
// 是这件事需要时的去处。并排摆着，人就会在十个入口之间来回看，决策压力回来了。
//
// 抽屉从左、右边缘都能划出来（同一个内容挂两边）：右手持机的人拇指在右边，
// 左手持机的人在左边，不该让人先记「往哪边划」。
//
// 抽屉里保留一条电量：它是这一整套东西的开关，划出来就能顺手改一档，
// 不用先回「现在」。但真正记录的地方只有一个，还是「现在」页那三个 chip。

import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';

import 'battery.dart';
import 'nav_intent.dart';

const Color _kInk = Color(0xFF111827);
const Color _kSub = Color(0xFF6B7280);
const Color _kLine = Color(0xFFE7E5E4);
const Color _kBg = Color(0xFFFAFAF9);

class ModuleEntry {
  final String tab;
  final IconData icon;
  final String name;
  final String hint;
  const ModuleEntry(this.tab, this.icon, this.name, this.hint);
}

/// 顺序就是「从最常用到最少用」。和 MainShell 的 pages 一一对应。
const List<ModuleEntry> kModules = [
  ModuleEntry(NavIntent.kNow, Icons.bolt_outlined, '现在', '这个点该做什么'),
  ModuleEntry(NavIntent.kRoutine, Icons.check_circle_outline, '常规执行', '无阻力且有大作用的事'),
  ModuleEntry(NavIntent.kFocusExec, Icons.gps_fixed, '聚焦执行', '需要分解阻力的有单次重大或持续收益的事'),
  ModuleEntry(NavIntent.kSearch, Icons.search, '查找', '素材里找东西'),
  ModuleEntry(NavIntent.kFamily, Icons.home_outlined, '家庭', '人和他们的模块'),
  ModuleEntry(NavIntent.kEmpire, Icons.account_balance_outlined, '帝国', '繁荣度怎么长'),
  ModuleEntry(NavIntent.kPlan, Icons.account_tree_outlined, '规划', '科技树与目标'),
  ModuleEntry(NavIntent.kReflect, Icons.psychology_outlined, '反思', '问一句 / 今日复盘 / 实验'),
  ModuleEntry(NavIntent.kCulture, Icons.event_note_outlined, '文化', '素材库 · 事件管理'),
  ModuleEntry(NavIntent.kMedical, Icons.medical_services_outlined, '医疗', '治疗 · 急救 · 预防'),
];

class ModulesDrawer extends StatefulWidget {
  final Database db;
  final String current;
  final ValueChanged<String> onPick;

  /// true = 当成整页用（从右边推进来的那一页），选完 pop 回选中的 tab。
  /// false = 挂在 Scaffold 的 drawer 上，选完直接切页。
  final bool fullPage;

  const ModulesDrawer({
    super.key,
    required this.db,
    required this.current,
    required this.onPick,
    this.fullPage = false,
  });

  @override
  State<ModulesDrawer> createState() => _ModulesDrawerState();
}

class _ModulesDrawerState extends State<ModulesDrawer> {
  int _tier = 1;

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    try {
      final t = await BatteryDb.current(widget.db, DateTime.now());
      if (mounted) setState(() => _tier = t);
    } catch (_) {}
  }

  Future<void> _setTier(int i) async {
    setState(() => _tier = i);
    await BatteryDb.set(widget.db, i, source: 'drawer');
  }

  @override
  Widget build(BuildContext context) {
    if (widget.fullPage) {
      return SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: IconButton(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                icon: const Icon(Icons.arrow_back, size: 20, color: _kSub),
                tooltip: '回去',
                onPressed: () => Navigator.of(context).pop(),
              ),
            ),
            Expanded(child: _content(context)),
          ],
        ),
      );
    }
    final w = MediaQuery.of(context).size.width * 0.78;
    return Drawer(
      width: w.clamp(240.0, 320.0),
      backgroundColor: _kBg,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(),
      child: SafeArea(child: _content(context)),
    );
  }

  Widget _content(BuildContext context) {
    return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 6),
            const Padding(
              padding: EdgeInsets.fromLTRB(22, 0, 22, 0),
              child: Text('去哪儿',
                  style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      color: _kInk,
                      letterSpacing: -0.3)),
            ),
            const SizedBox(height: 4),
            const Padding(
              padding: EdgeInsets.fromLTRB(22, 0, 22, 0),
              child: Text('这些不是并排的功能，是那件事要用到的地方',
                  style: TextStyle(fontSize: 11, color: _kSub, height: 1.5)),
            ),
            const SizedBox(height: 14),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                children: [
                  for (final m in kModules)
                    _row(context, m, m.tab == widget.current),
                ],
              ),
            ),
            _batteryStrip(),
            const SizedBox(height: 12),
          ],
        );
  }

  Widget _row(BuildContext context, ModuleEntry m, bool on) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () {
        if (widget.fullPage) {
          Navigator.of(context).pop(m.tab);
          return;
        }
        Navigator.of(context).pop();
        if (!on) widget.onPick(m.tab);
      },
      child: Container(
        margin: const EdgeInsets.only(bottom: 2),
        padding: const EdgeInsets.fromLTRB(12, 11, 12, 11),
        decoration: BoxDecoration(
          color: on ? Colors.white : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: on ? _kLine : Colors.transparent),
        ),
        child: Row(children: [
          Icon(m.icon, size: 19, color: on ? _kInk : _kSub),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(m.name,
                    style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                        color: on ? _kInk : const Color(0xFF374151))),
                const SizedBox(height: 1),
                Text(m.hint,
                    style: const TextStyle(fontSize: 10.5, color: _kSub)),
              ],
            ),
          ),
          if (on)
            const Icon(Icons.check, size: 15, color: Color(0xFF0E7490))
          else
            const Icon(Icons.chevron_right, size: 16, color: Color(0xFFD6D3D1)),
        ]),
      ),
    );
  }

  /// 抽屉底部一条：现在几档 + 三个点。
  ///
  /// 点完写的是全 App 那一份（battery.dart），回「现在」页立刻对上。
  Widget _batteryStrip() {
    final chaos = _tier == kChaosTier;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 6, 14, 0),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: _kLine),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              const Icon(Icons.battery_charging_full, size: 14, color: _kSub),
              const SizedBox(width: 5),
              const Text('现在',
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: _kSub)),
              const SizedBox(width: 6),
              Text(chaos ? '混乱' : batteryName(_tier),
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: chaos
                          ? const Color(0xFFDC2626)
                          : const Color(0xFF0E7490))),
            ]),
            const SizedBox(height: 9),
            Row(children: [
              for (var i = 0; i < 3; i++) ...[
                Expanded(child: _tierChip(i)),
                if (i < 2) const SizedBox(width: 6),
              ],
            ]),
          ],
        ),
      ),
    );
  }

  Widget _tierChip(int i) {
    final on = _tier == i;
    return GestureDetector(
      onTap: () => _setTier(i),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(vertical: 8),
        decoration: BoxDecoration(
          color: on ? _kInk : _kBg,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Center(
          child: Text(batteryName(i),
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: on ? Colors.white : _kSub)),
        ),
      ),
    );
  }
}


/// 整页版的模块列表：从右边缘右滑推进来，选完退回。
/// 用整页而不是抽屉，是为了「主界面只有一件事」——抽屉半透明，
/// 底下那张推荐卡还在晃，眼睛会往回看。
class ModulesPage extends StatelessWidget {
  final Database db;
  final String current;
  const ModulesPage({super.key, required this.db, required this.current});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _kBg,
      body: ModulesDrawer(db: db, current: current, onPick: (_) {}, fullPage: true),
    );
  }
}
