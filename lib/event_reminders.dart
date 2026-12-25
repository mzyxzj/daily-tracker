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
  /// 带上事件 id / 步骤下标 / 是否 2 分钟版：到点自动打开 App 时能落回对应页面。
  static Future<bool> startStepTimer({
    required DateTime endAt,
    required String routine,
    required String step,
    int routineId = 0,
    int stepIndex = 0,
    bool quick = false,
  }) async {
    try {
      return await channel.invokeMethod<bool>('startStepTimer', {
        'endAt': endAt.millisecondsSinceEpoch,
        'routine': routine,
        'step': step,
        'routineId': routineId,
        'stepIndex': stepIndex,
        'quick': quick,
      }) ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 回到 App、停止计时或离开执行页时，撤掉系统闹钟、通知和铃声。
  static Future<bool> cancelStepTimer() async {
    try {
      return await channel.invokeMethod<bool>('cancelStepTimer') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 只撤掉系统闹钟和通知，不打断正在响的铃声。
  /// App 被计时闹钟拉回前台时用：铃声继续响，直到人点「知道了」。
  static Future<bool> dismissStepTimer() async {
    try {
      return await channel.invokeMethod<bool>('dismissStepTimer') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 让原生侧开始闹铃（响铃 + 震动，60 秒自动停）。
  static Future<bool> ringNow() async {
    try {
      return await channel.invokeMethod<bool>('ringNow') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 停掉正在响的闹铃。
  static Future<bool> stopRing() async {
    try {
      return await channel.invokeMethod<bool>('stopRing') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 原生侧因为到点直接打开了 App：取走要落到的步骤计时页面。
  static Future<Map<String, dynamic>?> takeOpenedStep() async {
    try {
      final map = await channel.invokeMapMethod<String, dynamic>('takeOpenedStep');
      return map == null ? null : Map<String, dynamic>.from(map);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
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
