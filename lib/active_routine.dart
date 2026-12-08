// 正在执行的事件，跨页面共享。
//
// 为什么要这个：一件事往下走，常常得临时跳去「家庭」「今日」查点东西。
// 跳过去之后人就在别的 tab 上了，可这个事件的工具（地图、脚本、那个 App）
// 原本只在执行页里能点——只能退回去找，回来又得重新走一遍步骤。
//
// 所以执行页跳走时把「我是谁、我有哪些工具」放这里，MainShell 在顶部挂一条。
// 它不属于任何一个 tab，切 tab 也不会被冲掉；人走完那个 tab，工具还在。
//
// 和 NavIntent 的分工：
//   NavIntent     = 「我要去某处」的一次性请求，处理完就清空；
//   activeRoutine = 「我现在还在做这件事」的持续状态，直到人手动关掉。

import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';

import 'app_update.dart';
import 'nav_intent.dart';
import 'routine_tool.dart';
import 'routine_tools.dart';

const Color _kBar = Color(0xFF111827);
const Color _kBarInk = Color(0xFFE2E8F0);
const Color _kBarSub = Color(0xFF94A3B8);

class ActiveRoutine {
  final int id;
  final String name;
  final List<RoutineTool> tools;

  /// 跳走那一刻的电量档。工具条按它把「用不动」的工具收起来，
  /// 不然人在家庭页看到一堆点不动的按钮，还得自己判断哪个是给清醒时准备的。
  final int tier;

  const ActiveRoutine({
    required this.id,
    required this.name,
    required this.tools,
    this.tier = -1,
  });
}

/// 全局唯一。null ＝ 现在没有正在进行的事件。
final ValueNotifier<ActiveRoutine?> activeRoutine =
    ValueNotifier<ActiveRoutine?>(null);

void clearActiveRoutine() => activeRoutine.value = null;

/// 点一个工具。执行页、工具库、顶部工具条都用这一份，行为才一致。
///
/// [keepPage] 为 true 时（工具条上），go 类只投递意图、不 pop——
/// 因为工具条本来就不在某个页面的栈里。
Future<void> openRoutineTool(
  BuildContext context,
  Database db,
  RoutineTool t, {
  bool keepPage = false,
}) async {
  void toast(String s) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(s, style: const TextStyle(fontSize: 12)),
        duration: const Duration(seconds: 2)));
  }

  switch (t.kind) {
    case kToolUrl:
      if (!await AppNative.openUrl(t.target)) {
        toast('这个链接打不开，可能是域名变了');
        return;
      }
      break;
    case kToolApp:
      if (!await AppNative.openApp(t.target)) {
        toast('这个 App 好像卸了，换一个吧');
        return;
      }
      break;
    case kToolNote:
      if (!context.mounted) return;
      await Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => ToolNoteReadPage(
              tool: t,
              routineName: activeRoutine.value?.name ?? '')));
      break;
    case kToolImage:
      if (!context.mounted) return;
      await Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => ToolImageViewer(path: t.target, title: t.title)));
      break;
    case kToolGo:
      await ToolDb.touch(db, t.id);
      final it = NavIntent.parse(t.target);
      if (it != null) requestNav(it);
      return;
  }
  await ToolDb.touch(db, t.id);
}

/// 底部那条。挂在 MainShell 的 Stack 上，所以任何 tab 都能看到。
///
/// 放底部不放顶部：各页的标题和返回都在顶部，压住就找不到路了；
/// 底部只有列表末尾和 FAB，而且拇指在这儿最顺。
class RoutineToolBar extends StatefulWidget {
  final Database db;
  const RoutineToolBar({super.key, required this.db});

  @override
  State<RoutineToolBar> createState() => _RoutineToolBarState();
}

class _RoutineToolBarState extends State<RoutineToolBar> {
  /// 收起后只剩一个「◤ 事件名」的小标签，不挡内容。
  bool _folded = false;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ActiveRoutine?>(
      valueListenable: activeRoutine,
      builder: (context, a, _) {
        if (a == null) return const SizedBox.shrink();
        // 电量不够的先收起来，但留个数字——不然人以为工具丢了。
        final usable = a.tier < 0
            ? a.tools
            : a.tools.where((t) => t.usableAt(a.tier)).toList();
        final held = a.tools.length - usable.length;
        if (_folded) {
          // 固定高度，不然 Align 在 loose 约束下会撑满整屏，透明部分也会吃点击。
          return SizedBox(
            height: 26,
            child: Align(
              alignment: Alignment.centerLeft,
              child: GestureDetector(
                onTap: () => setState(() => _folded = false),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                  decoration: BoxDecoration(
                    color: _kBar.withOpacity(0.94),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.widgets_outlined,
                        size: 11, color: _kBarSub),
                    const SizedBox(width: 4),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 120),
                      child: Text(a.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 10.5, color: _kBarInk)),
                    ),
                  ]),
                ),
              ),
            ),
          );
        }
        return Container(
          height: 40,
          decoration: BoxDecoration(
            color: _kBar.withOpacity(0.96),
            borderRadius: BorderRadius.circular(12),
            boxShadow: [
              BoxShadow(
                  color: Colors.black.withOpacity(0.22),
                  blurRadius: 10,
                  offset: const Offset(0, 3))
            ],
          ),
          child: Row(children: [
            const SizedBox(width: 10),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 84),
              child: Text(a.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: _kBarInk)),
            ),
            const SizedBox(width: 8),
            Container(width: 1, height: 14, color: Colors.white12),
            const SizedBox(width: 8),
            Expanded(
              child: usable.isEmpty
                  ? Text(held > 0 ? '工具都等你缓过来（$held 个）' : '这件事还没配工具',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 10.5, color: _kBarSub))
                  : ListView.separated(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(vertical: 7),
                      itemCount: usable.length,
                      separatorBuilder: (_, __) => const SizedBox(width: 6),
                      itemBuilder: (c, i) {
                        final t = usable[i];
                        return GestureDetector(
                          onTap: () =>
                              openRoutineTool(context, widget.db, t,
                                  keepPage: true),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 9, vertical: 3),
                            decoration: BoxDecoration(
                              color: Colors.white.withOpacity(0.06),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child:
                                Row(mainAxisSize: MainAxisSize.min, children: [
                              Text(toolKindIcon(t.kind),
                                  style: const TextStyle(fontSize: 10)),
                              const SizedBox(width: 3),
                              ConstrainedBox(
                                constraints:
                                    const BoxConstraints(maxWidth: 96),
                                child: Text(t.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                        fontSize: 10.5, color: _kBarInk)),
                              ),
                            ]),
                          ),
                        );
                      },
                    ),
            ),
            if (held > 0)
              Padding(
                padding: const EdgeInsets.only(right: 2),
                child: Text('+$held',
                    style: const TextStyle(
                        fontSize: 10, color: Colors.white30)),
              ),
            IconButton(
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
              icon: const Icon(Icons.keyboard_arrow_down,
                  size: 16, color: _kBarSub),
              tooltip: '收起',
              onPressed: () => setState(() => _folded = true),
            ),
            IconButton(
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
              icon: const Icon(Icons.close, size: 15, color: _kBarSub),
              tooltip: '结束这件事',
              onPressed: clearActiveRoutine,
            ),
            const SizedBox(width: 4),
          ]),
        );
      },
    );
  }
}
