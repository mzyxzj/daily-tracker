// 从 App 外面带进来的入口。
//
// 两条：
//   1. 桌面长按图标「记一件家事」——「即时的想法」不该先打开 App、再点八个
//      模块里的一个、再找「新建」。落家庭页顶部那一行，写完按回车就行。
//   2. 工具箱小窗里长按「改这一条」——窗子里改不了链接，带着工具 id 回来，
//      直接落在那条的编辑页上。
//
// 原生侧（MainActivity.kt）收到后调这里；冷启动时 Flutter 还没起来，
// 原生先存着，起来后 getInitial / getInitialEditTool 取走。

import 'package:flutter/services.dart';

class QuickEntry {
  static const MethodChannel _ch = MethodChannel('daily_tracker/quick');

  /// 一个通道只能挂一个 handler，所以两个入口一起注册，别互相覆盖。
  static void bind({
    void Function(String who)? onOpen,
    void Function(int toolId)? onEditTool,
  }) {
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'open') {
        onOpen?.call('${call.arguments ?? 'family'}');
      } else if (call.method == 'editTool') {
        final a = call.arguments;
        final id = a is Map ? (a['id'] as num?)?.toInt() ?? 0 : 0;
        if (id > 0) onEditTool?.call(id);
      }
    });
  }

  /// 冷启动那次。没带就返回空串。
  static Future<String> getInitial() async {
    try {
      return await _ch.invokeMethod<String>('getInitial') ?? '';
    } catch (_) {
      return '';
    }
  }

  /// 冷启动时「要改哪条工具」。没有就返回 0。
  static Future<int> getInitialEditTool() async {
    try {
      return await _ch.invokeMethod<int>('getInitialEditTool') ?? 0;
    } catch (_) {
      return 0;
    }
  }
}
