// 事件里「去某一块做」的那一层壳。
//
// 为什么不是切 tab：切 tab 会把执行页顶掉，回来就得从头点进这件事。
// 这里是把模块页当成一个子页面推上去——执行页还在下面，退回来就停在第几步。
//
// 顶部那条也不是普通标题栏：它得一直提醒「你现在是在做那件事的第 2 步」，
// 否则人在家庭页里聊着聊着，就忘了自己本来是来干嘛的。

import 'package:flutter/material.dart';

const Color _kBar = Color(0xFF111827);
const Color _kInk = Color(0xFFE2E8F0);
const Color _kSub = Color(0xFF94A3B8);

class ModulePeekPage extends StatelessWidget {
  /// 「第 2 步 · 和家里聊几句」
  final String step;

  /// 「家庭 · 老婆」
  final String where;

  /// 模块页本体。由 MainShell 构造——各页面都定义在 main.dart 里。
  final Widget child;

  const ModulePeekPage({
    super.key,
    required this.step,
    required this.where,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _kBar,
      body: SafeArea(
        bottom: false,
        child: Column(children: [
          Container(
            height: 46,
            padding: const EdgeInsets.only(right: 8),
            color: _kBar,
            child: Row(children: [
              IconButton(
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
                icon: const Icon(Icons.arrow_back, size: 19, color: _kInk),
                onPressed: () => Navigator.of(context).pop(),
                tooltip: '回到这一步',
              ),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(step,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11, color: _kSub)),
                    Text(where,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: _kInk)),
                  ],
                ),
              ),
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('回去',
                    style: TextStyle(fontSize: 11.5, color: Color(0xFF7DD3FC))),
              ),
            ]),
          ),
          Expanded(child: child),
        ]),
      ),
    );
  }
}
