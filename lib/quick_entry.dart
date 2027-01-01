// 从 App 外面带进来的入口。
//
// 工具箱小窗里长按「改这一条」——窗子里改不了链接，带着工具 id 回来，
// 直接落在那条的编辑页上。
//
// 原生侧（MainActivity.kt）收到后调这里；冷启动时 Flutter 还没起来，
// 原生先存着，起来后 getInitialEditTool 取走。

import 'package:flutter/services.dart';

class QuickEntry {
  static const MethodChannel _ch = MethodChannel('daily_tracker/quick');

  /// 通道只能挂一个 handler，后面再加入口也走这里。
  static void bind({
    void Function(int toolId)? onEditTool,
    void Function(String target)? onGoTarget,
  }) {
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'editTool') {
        final a = call.arguments;
        final id = a is Map ? (a['id'] as num?)?.toInt() ?? 0 : 0;
        if (id > 0) onEditTool?.call(id);
      } else if (call.method == 'goTarget') {
        final a = call.arguments;
        final t = a is Map ? '${a['target'] ?? ''}'.trim() : '';
        if (t.isNotEmpty) onGoTarget?.call(t);
      }
    });
  }

  /// 冷启动时「要改哪条工具」。没有就返回 0。
  static Future<int> getInitialEditTool() async {
    try {
      return await _ch.invokeMethod<int>('getInitialEditTool') ?? 0;
    } catch (_) {
      return 0;
    }
  }

  /// 冷启动时工具球里点「去某处」带进来的 target。没有就返回空串。
  static Future<String> getInitialGoTarget() async {
    try {
      return (await _ch.invokeMethod<String>('getInitialGoTarget') ?? '').trim();
    } catch (_) {
      return '';
    }
  }
}
