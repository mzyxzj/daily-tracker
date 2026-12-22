// V6.13：事件图标从「87 个 emoji 大杂烩」换成 12 枚专门画的插画图标。
//
// 上一版想给每个场景都配上 emoji，结果一屏六组、八十多个，挑起来费劲，
// 看着也杂。这一版按实际在用的十几件事归成 12 类，每类一张统一风格的
// 圆角插画（assets/icons/ev_*.png），只占两行、一眼挑得出来。
//
// 存储没改：routines.icon 还是一小段文本。新图标存成 `ev:<id>`，
// 老事件里的 emoji / 自定义文字照旧能显示（走文字兜底），
// 升级时按事件名自动换成对应的新图标（见 RoutineDb.upgradeIcons）。

import 'package:flutter/material.dart';

class EventIconDef {
  final String id;

  /// 选择器里显示的短名。
  final String label;

  /// 按事件名猜图标用的关键词（按顺序先到先得）。
  final List<String> keywords;

  const EventIconDef(this.id, this.label, this.keywords);

  String get token => 'ev:$id';
  String get asset => 'assets/icons/ev_$id.png';
}

const List<EventIconDef> kEventIcons = [
  EventIconDef('sport', '运动', ['运动', '健身', '锻炼', '拉伸', '跑步', '散步', '瑜伽', '体操']),
  EventIconDef('drama', '短剧', ['短剧', '追剧', '电视剧', '看剧', '影视', '电影', '热点', '视频']),
  EventIconDef('game', '游戏', ['游戏', 'vr', '手游', '主机', '桌游']),
  EventIconDef('update', '升级', ['升级', '更新', '软件', '系统', '维护', '优化']),
  EventIconDef('home', '居家', ['家庭', '家务', '收拾', '整理', '打扫', '收纳', '卫生', '居家']),
  EventIconDef('water', '喝水', ['喝水', '饮水', '补水', '接水', '喝']),
  EventIconDef('weather', '天气', ['天气', '气温', '预报']),
  EventIconDef('todo', '待办', ['待办', '待做', 'todo', '清单', '事项']),
  EventIconDef('meal', '饮食', ['饮食', '吃饭', '做饭', '用餐', '餐', '食物', '吃']),
  EventIconDef('review', '复盘', ['复盘', '回顾', '总结', '日记', '反思', '记录']),
  EventIconDef('focus', '聚焦', ['聚焦', '专注', '核心', '小事', '目标', '执行']),
  EventIconDef('music', '音乐', ['音乐', '听歌', '歌曲', '播客', '耳机']),
];

/// 默认图标：运动。老版默认是 🏋️，升级时会被换成这个。
const String kDefaultEventIcon = 'ev:sport';

/// 自定义图标的最长长度（按码元粗限；常见 emoji / 单字都够用）。
const int kEventIconMaxLength = 8;

/// 老的 emoji 图标 → 新图标（名字猜不出来时的兜底）。
const Map<String, String> kLegacyEmojiIcon = {
  '🏋️': 'ev:sport', '🏃': 'ev:sport', '🚶': 'ev:sport', '🧘': 'ev:sport',
  '🤸': 'ev:sport', '🏊': 'ev:sport', '⚽': 'ev:sport', '🏀': 'ev:sport',
  '🏸': 'ev:sport', '🎾': 'ev:sport', '🥊': 'ev:sport', '🚴': 'ev:sport',
  '🚵': 'ev:sport', '🛹': 'ev:sport',
  '📺': 'ev:drama', '🎬': 'ev:drama',
  '🎮': 'ev:game',
  '💻': 'ev:update', '🔧': 'ev:update', '📦': 'ev:update',
  '🧹': 'ev:home', '🏠': 'ev:home', '🧺': 'ev:home', '🛏️': 'ev:home',
  '💧': 'ev:water', '🚿': 'ev:water',
  '☀️': 'ev:weather', '🌙': 'ev:weather',
  '✅': 'ev:todo', '📅': 'ev:todo', '⏰': 'ev:todo', '📝': 'ev:todo',
  '🍳': 'ev:meal', '🍚': 'ev:meal', '🍎': 'ev:meal', '🥗': 'ev:meal',
  '📖': 'ev:review', '📚': 'ev:review', '✍️': 'ev:review',
  '🎯': 'ev:focus', '💡': 'ev:focus',
  '🎵': 'ev:music', '🎧': 'ev:music',
};

final Map<String, EventIconDef> _byToken = {
  for (final d in kEventIcons) d.token: d,
};

/// `ev:<id>` → 定义；不是内置图标就返回 null。
EventIconDef? eventIconDef(String raw) => _byToken[raw.trim()];

/// 收口一次：空就回默认，内置图标原样，过长的截断。
String normalizeEventIcon(String raw, {String fallback = kDefaultEventIcon}) {
  final t = raw.trim();
  if (t.isEmpty) return fallback;
  if (_byToken.containsKey(t)) return t;
  if (t.length <= kEventIconMaxLength) return t;
  return t.substring(0, kEventIconMaxLength);
}

/// 这个图标是不是内置的 12 枚之一（用来提示「自定义」）。
bool isPresetEventIcon(String icon) => _byToken.containsKey(icon.trim());

/// 按事件名猜一个最贴的图标；猜不出来返回 null。
String? suggestEventIcon(String name) {
  final low = name.trim().toLowerCase();
  if (low.isEmpty) return null;
  for (final d in kEventIcons) {
    for (final k in d.keywords) {
      if (low.contains(k)) return d.token;
    }
  }
  return null;
}

/// 把老图标（emoji / 自定义文字）+ 事件名换成新图标，换不了就原样返回。
String adaptEventIcon(String name, String oldIcon) {
  final cur = oldIcon.trim();
  if (_byToken.containsKey(cur)) return cur;
  return suggestEventIcon(name) ?? kLegacyEmojiIcon[cur] ?? normalizeEventIcon(cur);
}

/// 画一个事件图标：内置的显示插画，其余（老 emoji / 自己填的字）走文字兜底。
class EventIcon extends StatelessWidget {
  final String icon;
  final double size;

  /// 文字兜底时的底块颜色（插画图标自带底色，不需要）。
  final Color? fallbackBg;

  final double? fallbackFontSize;

  const EventIcon(
    this.icon, {
    super.key,
    required this.size,
    this.fallbackBg,
    this.fallbackFontSize,
  });

  @override
  Widget build(BuildContext context) {
    final def = eventIconDef(icon);
    if (def != null) {
      return Image.asset(
        def.asset,
        width: size,
        height: size,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.high,
        semanticLabel: def.label,
      );
    }
    final t = icon.trim().isEmpty ? '·' : icon.trim();
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: fallbackBg == null
          ? null
          : BoxDecoration(
              color: fallbackBg,
              borderRadius: BorderRadius.circular(size * 0.28),
            ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Padding(
          padding: EdgeInsets.all(size * 0.12),
          child: Text(t,
              style: TextStyle(fontSize: fallbackFontSize ?? size * 0.5)),
        ),
      ),
    );
  }
}
