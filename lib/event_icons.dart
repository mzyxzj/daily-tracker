// V6.12：事件图标候选。
//
// 以前只有 8 个（运动 / 电视 / 游戏 / 书 / 冥想 / 走 / 画 / 扫），
// 新加一件事经常只能随便挑一个「不像」的。现在按场景分组给一批常用 emoji，
// 还可以自己填一个（emoji、单字、两个字的短词都行）。
//
// 事件表没有改：icon 仍是 routines.icon 里的一小段文本，
// 显示的地方都不变，旧事件照旧。

class EventIconGroup {
  final String name;
  final List<String> icons;
  const EventIconGroup(this.name, this.icons);
}

const List<EventIconGroup> kEventIconGroups = [
  EventIconGroup('运动', [
    '🏋️', '🏃', '🚶', '🚴', '🧘', '🤸', '🏊', '⚽',
    '🏀', '🏸', '🎾', '🥊', '🚵', '🛹',
  ]),
  EventIconGroup('学习 / 工作', [
    '📖', '📚', '✍️', '📝', '💻', '⌨️', '📊', '🧠',
    '💡', '🎯', '🗂️', '📌', '🗓️', '📵',
  ]),
  EventIconGroup('生活', [
    '🧹', '🧺', '🍳', '🧼', '🚿', '🛏️', '☕', '🍚',
    '🛒', '💰', '🚗', '🧳', '📦', '🔧',
  ]),
  EventIconGroup('健康 / 情绪', [
    '💊', '🩺', '🚭', '💧', '😴', '🌙', '☀️', '🫁',
    '🧴', '🍎', '🥗', '🦷', '👀',
  ]),
  EventIconGroup('娱乐 / 社交', [
    '📺', '🎮', '🎬', '🎵', '🎧', '📱', '💬', '📞',
    '👨‍👩‍👧', '🎨', '🎤', '🧩', '📷', '🎲',
  ]),
  EventIconGroup('其它', [
    '🔥', '⏰', '✅', '⭐', '🌱', '📅', '🏠', '🔒',
    '✨', '🧾', '🧊', '🎁', '🚩', '🔔',
  ]),
];

/// 旧版的 8 个，一个都没丢（新分组里都有，这里只做说明用）。
const String kDefaultEventIcon = '🏋️';

/// 自定义图标的最长长度（按码元粗限；常见 emoji / 单字都够用）。
const int kEventIconMaxLength = 8;

/// 收口一次：空就回默认，过长截断。
String normalizeEventIcon(String raw, {String fallback = kDefaultEventIcon}) {
  final t = raw.trim();
  if (t.isEmpty) return fallback;
  if (t.length <= kEventIconMaxLength) return t;
  return t.substring(0, kEventIconMaxLength);
}

/// 这个图标是不是候选表里的（用来提示「自定义」）。
bool isPresetEventIcon(String icon) {
  for (final g in kEventIconGroups) {
    if (g.icons.contains(icon)) return true;
  }
  return false;
}

/// 所有候选，按分组顺序拉平（给测试 / 搜索用）。
List<String> get kAllEventIcons =>
    [for (final g in kEventIconGroups) ...g.icons];
