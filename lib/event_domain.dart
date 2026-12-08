// 事件属于哪个模块。
//
// 一个事件只有一个来源。文化页只该看见文化类，医疗页只该看见治疗类，
// 「现在」页不分来源——它是那个调用方。
//
// 这一层故意只放字符串：库、迁移、UI 都用同一套 key，
// 名字和图标想改随时改，不用动数据。

const String kDomSelf = 'self';
const String kDomCulture = 'culture';
const String kDomMedical = 'medical';
const String kDomFamily = 'family';
const String kDomToday = 'today';
const String kDomEmpire = 'empire';
const String kDomPlan = 'plan';

class EventDomain {
  final String key;
  final String name;
  final String icon;
  final String hint;
  const EventDomain(this.key, this.name, this.icon, this.hint);
}

/// 顺序就是编辑页里 chip 的顺序：先「自己的事」，再按模块排。
const List<EventDomain> kEventDomains = [
  EventDomain(kDomSelf, '自己的事', '🙂', '运动、收拾、洗漱'),
  EventDomain(kDomCulture, '文化', '📖', '读书、看片、写点东西'),
  EventDomain(kDomMedical, '医疗', '🩹', '闭眼、快走、晒太阳'),
  EventDomain(kDomFamily, '家庭', '🏠', '陪家人、家务'),
  EventDomain(kDomToday, '今日', '🗓️', '日程、聚焦'),
  EventDomain(kDomEmpire, '帝国', '🏛️', '建设、结算'),
  EventDomain(kDomPlan, '规划', '🧭', '月计划、复盘'),
];

EventDomain domainOf(String key) {
  for (final d in kEventDomains) {
    if (d.key == key) return d;
  }
  return kEventDomains.first;
}

String domainName(String key) => domainOf(key).name;
String domainIcon(String key) => domainOf(key).icon;

/// 归一到已知的 key：老库里空串 / 脏值都按「自己的事」算。
String normalizeDomain(String? raw) {
  final k = (raw ?? '').trim();
  for (final d in kEventDomains) {
    if (d.key == k) return k;
  }
  return kDomSelf;
}
