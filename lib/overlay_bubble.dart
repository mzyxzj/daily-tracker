// 在别的 App 上面挂一个工具球。
//
// 只在「从执行页跳到外部 App」这一小段出现：跳之前 show，回到我们 App 就 hide。
// 不做常驻——常驻要前台服务 + 通知，耗电，还容易被 ROM 清掉。
//
// 球里的点击由原生处理（url / app 直接用 Intent 开，不回 Flutter），
// 因为点球的时候我们 App 在后台，绕回 Dart 再开链接会让屏幕黑一下。
//
// 只有「长按 → 改这一条」必须回来：改东西要表单，表单在这边。
// 原生带着工具 id 把 App 拉起来，Dart 侧直接进那条的编辑页。

import 'package:flutter/services.dart';

import 'routine_tool.dart';

class OverlayBubble {
  static const MethodChannel _ch = MethodChannel('daily_tracker/overlay');

  /// 有没有「显示在其他应用上层」的权限。没开时别硬跳，先提示去开。
  static Future<bool> canDraw() async {
    try {
      return await _ch.invokeMethod<bool>('canDraw') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 挂上去。items 用 \u0001 分隔 id / kind / title / target——
  /// 四条字段，用 JSON 反而要在两边各写一遍解析。
  ///
  /// 带 id 是为了窗里长按「改这一条」时，能精确回到那一条的编辑页。
  static Future<bool> show(String title, List<RoutineTool> tools) async {
    if (tools.isEmpty) return false;
    try {
      final items = tools
          .map((t) => '${t.id}\u0001${t.kind}\u0001${t.title}\u0001${t.target}')
          .toList();
      return await _ch.invokeMethod<bool>(
              'show', {'title': title, 'items': items}) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> hide() async {
    try {
      await _ch.invokeMethod('hide');
    } catch (_) {}
  }
}
