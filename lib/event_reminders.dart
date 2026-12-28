import 'package:flutter/services.dart';

/// 和原生 `daily_tracker/reminders` 通道打交道。
///
/// 只服务「步骤计时」：到点由系统闹钟拉起 App 并回到对应步骤。
/// 事件级的定时提醒已移除（见 README 6.24.11），这里不再有事件排程接口。
class EventReminders {
  static const channel = MethodChannel('daily_tracker/reminders');

  /// 步骤计时交给系统闹钟：App 退到后台、锁屏、甚至进程被收掉也能响。
  /// 带上事件 id / 步骤下标 / 是否 2 分钟版：到点自动打开 App 时能落回对应页面。
  static Future<bool> startStepTimer({
    required DateTime endAt,
    required String routine,
    required String step,
    int routineId = 0,
    int stepIndex = 0,
    bool quick = false,
    int runId = 0,
  }) async {
    try {
      return await channel.invokeMethod<bool>('startStepTimer', {
        'endAt': endAt.millisecondsSinceEpoch,
        'routine': routine,
        'step': step,
        'routineId': routineId,
        'stepIndex': stepIndex,
        'quick': quick,
        // 到点回到执行页时必须恢复同一条 run，不能新建。
        'runId': runId,
      }) ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 上一次排步骤闹钟失败的原因（成功时为空）。用来在失败提示里说清楚为什么。
  static Future<String> lastTimerError() async {
    try {
      return await channel.invokeMethod<String>('lastTimerError') ?? '';
    } on MissingPluginException {
      return '';
    } on PlatformException {
      return '';
    }
  }

  /// 回到 App、停止计时或离开执行页时，撤掉系统闹钟、通知和震动。
  static Future<bool> cancelStepTimer() async {
    try {
      return await channel.invokeMethod<bool>('cancelStepTimer') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 只撤掉系统闹钟和通知，不打断正在持续的震动。
  /// App 被计时闹钟拉回前台时用：震动继续，直到人点「了解了」。
  static Future<bool> dismissStepTimer() async {
    try {
      return await channel.invokeMethod<bool>('dismissStepTimer') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 让原生侧开始到点提醒（持续震动，60 秒自动停）。
  static Future<bool> ringNow() async {
    try {
      return await channel.invokeMethod<bool>('ringNow') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 停掉正在持续的震动。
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

  /// 通知 / 精确闹钟 / 全屏通知 / 悬浮窗 / 电池优化，五项系统权限当前是否放行。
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
