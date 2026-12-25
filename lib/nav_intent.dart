// 「跳到别处」的一次请求。
//
// 执行页里的「内部跳转」工具、以后可能的通知点击，都只往这里丢一个意图，
// 由 MainShell 统一处理——不用把回调从最外层一层层透传到深四层的页面里。
//
// tab 用名字而不是下标：底部顺序改过好几次（V5.7 就把「现在」挪到了第一位），
// 下标会漂，名字不会。数据库里存的跳转目标也用它，老数据不会失效。

import 'package:flutter/foundation.dart';

class NavIntent {
  /// now / routine / focus_exec / search / family / empire / plan / culture / medical
  final String tab;

  /// 具体位置。今天页是板块（summary/status/focus/schedule），
  /// 家庭是成员 id，文化是素材 id，医疗是 tab（emergency/treat/prevent）。
  final String? arg;

  const NavIntent(this.tab, [this.arg]);

  static const String kNow = 'now';
  static const String kRoutine = 'routine';
  static const String kFocusExec = 'focus_exec';
  /// 旧版「今日」模块，已拆成常规执行 + 聚焦执行；保留仅为了兼容历史深链数据。
  static const String kToday = 'today';
  static const String kSearch = 'search';
  static const String kFamily = 'family';
  static const String kEmpire = 'empire';
  static const String kPlan = 'plan';
  static const String kCulture = 'culture';
  static const String kMedical = 'medical';
  static const String kReflect = 'reflect';

  static const List<String> tabs = [
    kNow, kRoutine, kFocusExec, kSearch, kFamily, kEmpire, kPlan, kCulture,
    kMedical,
  ];

  static String labelOf(String tab) {
    switch (tab) {
      case kNow:
        return '现在';
      case kRoutine:
        return '常规执行';
      case kFocusExec:
        return '聚焦执行';
      case kToday:
        return '今日';
      case kSearch:
        return '查找';
      case kFamily:
        return '家庭';
      case kEmpire:
        return '帝国';
      case kPlan:
        return '规划';
      case kCulture:
        return '文化';
      case kMedical:
        return '医疗';
      case kReflect:
        return '反思';
    }
    return tab;
  }

  /// 'family:12' → NavIntent('family', '12')；'today' → NavIntent('today')。
  static NavIntent? parse(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;
    final i = s.indexOf(':');
    if (i < 0) return NavIntent(s);
    return NavIntent(s.substring(0, i), s.substring(i + 1));
  }

  String encode() => (arg == null || arg!.isEmpty) ? tab : '$tab:$arg';

  /// 给人看的描述，用在工具卡上：「家庭 · 老婆」比「family:12」好懂。
  String describe(String Function(String tab, String? arg) resolver) =>
      resolver(tab, arg);
}

/// 全局唯一的投递口。MainShell 监听，处理完置回 null。
final ValueNotifier<NavIntent?> navIntent = ValueNotifier<NavIntent?>(null);

void requestNav(NavIntent intent) {
  navIntent.value = intent;
}
