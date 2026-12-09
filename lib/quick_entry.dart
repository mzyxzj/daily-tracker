// 桌面长按图标带进来的入口。
//
// 「即时的想法」不该先打开 App、再点八个模块里的一个、再找「新建」——
// 长按图标 →「记一件家事」，落在家庭页顶部那一行，写完按回车就行。
//
// 原生侧（MainActivity.kt）收到 dailytracker://quick/family 后调这里；
// 冷启动时 Flutter 还没起来，原生先存着，起来后 getInitial 取走。

import 'package:flutter/services.dart';

class QuickEntry {
  static const MethodChannel _ch = MethodChannel('daily_tracker/quick');

  /// 运行中从桌面快捷方式进来。
  static void onOpen(void Function(String who) cb) {
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'open') cb('${call.arguments ?? 'family'}');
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
}
