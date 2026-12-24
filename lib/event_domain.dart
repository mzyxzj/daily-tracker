// 事件属于哪个模块。
//
// 一个事件只有一个来源。文化页只该看见文化类，医疗页只该看见治疗类，
// 「现在」页不分来源——它是那个调用方。
//
// 这一层故意只放字符串：库、迁移、UI 都用同一套 key，
// 名字和图标想改随时改，不用动数据。

const String kDomCulture = 'culture';
const String kDomMedical = 'medical';
const String kDomFamily = 'family';
const String kDomToday = 'today';
const String kDomEmpire = 'empire';

class EventDomain {
  final String key;
  final String name;
  final String icon;
  final String hint;
  const EventDomain(this.key, this.name, this.icon, this.hint);
}

/// 顺序就是编辑页里 chip 的顺序。
const List<EventDomain> kEventDomains = [
  EventDomain(kDomCulture, '娱乐', '🎬', '看片、游戏、放松'),
  EventDomain(kDomMedical, '休息', '😴', '闭眼、小憩、恢复'),
  EventDomain(kDomFamily, '记录', '📝', '写日志、记账、拍照'),
  EventDomain(kDomToday, '常规执行', '✅', '每日打卡、例行事项'),
  EventDomain(kDomEmpire, '聚焦执行', '🎯', '战略聚焦、深度工作'),
];

EventDomain domainOf(String key) {
  for (final d in kEventDomains) {
    if (d.key == key) return d;
  }
  // 未知 key（老库里已删的 self / plan 等）归到「常规执行」。
  return kEventDomains.firstWhere((d) => d.key == kDomToday);
}

String domainName(String key) => domainOf(key).name;
String domainIcon(String key) => domainOf(key).icon;

/// 归一到已知的 key：老库里空串 / 脏值 / 已删的 self、plan 都按「常规执行」算。
String normalizeDomain(String? raw) {
  final k = (raw ?? '').trim();
  for (final d in kEventDomains) {
    if (d.key == k) return k;
  }
  return kDomToday;
}
