import 'package:flutter/services.dart';

class EventReminders {
  static const channel = MethodChannel('daily_tracker/reminders');

  static Future<bool> sync() async {
    try {
      return await channel.invokeMethod<bool>('sync') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 步骤计时交给系统闹钟：App 退到后台、锁屏、甚至进程被收掉也能响。
  static Future<bool> startStepTimer({
    required DateTime endAt,
    required String routine,
    required String step,
  }) async {
    try {
      return await channel.invokeMethod<bool>('startStepTimer', {
        'endAt': endAt.millisecondsSinceEpoch,
        'routine': routine,
        'step': step,
      }) ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 回到 App、停止计时或离开执行页时，撤掉系统闹钟和已弹出的通知。
  static Future<bool> cancelStepTimer() async {
    try {
      return await channel.invokeMethod<bool>('cancelStepTimer') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 通知 / 精确闹钟 / 锁屏弹出，三项系统权限当前是否放行。
  static Future<Map<String, bool>?> status() async {
    try {
      return await channel.invokeMapMethod<String, bool>('status');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<void> openSettings(String method) async {
    try {
      await channel.invokeMethod<void>(method);
    } on MissingPluginException {
      // 桌面 / 测试环境没有原生设置页。
    } on PlatformException {
      // 系统设置页打不开就算了，不打断计时。
    }
  }
}
