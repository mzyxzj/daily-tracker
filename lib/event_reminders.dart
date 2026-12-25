import 'package:sqflite/sqflite.dart';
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

  /// 把当前所有事件的提醒清单交给原生排程。
  /// 原生不再依赖自己去读 SQLite：路径 / WAL / 锁都不会再导致「排不上」。
  static Future<Map<String, dynamic>?> syncAll(Database db) async {
    List<Map<String, Object>> items = const [];
    try {
      final rows = await db.query('routines',
          columns: ['id', 'name', 'reminder_mode', 'reminder_time'],
          where: 'enabled = 1');
      items = [
        for (final r in rows)
          if (((r['reminder_mode'] == 'daily' &&
                      ((r['reminder_time'] as num?)?.toInt() ?? -1) >= 0 &&
                      ((r['reminder_time'] as num?)?.toInt() ?? 99999) <= 1439) ||
                  (r['reminder_mode'] == 'once' &&
                      ((r['reminder_time'] as num?)?.toInt() ?? 0) > 0)))
            {
              'id': (r['id'] as num?)?.toInt() ?? 0,
              'name': '${r['name'] ?? ''}',
              'mode': '${r['reminder_mode']}',
              'time': (r['reminder_time'] as num?)?.toInt() ?? 0,
            }
      ];
    } catch (_) {
      // 读表失败就交空清单，不挡保存；下面仍会返回原生报告。
    }
    try {
      final map = await channel.invokeMapMethod<String, dynamic>('setSchedule', {'items': items});
      return map == null ? null : Map<String, dynamic>.from(map);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// 3 秒后触发一条测试提醒（震动 + 通知 + 打开 App），用来验证整条链路。
  static Future<Map<String, dynamic>?> testReminder() async {
    try {
      final map = await channel.invokeMapMethod<String, dynamic>('testReminder');
      return map == null ? null : Map<String, dynamic>.from(map);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// 同步并拿回诊断：是否成功、读到几条提醒、下次闹钟排在什么时候（毫秒）。
  static Future<Map<String, dynamic>?> syncInfo() async {
    try {
      final map = await channel.invokeMapMethod<String, dynamic>('syncInfo');
      return map == null ? null : Map<String, dynamic>.from(map);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// 上一次系统闹钟真正触发的时间（毫秒，0 = 从没触发过）。
  /// 用来区分「到点没触发」和「触发了但没弹出」。
  static Future<int> lastFiredAt() async {
    try {
      return await channel.invokeMethod<int>('lastFire') ?? 0;
    } on MissingPluginException {
      return 0;
    } on PlatformException {
      return 0;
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
  /// App 被计时闹钟拉回前台时用：震动继续，直到人点「知道了」。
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
