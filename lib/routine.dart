// 事件（routine）：整个 App 的调度单位。
//
// 原来的推荐单位是「一条视频」，但人纠结的是「现在干什么」，不是「看哪条视频」。
// 所以单位改成事件（运动 / 短剧 / 手游 / 学习 / 治疗），内容退化成事件里的素材。
// 每个事件带三样东西：时间窗、结束条件、每日配额——这三样是抖音给不了的东西。
//
// V6.1 起事件带「来源」（domain）：文化的事件归文化页管，治疗的归医疗页管，
// 「现在」页不分来源，全部都能推。事件表只有一张，各模块是它的过滤视图。
//
// 工具包 = 事件的执行脚本，有版本号；执行记录决定下一版怎么改。

import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import 'battery.dart';
import 'event_domain.dart';
import 'event_icons.dart';
import 'routine_tool.dart';

/// 事件类型。用「耗电 / 回电」而不是「学习 / 娱乐」，
/// 因为这两个词能直接对上「前额叶电量」，不会出现「累的时候被推深蹲」。
enum RoutineKind { drain, charge, neutral }

RoutineKind kindOf(String s) {
  switch (s) {
    case 'drain':
      return RoutineKind.drain;
    case 'charge':
      return RoutineKind.charge;
    default:
      return RoutineKind.neutral;
  }
}

/// 时间模板：「上班 08:30–17:30」这种，用户自己攒。
///
/// 内置的四档只是个起点——真实作息里「上班」不在 9 点整开始，
/// 所以模板必须能改、能加、能删。存 ui_states，不占表。
class TimePreset {
  final String label;
  final int start; // 从 0:00 起的分钟数
  final int end;
  const TimePreset(this.label, this.start, this.end);

  Map<String, dynamic> toJson() => {'label': label, 'start': start, 'end': end};

  static TimePreset? fromJson(dynamic m) {
    if (m is! Map) return null;
    final label = '${m['label'] ?? ''}'.trim();
    final s = (m['start'] as num?)?.toInt();
    final e = (m['end'] as num?)?.toInt();
    if (label.isEmpty || s == null || e == null) return null;
    if (s < 0 || s > 1439 || e < 0 || e > 1439) return null;
    return TimePreset(label, s, e);
  }
}

String hhmm(int minutes) {
  final m = minutes % 1440;
  final h = (m ~/ 60).toString().padLeft(2, '0');
  return '$h:${(m % 60).toString().padLeft(2, '0')}';
}

const List<TimePreset> kDefaultTimePresets = [
  TimePreset('早上', 7 * 60, 10 * 60),
  TimePreset('白天', 9 * 60, 18 * 60),
  TimePreset('上班', 8 * 60 + 30, 17 * 60 + 30),
  TimePreset('晚上', 19 * 60, 23 * 60),
  TimePreset('睡前', 21 * 60 + 30, 30),
];

/// 给新存的模板起个名。认得出来的给中文，认不出来就退回「08:30–17:30」。
String suggestPresetName(int start, int end) {
  bool near(int v, int t, int tol) => (v - t).abs() <= tol;
  if (near(start, 8 * 60 + 30, 40) && near(end, 17 * 60 + 30, 40)) return '上班';
  if (start >= 11 * 60 && start < 13 * 60 && end <= 15 * 60) return '午休';
  if (start >= 6 * 60 && start < 9 * 60 && end <= 11 * 60) return '早上';
  if (start >= 9 * 60 && start < 12 * 60 && end >= 17 * 60 && end <= 19 * 60) {
    return '白天';
  }
  if (start >= 21 * 60 && end <= 2 * 60) return '睡前';
  if (start >= 18 * 60 && start < 22 * 60 && end <= 24 * 60) return '晚上';
  return '${hhmm(start)}–${hhmm(end)}';
}

class RoutineStep {
  final String text;
  final int secs;
  final int counts;
  final String ref;

  /// 这一步在哪儿做。空 = 就在当前页做。
  ///
  /// 形如 `today:focus`、`family:12`、`search:睡眠`，和 NavIntent 同一套编码——
  /// 工具库里的老跳转也是这个格式，不用再学一个。
  final String go;

  /// 去处的名字（「家庭 · 老婆」）。存人话是因为 id 查名要连库，
  /// 而人改了称呼之后，旧步骤也该保留当时那句话。
  final String goLabel;

  /// 打开 App 失败时退到的网页。只有「打开 App」这一步会用。
  ///
  /// V6.9 之前这个字段在事件上（openUrl），「直接打开 App」和「按步骤做」
  /// 是两套执行方式。合并之后它就跟着那一步走——一个事件里可以有好几步
  /// 分别打开不同的 App，各带各的退路。
  final String url;

  /// 打开别的 App 的那一步，`go` 存成 `app:<包名>`。
  ///
  /// 不为一个动作单开一列：`go` 本来就是「这一步在哪儿做」，去别的 App
  /// 也算去哪儿。老库不用迁，读出来就是一步。
  static const String appPrefix = 'app:';

  const RoutineStep(this.text,
      {this.secs = 0,
      this.counts = 0,
      this.ref = '',
      this.go = '',
      this.goLabel = '',
      this.url = ''});

  /// 造一步「打开某个 App」。secs>0 表示这一步带了计时提醒（到点喊回来）。
  factory RoutineStep.openApp(String pkg,
      {String name = '', String url = '', int secs = 0}) {
    final p = pkg.trim();
    final n = name.trim().isEmpty ? p : name.trim();
    return RoutineStep('打开 $n',
        go: '$appPrefix$p', goLabel: n, url: url.trim(), secs: secs);
  }

  Map<String, dynamic> toJson() => {
        'text': text,
        'secs': secs,
        'counts': counts,
        'ref': ref,
        'go': go,
        'goLabel': goLabel,
        'url': url,
      };

  static RoutineStep fromJson(Map m) => RoutineStep(
        '${m['text'] ?? ''}',
        secs: (m['secs'] as num?)?.toInt() ?? 0,
        counts: (m['counts'] as num?)?.toInt() ?? 0,
        ref: '${m['ref'] ?? ''}',
        go: '${m['go'] ?? ''}',
        goLabel: '${m['goLabel'] ?? ''}',
        url: '${m['url'] ?? ''}',
      );

  /// 这一步要不要跳去别的模块做。
  bool get hasGo => go.trim().isNotEmpty;

  /// 这一步是「打开另一个 App」，不是跳到 App 里的某个模块。
  bool get opensApp => go.trim().startsWith(appPrefix);

  String get appPackage =>
      opensApp ? go.trim().substring(appPrefix.length) : '';

  /// 界面上怎么喊这个 App。选了 App 就有名字，手填包名时退回包名。
  String get appName => goLabel.trim().isNotEmpty ? goLabel.trim() : appPackage;

  /// 步骤副标题只显示计时秒数。「个数」在 V6.24.13 已从界面移除，
  /// counts 字段仍保留在 JSON 里以兼容旧数据，但不再展示。
  String get detail => secs > 0 ? '$secs 秒' : '';
}

class RoutineVersion {
  final int routineId;
  final int version;
  final List<RoutineStep> steps;
  final String source;
  final String note;
  final String createdAt;
  const RoutineVersion({
    required this.routineId,
    required this.version,
    required this.steps,
    this.source = 'seed',
    this.note = '',
    this.createdAt = '',
  });
}

class RoutineDef {
  final int id;
  final String name;
  final String kind; // drain / charge / neutral
  final String icon;
  final int windowStart; // 从 0:00 起的分钟数
  final int windowEnd;
  final String weekdays; // '' = 每天；'1,2,3' = 周一至周三（1=周一）
  final String endCondition;
  final int minEnergy; // 0 累 / 1 一般 / 2 清醒
  final int quotaPerDay;
  final String mode; // steps / open
  final String openPackage;
  final String openAppName; // 给人看的名字（「蓝色星原：旅谣」），包名只给系统
  final String openUrl;
  final int activeVersion;
  final String material; // '' / 'culture'：这条事件要不要从文化库里取素材
  /// 属于哪个模块（见 event_domain.dart）。文化页只列 culture，医疗页只列 medical。
  final String domain;

  /// 医疗类事件：预计回多少电。别的来源不用，留 0。
  final int gain;

  /// 医疗类事件：预计要多久。治疗卡片上写「开始 N 分钟」。
  final int minutes;

  /// 一个事件可以有多个时段：早上一次、中午一次、睡前一次。
  /// 空 = 用 windowStart / windowEnd 那一段（老数据都是这样）。
  /// 非空时每项是 [开始分钟, 结束分钟]，判断命中只看这几段。
  final List<List<int>> windows;
  final bool enabled; // 关掉只是不推，历史还在
  final List<RoutineStep> quickSteps; // 2 分钟版：累的时候只做这几步
  /// 归属的规划目标（路径文本，如「科技树 › 健康 › 体重减到105斤」）。
  /// 空 = 没挂目标，复盘里算「规划外」。
  final String planGoal;

  /// '' = 不提醒，daily = 每天本地时间，once = 指定时间只响一次。
  final String reminderMode;
  /// daily 存自午夜起的分钟数，once 存 Unix 毫秒。
  final int reminderTime;

  const RoutineDef({
    required this.id,
    required this.name,
    required this.kind,
    required this.icon,
    required this.windowStart,
    required this.windowEnd,
    required this.weekdays,
    required this.endCondition,
    required this.minEnergy,
    required this.quotaPerDay,
    required this.mode,
    required this.openPackage,
    this.openAppName = '',
    required this.openUrl,
    required this.activeVersion,
    required this.material,
    this.domain = kDomToday,
    this.gain = 0,
    this.minutes = 0,
    this.windows = const [],
    this.enabled = true,
    this.quickSteps = const [],
    this.planGoal = '',
    this.reminderMode = '',
    this.reminderTime = 0,
  });

  /// 复制一份、改几个字段。列表里就地改开关时用它，比手写 20 个参数稳。
  RoutineDef copyWith({
    bool? enabled,
    String? domain,
    int? gain,
    int? minutes,
    String? planGoal,
  }) =>
      RoutineDef(
        id: id,
        name: name,
        kind: kind,
        icon: icon,
        windowStart: windowStart,
        windowEnd: windowEnd,
        weekdays: weekdays,
        endCondition: endCondition,
        minEnergy: minEnergy,
        quotaPerDay: quotaPerDay,
        mode: mode,
        openPackage: openPackage,
        openAppName: openAppName,
        openUrl: openUrl,
        activeVersion: activeVersion,
        material: material,
        domain: domain ?? this.domain,
        gain: gain ?? this.gain,
        minutes: minutes ?? this.minutes,
        windows: windows,
        enabled: enabled ?? this.enabled,
        quickSteps: quickSteps,
        planGoal: planGoal ?? this.planGoal,
        reminderMode: reminderMode,
        reminderTime: reminderTime,
      );

  RoutineKind get k => kindOf(kind);
  bool get isOpen => mode == 'open';
  bool get hasQuick => !isOpen && quickSteps.isNotEmpty;

  /// 实际生效的时段。老数据没有 windows_json，就退化成原来那一段。
  List<List<int>> get spans => windows.isEmpty
      ? [
          [windowStart, windowEnd]
        ]
      : windows;

  /// start == end 表示全天；start > end 表示跨零点（睡前那种）。
  static bool _inSpan(int m, int start, int end) {
    if (start == end) return true;
    if (start < end) return m >= start && m < end;
    return m >= start || m < end;
  }

  static int _leftInSpan(int m, int start, int end) {
    if (start == end) return 24 * 60;
    if (start < end) return (end - m).clamp(0, 24 * 60);
    if (m >= start) return (24 * 60 - m) + end;
    return (end - m).clamp(0, 24 * 60);
  }

  bool inWindow(DateTime now) {
    if (weekdays.trim().isNotEmpty) {
      final wd = now.weekday.toString();
      if (!weekdays.split(',').map((e) => e.trim()).contains(wd)) {
        return false;
      }
    }
    final m = now.hour * 60 + now.minute;
    return spans.any((w) => _inSpan(m, w[0], w[1]));
  }

  /// 距离「这一段」关闭还有多少分钟；不在任何一段里就给最近的下一段还差多久。
  int minutesLeft(DateTime now) {
    final m = now.hour * 60 + now.minute;
    var best = -1;
    for (final w in spans) {
      if (!_inSpan(m, w[0], w[1])) continue;
      final left = _leftInSpan(m, w[0], w[1]);
      if (left > best) best = left;
    }
    if (best >= 0) return best;
    var soon = 24 * 60;
    for (final w in spans) {
      final d = (w[0] - m) % (24 * 60);
      if (d < soon) soon = d;
    }
    return soon == 24 * 60 ? 0 : soon;
  }

  /// 两段以上时写成「07:00–08:00 / 21:00–23:00」。
  String get windowLabel =>
      spans.map((w) => '${_hm(w[0])}–${_hm(w[1])}').join(' / ');

  static String _hm(int minutes) {
    final m = minutes % (24 * 60);
    final h = m ~/ 60;
    final mi = m % 60;
    return '${h.toString().padLeft(2, '0')}:${mi.toString().padLeft(2, '0')}';
  }

  String get kindLabel {
    switch (k) {
      case RoutineKind.drain:
        return '耗电';
      case RoutineKind.charge:
        return '回电';
      default:
        return '中性';
    }
  }

  /// '1,2,3' → '周一、周二、周三'；空 → '每天'。
  String get weekdaysLabel {
    final raw = weekdays.trim();
    if (raw.isEmpty) return '每天';
    const names = ['一', '二', '三', '四', '五', '六', '日'];
    final ds = <String>[];
    for (final p in raw.split(',')) {
      final v = int.tryParse(p.trim());
      if (v != null && v >= 1 && v <= 7) ds.add('周${names[v - 1]}');
    }
    return ds.isEmpty ? '每天' : ds.join('、');
  }
}

class RoutineRun {
  final int id;
  final int routineId;
  final int version;
  final String date;
  final String startedAt;
  final String endedAt;
  final int doneSteps;
  final int totalSteps;
  final int abortedAt; // 0 = 没中断
  final int feel; // -1 没打分 / 0 太简单 / 1 刚好 / 2 太难
  final bool completed;

  /// 结局：done / aborted / unset / discard / paused，见 RoutineDb.endStateOf。
  final String endState;

  /// 是否 2 分钟版（恢复现场要沿用原来的脚本）。
  final bool quick;

  /// 开始来源（pick / swap / reject / choose / reminder ……）。
  final String source;

  /// 下一步下标（0 基）；等于步骤数表示已走完、停在收尾面板。
  final int curStep;

  /// 步骤计时：到点时间（Unix 毫秒，0 = 没在计时）与对应步骤下标（-1 = 无）。
  final int timerEnd;
  final int timerStep;

  /// 步骤日志原始 JSON（每步完成/跳过的时间戳）。
  final String stepLogRaw;

  /// 开始那一刻的电量档（0 / 1 / 2，-1 = 没记到）。
  final int startTier;

  /// 中断原因（只有 aborted 时会有）。
  final String abortReason;

  const RoutineRun({
    required this.id,
    required this.routineId,
    required this.version,
    required this.date,
    required this.startedAt,
    this.endedAt = '',
    this.doneSteps = 0,
    this.totalSteps = 0,
    this.abortedAt = 0,
    this.feel = -1,
    this.completed = false,
    this.endState = '',
    this.quick = false,
    this.source = '',
    this.curStep = 0,
    this.timerEnd = 0,
    this.timerStep = -1,
    this.stepLogRaw = '',
    this.startTier = -1,
    this.abortReason = '',
  });

  /// 解析出来的步骤日志。
  List<Map<String, dynamic>> get stepLog {
    final raw = stepLogRaw.trim();
    if (raw.isEmpty) return const [];
    try {
      final d = jsonDecode(raw);
      if (d is List) {
        return d
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
    } catch (_) {}
    return const [];
  }

  /// 跳过了几步：从日志里数，避免再加一列。
  int get skippedSteps {
    var n = 0;
    for (final e in stepLog) {
      if (e['skip'] == true) n++;
    }
    return n;
  }

  /// 今天还没结束（进行中 / 暂停）。
  bool get isUnfinished => endState.isEmpty || endState == kEndPaused;

  static RoutineRun fromRow(Map row) => RoutineRun(
        id: (row['id'] as num?)?.toInt() ?? 0,
        routineId: (row['routine_id'] as num?)?.toInt() ?? 0,
        version: (row['version'] as num?)?.toInt() ?? 1,
        date: '${row['date'] ?? ''}',
        startedAt: '${row['started_at'] ?? ''}',
        endedAt: '${row['ended_at'] ?? ''}',
        doneSteps: (row['done_steps'] as num?)?.toInt() ?? 0,
        totalSteps: (row['total_steps'] as num?)?.toInt() ?? 0,
        abortedAt: (row['aborted_at'] as num?)?.toInt() ?? 0,
        feel: (row['feel'] as num?)?.toInt() ?? -1,
        completed: (row['completed'] as num?)?.toInt() == 1,
        endState: '${row['end_state'] ?? ''}',
        quick: (row['quick'] as num?)?.toInt() == 1,
        source: '${row['source'] ?? ''}',
        curStep: (row['cur_step'] as num?)?.toInt() ?? 0,
        timerEnd: (row['timer_end'] as num?)?.toInt() ?? 0,
        timerStep: (row['timer_step'] as num?)?.toInt() ?? -1,
        stepLogRaw: '${row['step_log'] ?? ''}',
        startTier: (row['start_tier'] as num?)?.toInt() ?? -1,
        abortReason: '${row['abort_reason'] ?? ''}',
      );
}

/// 一条推荐结果。只给一条——这是「消除选择」的全部实现。
class RoutinePick {
  final RoutineDef routine;
  final RoutineVersion version;
  final String reason;
  final List<RoutineDef> others;

  const RoutinePick({
    required this.routine,
    required this.version,
    required this.reason,
    this.others = const [],
  });
}

/// 存完的结果：改了步骤就会升版本，界面用它告诉用户「现在是 v3」。
class RoutineSaveResult {
  final int id;
  final int version;
  const RoutineSaveResult({required this.id, required this.version});
}

String _dateKey(DateTime t) =>
    '${t.year.toString().padLeft(4, '0')}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

/// 没手动选过电量时，按时间段猜一个。
/// 100 分制没人测得准，三档才是人真实的感受粒度。
///
/// V5.7 起真正的默认值在 battery.dart（首页和医疗页读同一份），
/// 这里保留转发是为了不打断既有测试和调用方。
int guessEnergy(DateTime now) => guessEnergyTier(now);

// ==================== 反馈与学习 ====================
//
// 推荐要能「越用越准」，前提是把体验记下来。这里只记原始流
// （routine_feedback 一张表），分数是查的时候现算的——
// 想换算法，历史还在，重算就行。
//
// 三个信号比一个「完成」值钱：
//   - 换掉：唯一纯粹的负反馈（做完可能是因为习惯，换掉只因为此刻不想）；
//   - 推了没点：连续一个月不碰，比换一次更能说明问题；
//   - 做完且电量升档：唯一能证明「这件事真的有用」的证据。

/// 推了但没点。弱负反馈：可能没看见，也可能看见了不想做。
const int kFbShown = 0;

/// 点了「不是这个」。
const int kFbRejected = 1;

/// 开始了又退出。
const int kFbQuit = 2;

/// 做完了。
const int kFbDone = 3;

/// 做完且之后电量升了一档。
const int kFbDoneUp = 4;

/// 反馈里那格电量的来路（V6.18）。
///
/// 「现在一般」是你手点的，还是 4 小时没记录后按时间段猜的，含义差很远：
/// 猜出来的东西拿去解释「为什么拒了」，会把复盘带进沟里。所以分开存。
const int kTierGuessed = 0;
const int kTierManual = 1;

/// 同一事件 2 分钟内再点「不是这个」：合并成一条（rej_n + 1），不新增。
///
/// 以前点几下记几条，一天 4 下就把 28 天的完成量全抵消了，
/// 复盘里还显示成「被拒 4 次」——其实人只做了一次「滑走」。
const Duration kRejectMergeWindow = Duration(minutes: 2);

/// 曝光：同一事件多久内重新出现不算「又推了一次」。
const Duration kShownGap = Duration(minutes: 30);

/// 曝光每天最多记几次（防止反复切页重挑把数字灌大）。
const int kShownCapPerDay = 8;

/// 时段：早 / 午 / 晚 / 夜。和电量档一起组成 12 个桶。
///
/// 不按星期几分：一年三百个样本摊到 84 个桶里，每桶十几条，全是噪声。
int energySlot(DateTime t) {
  final h = t.hour;
  if (h >= 6 && h < 11) return 0;
  if (h >= 11 && h < 17) return 1;
  if (h >= 17 && h < 22) return 2;
  return 3;
}

/// 一个事件的学习结果：加分 + 一句能看懂的理由。
class LearnScore {
  final double score;
  final String why;

  /// 这个结论用了几个样本（0 表示纯粹是探索，没有数据）。
  final int n;
  const LearnScore(this.score, {this.why = '', this.n = 0});
}

class _FbAcc {
  double good = 0;
  double bad = 0;
  int count = 0;

  void add(int signal) {
    switch (signal) {
      case kFbRejected:
        bad += 1.0;
        break;
      case kFbQuit:
        bad += 0.5;
        break;
      case kFbDone:
        good += 1.0;
        break;
      case kFbDoneUp:
        // V6.15.1：旧数据里「做完电量升档」不再算「更有证明力」的强信号——
        // 电量是随手打的分，升降不归因于事件（多数是工作/休息/时间推移）。
        // 和普通完成同权，历史数据照常参与计算，但不再新增这类信号。
        good += 1.0;
        break;
      case kFbShown:
        // 推了没反应：按 0.15 记，一个月天天推都不碰大约是 -4。
        bad += 0.15;
        break;
    }
    count++;
  }

  /// 拉普拉斯平滑，先验 0.5。样本为 0 时正好输出 0（中性），
  /// 所以新事件不会被罚，也不会被抬。
  double get rate => (good + 1.5) / (good + bad + 3);
}

/// 纯函数：从反馈流算出每个事件的学习分。测试直接喂行，不用建库。
///
/// 回退顺序：精确桶（同电量档 + 同时段）→ 同电量档 → 全局。
/// 阈值 5 / 5 / 3：一条事件一个月在某个桶里通常只有几次，
/// 要求太高就永远学不到，太低就会被一次倒霉定终身。
Map<int, LearnScore> computeLearnScores(List rows, int energy, int slot) {
  final exact = <int, _FbAcc>{};
  final byEnergy = <int, _FbAcc>{};
  final all = <int, _FbAcc>{};

  // V6.18：曝光改成按「次」记之后（同一天可能 3-5 条），学习仍只认「一天
  // 露过面」——否则「推了没点」会因为曝光数变真实而突然变重。
  // 拒绝也按 30 分钟聚一次：防住老库里同一轮连点的多条，以及异常情况。
  final ordered = [...rows]
    ..sort((a, b) => '${a['at'] ?? ''}'.compareTo('${b['at'] ?? ''}'));
  final shownDays = <String>{};
  final lastReject = <int, DateTime>{};

  for (final r in ordered) {
    final id = (r['routine_id'] as num?)?.toInt();
    final sig = (r['signal'] as num?)?.toInt();
    if (id == null || sig == null) continue;
    final atRaw = '${r['at'] ?? ''}';
    final at = DateTime.tryParse(atRaw);
    if (sig == kFbShown && atRaw.length >= 10) {
      if (!shownDays.add('$id/${atRaw.substring(0, 10)}')) continue;
    }
    if (sig == kFbRejected && at != null) {
      final prev = lastReject[id];
      if (prev != null && at.difference(prev) < const Duration(minutes: 30)) {
        continue;
      }
      lastReject[id] = at;
    }
    final e = (r['energy'] as num?)?.toInt() ?? 1;
    final s = (r['slot'] as num?)?.toInt() ?? 0;
    all.putIfAbsent(id, _FbAcc.new).add(sig);
    if (e == energy) {
      byEnergy.putIfAbsent(id, _FbAcc.new).add(sig);
      if (s == slot) exact.putIfAbsent(id, _FbAcc.new).add(sig);
    }
  }

  final out = <int, LearnScore>{};
  for (final id in all.keys) {
    final ex = exact[id];
    final en = byEnergy[id];
    final gl = all[id]!;
    _FbAcc? use;
    String where;
    if (ex != null && ex.count >= 5) {
      use = ex;
      where = '这个时段';
    } else if (en != null && en.count >= 5) {
      use = en;
      where = '这种状态下';
    } else if (gl.count >= 3) {
      use = gl;
      where = '';
    } else {
      // 样本太少：不给分，但让它有机会被探索到。
      out[id] = const LearnScore(15, why: '还没怎么试过', n: 0);
      continue;
    }

    final p = use.rate;
    final score = 24 * (p - 0.5);
    final goodN = (use.good).round();
    final total = use.count;
    final why = goodN > 0 && total >= 3
        ? '$where $total 次里成 $goodN 次'
        : (p < 0.4 ? '$where 试过几次，都不了了之' : '');
    out[id] = LearnScore(score, why: why, n: total);
  }
  return out;
}

/// 挑一条。返回 null 表示这个点没有安排。
RoutinePick? pickRoutine({
  required List<RoutineDef> all,
  required Map<int, RoutineVersion> versions,
  required List<RoutineRun> runsToday,
  required int energy,
  required DateTime now,
  Map<int, LearnScore> learn = const {},
  int avoidId = 0,
}) {
  final candidates = <RoutineDef>[];
  final scores = <int, double>{};
  final reasons = <int, String>{};

  for (final r in all) {
    if (!r.enabled || r.reminderMode == 'once') continue;
    if (!r.inWindow(now)) continue;
    if (energy < r.minEnergy) continue;
    final used =
        runsToday.where((x) => x.routineId == r.id && x.completed).length;
    if (used >= r.quotaPerDay) continue;

    var s = 100.0;
    switch (r.k) {
      case RoutineKind.drain:
        // 耗电的事要在还有余力的时候做；累的时候直接不候选。
        s += energy >= 2 ? 30 : 12;
        break;
      case RoutineKind.charge:
        // 回电的事越累越该做；清醒时让位给正事。
        s += energy == 0 ? 34 : (energy == 1 ? 8 : -8);
        break;
      case RoutineKind.neutral:
        s += 4;
        break;
    }
    if (used == 0) s += 8;
    if (r.minutesLeft(now) <= 90) s += 12; // 窗口快关了，加急
    final lb = learn[r.id];
    if (lb != null) s += lb.score;

    final bits = <String>[];
    if (lb != null && lb.why.isNotEmpty) bits.add(lb.why);
    bits.add('${r.windowLabel} 这一档');
    if (used == 0) {
      bits.add('今天还没做');
    } else {
      bits.add('今天第 ${used + 1} 次（上限 ${r.quotaPerDay}）');
    }
    if (r.k == RoutineKind.charge && energy == 0) {
      bits.add('你现在电量低，只适合回电');
    }
    if (r.minutesLeft(now) <= 90) {
      bits.add('还剩 ${r.minutesLeft(now)} 分钟窗口');
    }
    reasons[r.id] = bits.join(' · ');
    scores[r.id] = s;
    candidates.add(r);
  }

  if (candidates.isEmpty) return null;
  candidates.sort((a, b) => (scores[b.id] ?? 0).compareTo(scores[a.id] ?? 0));
  // 去重：上一条刚展示过的事件，这一轮只要还有别的候选就先让开。
  // 只剩它一个时才放行（不然「这个点只有这一件」会变成永远不推）。
  var topIndex = 0;
  if (avoidId > 0 &&
      candidates.length > 1 &&
      candidates.first.id == avoidId) {
    topIndex = 1;
  }
  final top = candidates[topIndex];
  final others = <RoutineDef>[
    for (var i = 0; i < candidates.length; i++)
      if (i != topIndex) candidates[i],
  ];
  return RoutinePick(
    routine: top,
    version: versions[top.id] ??
        RoutineVersion(routineId: top.id, version: 1, steps: const []),
    reason: reasons[top.id] ?? '',
    others: others,
  );
}

// ==================== 存取 ====================

/// 一次执行的结局。分四态的理由：
///
/// 只有**人明确点了按钮**才算「完成」或「中断」。按返回、切出去查东西、
/// 被系统杀掉、离开太久自动回首页——这些都不是人说的「我不做了」，
/// 只能记「未结算」。0 步且几秒内就离开的，多半是点错了，记「误触」，
/// 连「开始了一次」都不算。
const String kEndDone = 'done';
const String kEndAborted = 'aborted';
const String kEndUnset = 'unset';
const String kEndDiscard = 'discard';

/// 执行中途离开 / 切后台：保留现场，首页首屏给「继续」入口。
/// 和其它结局一样占「今天未结束 run」的那个唯一位置，但不算完成、也不算中断。
const String kEndPaused = 'paused';

/// 旧版本（V6.15 ～ V6.16）在 dispose 里补记时写死的原因。
const String kAutoCloseReason = '离开太久自动收掉';

/// 今天已经有一条没结束的 run（进行中 / 暂停），不允许再开第二条。
class UnfinishedRunException implements Exception {
  final RoutineRun existing;
  const UnfinishedRunException(this.existing);

  @override
  String toString() => 'UnfinishedRunException(run=${existing.id})';
}

class RoutineDb {
  /// 一行执行记录的结局。规则只有一条：看有没有人明确按过按钮。
  ///
  /// 老数据没有 end_state 列时按已存字段推：
  ///   - 完成 → done
  ///   - 原因非空且不是「自动收掉」→ aborted
  ///   - 有 aborted_at 但没体感（旧版 dispose 补的）→ unset
  ///   - 其余结束了的 → unset；还没结束的 → ''（进行中）
  static String endStateOf(Map row) {
    final v = '${row['end_state'] ?? ''}'.trim();
    if (v.isNotEmpty) return v;
    if (((row['completed'] as num?)?.toInt() ?? 0) == 1) return kEndDone;
    final reason = '${row['abort_reason'] ?? ''}'.trim();
    if (reason.isNotEmpty) {
      return reason == kAutoCloseReason ? kEndUnset : kEndAborted;
    }
    final feel = (row['feel'] as num?)?.toInt() ?? -1;
    final ab = (row['aborted_at'] as num?)?.toInt() ?? 0;
    // 旧版「太难了，先停」会写 aborted_at + feel=2；dispose 补记只写 aborted_at。
    if (ab > 0 && feel >= 0) return kEndAborted;
    final ended = '${row['ended_at'] ?? ''}'.trim();
    if (ended.isEmpty && ab == 0) return '';
    return kEndUnset;
  }

  /// v31 一次性回填：把老记录也归进四态。
  /// 0 步、没体感、没点过步骤、10 秒内结束的未结算 → 误触。
  static Future<void> backfillEndState(Database db) async {
    try {
      await _ensureColumn(db, 'routine_runs', 'end_state', "TEXT DEFAULT ''");
    } catch (_) {
      return;
    }
    List<Map<String, Object?>> rows;
    try {
      rows = await db.query('routine_runs',
          where: "end_state IS NULL OR end_state = ''");
    } catch (_) {
      return;
    }
    for (final r in rows) {
      var st = endStateOf(r);
      if (st.isEmpty) continue; // 还在进行中，不动
      if (st == kEndUnset) {
        final started = DateTime.tryParse('${r['started_at'] ?? ''}');
        final ended = DateTime.tryParse('${r['ended_at'] ?? ''}');
        final secs = (started == null || ended == null)
            ? -1
            : ended.difference(started).inSeconds;
        final doneSteps = (r['done_steps'] as num?)?.toInt() ?? 0;
        final feel = (r['feel'] as num?)?.toInt() ?? -1;
        final log = '${r['step_log'] ?? ''}'.trim();
        if (doneSteps == 0 && feel < 0 && log.isEmpty && secs >= 0 && secs < 10) {
          st = kEndDiscard;
        }
      }
      try {
        await db.update('routine_runs', {'end_state': st},
            where: 'id = ?', whereArgs: [r['id']]);
      } catch (_) {}
    }
  }

  static Future<void> ensureTables(Database db) async {
    await db.execute('''CREATE TABLE IF NOT EXISTS routines (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      name TEXT NOT NULL,
      kind TEXT DEFAULT 'neutral',
      icon TEXT DEFAULT '',
      window_start INTEGER DEFAULT 0,
      window_end INTEGER DEFAULT 0,
      weekdays TEXT DEFAULT '',
      end_condition TEXT DEFAULT '',
      min_energy INTEGER DEFAULT 0,
      quota_per_day INTEGER DEFAULT 1,
      mode TEXT DEFAULT 'steps',
      open_package TEXT DEFAULT '',
      open_url TEXT DEFAULT '',
      material TEXT DEFAULT '',
      sort_order INTEGER DEFAULT 0,
      active_version INTEGER DEFAULT 1,
      created_at TEXT NOT NULL
    )''');
    await db.execute('''CREATE TABLE IF NOT EXISTS routine_versions (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      routine_id INTEGER NOT NULL,
      version INTEGER NOT NULL,
      steps_json TEXT NOT NULL,
      source TEXT DEFAULT 'seed',
      note TEXT DEFAULT '',
      created_at TEXT NOT NULL,
      UNIQUE(routine_id, version)
    )''');
    await db.execute('''CREATE TABLE IF NOT EXISTS routine_runs (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      routine_id INTEGER NOT NULL,
      version INTEGER DEFAULT 1,
      date TEXT NOT NULL,
      started_at TEXT NOT NULL,
      ended_at TEXT DEFAULT '',
      done_steps INTEGER DEFAULT 0,
      total_steps INTEGER DEFAULT 0,
      aborted_at INTEGER DEFAULT 0,
      feel INTEGER DEFAULT -1,
      completed INTEGER DEFAULT 0,
      note TEXT DEFAULT ''
    )''');
    await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_runs_date ON routine_runs(date)');
    // v18：事件要能编辑——停用开关 + 2 分钟版脚本。
    await _ensureColumn(db, 'routines', 'enabled', 'INTEGER DEFAULT 1');
    await _ensureColumn(db, 'routines', 'quick_json', "TEXT DEFAULT ''");
    // v19：包名之外再存一个显示名，列表里不该出现「com.xxx.yyy」。
    await _ensureColumn(db, 'routines', 'open_app_name', "TEXT DEFAULT ''");
    // v20：事件下面挂一个工具库（链接 / 文本 / 别的 App / 图片）。
    await ToolDb.ensureTables(db);
    // v23：推荐要能学。这里只记原始流，不存聚合分——
    // 以后改算法（改权重、改窗口、改分桶）都能把历史重算一遍。
    await db.execute('''CREATE TABLE IF NOT EXISTS routine_feedback (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      routine_id INTEGER NOT NULL,
      at TEXT NOT NULL,
      signal INTEGER NOT NULL,
      energy INTEGER NOT NULL DEFAULT 1,
      slot INTEGER NOT NULL DEFAULT 0,
      note TEXT DEFAULT ''
    )''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_fb_routine '
        'ON routine_feedback(routine_id, at)');
    await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_fb_at ON routine_feedback(at)');
    // v32：反馈补上下文（V6.18）——电量是手点还是猜的、从哪条轮过来、
    // 合并了几次点击、完成是从哪进来的。只加列，老行按默认值读。
    await _ensureColumn(db, 'routine_feedback', 'tier_src', 'INTEGER DEFAULT 0');
    await _ensureColumn(db, 'routine_feedback', 'from_id', 'INTEGER DEFAULT 0');
    await _ensureColumn(db, 'routine_feedback', 'rej_n', 'INTEGER DEFAULT 1');
    await _ensureColumn(db, 'routine_feedback', 'via', "TEXT DEFAULT ''");
    // v25：事件带来源。以前所有事件都在文化页下面，等于默认「文化」；
    // 现在按来源分开，文化页只列文化类，医疗页只列治疗类。
    await _ensureColumn(db, 'routines', 'domain', "TEXT DEFAULT 'self'");
    await _ensureColumn(db, 'routines', 'gain', 'INTEGER DEFAULT 0');
    await _ensureColumn(db, 'routines', 'minutes', 'INTEGER DEFAULT 0');
    // v26：一个事件可以有几个时段（早/中/晚各一段），存成 [[起,止], ...]。
    await _ensureColumn(db, 'routines', 'windows_json', "TEXT DEFAULT ''");
    // v29：执行记录补四样（2 分钟版 / 怎么开始的 / 为什么停 / 每步时间）；
    // 状态记录补写入时间。放这里是为了「任何路径只要补过事件表，这几列就在」。
    await _ensureColumn(db, 'routine_runs', 'quick', 'INTEGER DEFAULT 0');
    await _ensureColumn(db, 'routine_runs', 'source', "TEXT DEFAULT ''");
    await _ensureColumn(db, 'routine_runs', 'abort_reason', "TEXT DEFAULT ''");
    await _ensureColumn(db, 'routine_runs', 'step_log', "TEXT DEFAULT ''");
    await _ensureColumn(db, 'status_records', 'recorded_at', "TEXT DEFAULT ''");
    // v30：开始执行那一刻的电量档（0/1/2，-1 = 没记到）。用来回答
    // 「累的时候哪些事做不成」——档位是开始前的条件，不是做完后的结果。
    await _ensureColumn(db, 'routine_runs', 'start_tier', 'INTEGER DEFAULT -1');
    // v31：结局四态。只有明确点了按钮才算「完成 / 中断」；系统自己收掉、
    // 按返回、切出去没回来的，一律「未结算」；0 步秒退的「误触」。
    await _ensureColumn(db, 'routine_runs', 'end_state', "TEXT DEFAULT ''");
    // v37：执行中断 → 暂停/继续。记下一步下标与本步计时，离开时 checkpoint。
    await ensureRunColumns(db);
    // v33：事件挂到规划目标（V6.20）。空 = 没挂，复盘算「规划外」。
    await _ensureColumn(db, 'routines', 'plan_goal', "TEXT DEFAULT ''");
    await ensureReminderColumns(db);
    await _backfillDomain(db);
    try {
      await migrateMedicalTreats(db);
    } catch (_) {}
  }

  /// 老库里 `material = 'culture'` 的事件，本来就是从文化素材库取料的那几条，
  /// 一次性标成文化事件。用 ui_states 打标记，避免以后把用户手动改过的又改回去。
  static Future<void> _backfillDomain(Database db) async {
    const key = 'mig_domain_v25';
    try {
      final got = await db.query('ui_states',
          where: 'state_key = ?', whereArgs: [key], limit: 1);
      if (got.isNotEmpty) return;
      await db.update('routines', {'domain': kDomCulture},
          where:
              "material = 'culture' AND (domain IS NULL OR domain = '' OR domain = 'self')");
      await db.insert('ui_states', {'state_key': key, 'state_val': '1'},
          conflictAlgorithm: ConflictAlgorithm.replace);
    } catch (_) {}
  }

  static Future<void> _ensureColumn(
      Database db, String table, String column, String def) async {
    try {
      final info = await db.rawQuery('PRAGMA table_info($table)');
      if (info.any((r) => '${r['name']}' == column)) return;
      await db.execute('ALTER TABLE $table ADD COLUMN $column $def');
    } catch (_) {}
  }

  /// V6.24.22（DB 37）：暂停/继续需要的三列。幂等，重复调用不会报错。
  static Future<void> ensureRunColumns(Database db) async {
    await _ensureColumn(db, 'routine_runs', 'cur_step', 'INTEGER DEFAULT 0');
    await _ensureColumn(db, 'routine_runs', 'timer_end', 'INTEGER DEFAULT 0');
    await _ensureColumn(db, 'routine_runs', 'timer_step', 'INTEGER DEFAULT -1');
  }

  /// V6.1：医疗的「治疗」并进事件表。
  ///
  /// 以前治疗是 medical_plans 里 `kind='treat'` 的一组行，只有医疗页看得见。
  /// 现在它是事件：有步骤、有版本、能被「现在」页推、能进学习排序。
  /// 原行保留但停用，`to_event = 1` 打标记——迁移只跑一次，
  /// 旧的 medical_events 还按 plan_id 对得上。
  static Future<int> migrateMedicalTreats(Database db) async {
    final info = await db.rawQuery('PRAGMA table_info(medical_plans)');
    if (info.isEmpty) return 0;
    await _ensureColumn(db, 'medical_plans', 'to_event', 'INTEGER DEFAULT 0');
    final rows = await db.query('medical_plans',
        where: "kind = 'treat' AND COALESCE(to_event, 0) = 0",
        orderBy: 'sort_order ASC, id ASC');
    if (rows.isEmpty) return 0;
    final now = DateTime.now().toIso8601String();
    var n = 0;
    for (final p in rows) {
      final title = '${p['title'] ?? ''}'.trim();
      if (title.isEmpty) continue;
      final minutes = (p['minutes'] as num?)?.toInt() ?? 0;
      final gain = (p['gain'] as num?)?.toInt() ?? 0;
      final steps = _treatSteps('${p['steps'] ?? ''}', title, minutes);
      final id = await db.insert('routines', {
        'name': title,
        'kind': 'charge',
        'icon': '🩹',
        'window_start': 0,
        'window_end': 0,
        'weekdays': '',
        'end_condition': '到点就停',
        'min_energy': 0,
        'quota_per_day': 3,
        'mode': 'steps',
        'open_package': '',
        'open_app_name': '',
        'open_url': '',
        'material': '',
        'domain': kDomMedical,
        'gain': gain,
        'minutes': minutes,
        'sort_order': 2000 + n,
        'active_version': 1,
        'enabled': ((p['active'] as num?)?.toInt() ?? 1) == 0 ? 0 : 1,
        'quick_json': '[]',
        'created_at': now,
      });
      await db.insert('routine_versions', {
        'routine_id': id,
        'version': 1,
        'steps_json': jsonEncode(steps.map((e) => e.toJson()).toList()),
        'source': 'import',
        'note': '从医疗的治疗搬过来',
        'created_at': now,
      });
      await db.update('medical_plans', {'to_event': 1, 'active': 0},
          where: 'id = ?', whereArgs: [p['id']]);
      // 旧流水还挂在 plan_id 上，指到新事件上，医疗页的「用过 N 次」才接得上。
      try {
        await db.update('medical_events', {'routine_id': id},
            where: "kind = 'treat' AND plan_id = ? "
                'AND COALESCE(routine_id, 0) = 0',
            whereArgs: [p['id']]);
      } catch (_) {}
      n++;
    }
    return n;
  }

  /// 治疗预案的步骤以前是「一行一句」的字符串数组，转成事件步骤。
  /// 没写步骤的，就用标题 + 时长当唯一一步——总比空脚本强。
  static List<RoutineStep> _treatSteps(String raw, String title, int minutes) {
    final out = <RoutineStep>[];
    try {
      final d = jsonDecode(raw);
      if (d is List) {
        for (final e in d) {
          final t = '$e'.trim();
          if (t.isNotEmpty) out.add(RoutineStep(t));
        }
      }
    } catch (_) {}
    if (out.isEmpty) {
      out.add(RoutineStep(title, secs: (minutes > 0 ? minutes : 10) * 60));
    }
    return out;
  }

  /// V6.13：把老的 emoji 图标按事件名换成新的插画图标。
  /// 只升级一次（DB 版本 28），之后用户自己挑的图标不会再被动。
  static Future<int> adoptEventIcons(Database db) async {
    final rows = await db.query('routines', columns: ['id', 'name', 'icon']);
    var n = 0;
    for (final r in rows) {
      final old = '${r['icon'] ?? ''}'.trim();
      if (eventIconDef(old) != null) continue;
      final next = adaptEventIcon('${r['name'] ?? ''}', old);
      if (next.isEmpty || next == old) continue;
      await db.update('routines', {'icon': next},
          where: 'id = ?', whereArgs: [r['id']]);
      n++;
    }
    return n;
  }

  /// 首次进来落四条种子事件。只在「一条都没有」的时候插，之后用户删了也不会复活。
  ///
  /// 迁移来的治疗事件不算——否则新装时先搬了 8 条医疗事件，
  /// 这里一看「非空」就走了，运动和睡前那几条永远不会出现。
  static Future<void> seed(Database db) async {
    final c = Sqflite.firstIntValue(await db.rawQuery(
            "SELECT COUNT(*) FROM routines WHERE COALESCE(domain, 'self') <> 'medical'")) ??
        0;
    if (c > 0) return;
    final now = DateTime.now().toIso8601String();

    Future<void> add({
      required String name,
      required String kind,
      required String icon,
      required int ws,
      required int we,
      required String end,
      required int minEnergy,
      required int quota,
      required String mode,
      String pkg = '',
      String url = '',
      String material = '',
      String domain = kDomToday,
      List<RoutineStep> steps = const [],
      List<RoutineStep> quick = const [],
    }) async {
      final id = await db.insert('routines', {
        'name': name,
        'kind': kind,
        'icon': icon,
        'window_start': ws,
        'window_end': we,
        'weekdays': '',
        'end_condition': end,
        'min_energy': minEnergy,
        'quota_per_day': quota,
        'mode': mode,
        'open_package': pkg,
        'open_url': url,
        'material': material,
        'domain': domain,
        'sort_order': 0,
        'active_version': 1,
        'enabled': 1,
        'quick_json': jsonEncode(quick.map((e) => e.toJson()).toList()),
        'created_at': now,
      });
      await db.insert('routine_versions', {
        'routine_id': id,
        'version': 1,
        'steps_json': jsonEncode(steps.map((e) => e.toJson()).toList()),
        'source': 'seed',
        'note': '第一版：先跑一次，再改',
        'created_at': now,
      });
    }

    // 耗电类：晚上运动
    await add(
      name: '晚上·运动',
      kind: 'drain',
      icon: 'ev:sport',
      ws: 19 * 60,
      we: 23 * 60,
      end: '做完 3 轮',
      minEnergy: 1,
      quota: 1,
      mode: 'steps',
      steps: const [
        RoutineStep('开合跳 1 分钟', secs: 60),
        RoutineStep('深蹲 15 个', counts: 15),
        RoutineStep('卷腹 15 个', counts: 15),
        RoutineStep('平板支撑 40 秒', secs: 40),
      ],
      quick: const [
        RoutineStep('深蹲 10 个', counts: 10),
        RoutineStep('平板 20 秒', secs: 20),
      ],
    );

    // 回电类：睡前短剧（跨零点窗口）
    await add(
      name: '睡前·短剧',
      kind: 'charge',
      icon: 'ev:drama',
      ws: 21 * 60 + 30,
      we: 30,
      end: '看完 2 集就停',
      minEnergy: 0,
      quota: 1,
      mode: 'open',
      pkg: 'com.phoenix.read',
      url: 'https://www.douyin.com',
    );

    // 回电类：工作间隙手游
    await add(
      name: '工作间隙·手游',
      kind: 'charge',
      icon: 'ev:game',
      ws: 9 * 60,
      we: 18 * 60,
      end: '玩完 1 局就停',
      minEnergy: 0,
      quota: 2,
      mode: 'open',
    );

    // 耗电类：早上学习，素材从文化库里取
    await add(
      name: '早上·学习',
      kind: 'drain',
      icon: 'ev:review',
      ws: 7 * 60,
      we: 10 * 60,
      end: '看 1 条 + 写 3 行',
      minEnergy: 2,
      quota: 1,
      mode: 'steps',
      material: 'culture',
      domain: kDomCulture,
      steps: const [
        RoutineStep('打开今天推的那条，看完', ref: 'culture'),
        RoutineStep('写 3 行：学到什么 / 不同意什么 / 要改什么'),
        RoutineStep('挑一句记到「今日」'),
      ],
      quick: const [
        RoutineStep('读 1 段，写 1 行', ref: 'culture'),
      ],
    );
  }

  static Future<void> ensureReminderColumns(Database db) async {
    await _ensureColumn(db, 'routines', 'reminder_mode', "TEXT NOT NULL DEFAULT ''");
    await _ensureColumn(db, 'routines', 'reminder_time', 'INTEGER NOT NULL DEFAULT 0');
  }

  static Future<List<RoutineDef>> load(Database db) async {
    final rows = await db.query('routines', orderBy: 'sort_order ASC, id ASC');
    return rows
        .map((r) => RoutineDef(
              id: (r['id'] as num?)?.toInt() ?? 0,
              name: '${r['name'] ?? ''}',
              kind: '${r['kind'] ?? 'neutral'}',
              icon: '${r['icon'] ?? ''}',
              windowStart: (r['window_start'] as num?)?.toInt() ?? 0,
              windowEnd: (r['window_end'] as num?)?.toInt() ?? 0,
              weekdays: '${r['weekdays'] ?? ''}',
              endCondition: '${r['end_condition'] ?? ''}',
              minEnergy: (r['min_energy'] as num?)?.toInt() ?? 0,
              quotaPerDay: (r['quota_per_day'] as num?)?.toInt() ?? 1,
              mode: '${r['mode'] ?? 'steps'}',
              openPackage: '${r['open_package'] ?? ''}',
              openAppName: '${r['open_app_name'] ?? ''}',
              openUrl: '${r['open_url'] ?? ''}',
              activeVersion: (r['active_version'] as num?)?.toInt() ?? 1,
              material: '${r['material'] ?? ''}',
              domain: normalizeDomain('${r['domain'] ?? ''}'),
              gain: (r['gain'] as num?)?.toInt() ?? 0,
              minutes: (r['minutes'] as num?)?.toInt() ?? 0,
              windows: _parseWindows('${r['windows_json'] ?? ''}'),
              enabled: (r['enabled'] as num?)?.toInt() != 0,
              quickSteps: _parseSteps('${r['quick_json'] ?? ''}'),
              planGoal: '${r['plan_goal'] ?? ''}',
              reminderMode: '${r['reminder_mode'] ?? ''}',
              reminderTime: (r['reminder_time'] as num?)?.toInt() ?? 0,
            ))
        .toList();
  }

  /// `[[420,480],[1260,1380]]` → List<List<int>>；坏数据当空，退回单段。
  static List<List<int>> _parseWindows(String raw) {
    if (raw.trim().isEmpty) return const [];
    try {
      final d = jsonDecode(raw);
      if (d is List) {
        final out = <List<int>>[];
        for (final e in d) {
          if (e is List && e.length >= 2) {
            final a = (e[0] as num?)?.toInt();
            final b = (e[1] as num?)?.toInt();
            if (a != null && b != null) out.add([a, b]);
          }
        }
        return out.length > 1 ? out : const [];
      }
    } catch (_) {}
    return const [];
  }

  static List<RoutineStep> _parseSteps(String raw) {
    if (raw.trim().isEmpty) return const [];
    try {
      final d = jsonDecode(raw);
      if (d is List) {
        return d.whereType<Map>().map((e) => RoutineStep.fromJson(e)).toList();
      }
    } catch (_) {}
    return const [];
  }

  /// 新装时给内置事件补一个 2 分钟版；只补空着的，不覆盖用户改过的。
  static Future<void> fillQuickDefaults(Database db) async {
    final rows = await db.query('routines',
        where: "quick_json IS NULL OR quick_json = ''");
    for (final r in rows) {
      final name = '${r['name'] ?? ''}';
      List<RoutineStep>? q;
      if (name.contains('运动')) {
        q = const [
          RoutineStep('深蹲 10 个', counts: 10),
          RoutineStep('平板 20 秒', secs: 20),
        ];
      } else if (name.contains('学习')) {
        q = const [RoutineStep('读 1 段，写 1 行', ref: 'culture')];
      }
      if (q == null) continue;
      await db.update('routines',
          {'quick_json': jsonEncode(q.map((e) => e.toJson()).toList())},
          where: 'id = ?', whereArgs: [r['id']]);
    }
  }

  static Future<Map<int, RoutineVersion>> loadVersions(
      Database db, List<RoutineDef> defs) async {
    final out = <int, RoutineVersion>{};
    for (final d in defs) {
      final rows = await db.query('routine_versions',
          where: 'routine_id = ? AND version = ?',
          whereArgs: [d.id, d.activeVersion],
          limit: 1);
      if (rows.isEmpty) {
        out[d.id] = RoutineVersion(
            routineId: d.id, version: d.activeVersion, steps: const []);
        continue;
      }
      final r = rows.first;
      List<RoutineStep> steps = const [];
      try {
        final raw = jsonDecode('${r['steps_json'] ?? '[]'}');
        if (raw is List) {
          steps =
              raw.whereType<Map>().map((e) => RoutineStep.fromJson(e)).toList();
        }
      } catch (_) {}
      out[d.id] = RoutineVersion(
        routineId: d.id,
        version: (r['version'] as num?)?.toInt() ?? 1,
        steps: steps,
        source: '${r['source'] ?? ''}',
        note: '${r['note'] ?? ''}',
      );
    }
    return out;
  }

  static String _encodeWindows(RoutineDef def) =>
      def.windows.length > 1 ? jsonEncode(def.windows) : '';

  /// 存一件事件（新建或改）。步骤变了就自动升一个版本，旧版本留着可回溯。
  static Future<RoutineSaveResult> save(
    Database db, {
    required RoutineDef def,
    required List<RoutineStep> steps,
    required List<RoutineStep> quickSteps,
    String note = '',
  }) async {
    final now = DateTime.now().toIso8601String();
    final stepsJson = jsonEncode(steps.map((e) => e.toJson()).toList());
    final quickJson = jsonEncode(quickSteps.map((e) => e.toJson()).toList());

    return db.transaction((txn) async {
      var id = def.id;
      var version = def.activeVersion;
      if (id <= 0) {
        final maxRow = await txn
            .rawQuery('SELECT COALESCE(MAX(sort_order), 0) m FROM routines');
        final sort =
            ((maxRow.isEmpty ? 0 : maxRow.first['m']) as num?)?.toInt() ?? 0;
        id = await txn.insert('routines', {
          'name': def.name,
          'kind': def.kind,
          'icon': def.icon,
          'window_start': def.windowStart,
          'window_end': def.windowEnd,
          'weekdays': def.weekdays,
          'end_condition': def.endCondition,
          'min_energy': def.minEnergy,
          'quota_per_day': def.quotaPerDay,
          'mode': def.mode,
          'open_package': def.openPackage,
          'open_app_name': def.openAppName,
          'open_url': def.openUrl,
          'material': def.material,
          'domain': def.domain,
          'gain': def.gain,
          'minutes': def.minutes,
          'windows_json': _encodeWindows(def),
          'sort_order': sort + 1,
          'active_version': 1,
          'enabled': def.enabled ? 1 : 0,
          'quick_json': quickJson,
          'plan_goal': def.planGoal,
          'reminder_mode': def.reminderMode,
          'reminder_time': def.reminderTime,
          'created_at': now,
        });
        version = 1;
        await txn.insert('routine_versions', {
          'routine_id': id,
          'version': 1,
          'steps_json': stepsJson,
          'source': 'manual',
          'note': note.isEmpty ? '第一版' : note,
          'created_at': now,
        });
      } else {
        final cur = await txn.query('routine_versions',
            where: 'routine_id = ? AND version = ?',
            whereArgs: [id, version],
            limit: 1);
        final oldJson = cur.isEmpty ? '' : '${cur.first['steps_json'] ?? ''}';
        final row = await txn.query('routines',
            columns: ['quick_json'], where: 'id = ?', whereArgs: [id], limit: 1);
        final oldQuick = row.isEmpty ? '' : '${row.first['quick_json'] ?? ''}';
        if (oldJson != stepsJson || oldQuick != quickJson) {
          version = version + 1;
          await txn.insert('routine_versions', {
            'routine_id': id,
            'version': version,
            'steps_json': stepsJson,
            'source': 'manual',
            'note': note.isEmpty ? '手动改了一版' : note,
            'created_at': now,
          });
        }
        await txn.update(
            'routines',
            {
              'name': def.name,
              'kind': def.kind,
              'icon': def.icon,
              'window_start': def.windowStart,
              'window_end': def.windowEnd,
              'weekdays': def.weekdays,
              'end_condition': def.endCondition,
              'min_energy': def.minEnergy,
              'quota_per_day': def.quotaPerDay,
              'mode': def.mode,
              'open_package': def.openPackage,
              'open_app_name': def.openAppName,
              'open_url': def.openUrl,
              'material': def.material,
              'domain': def.domain,
              'gain': def.gain,
              'minutes': def.minutes,
              'windows_json': _encodeWindows(def),
              'active_version': version,
              'enabled': def.enabled ? 1 : 0,
              'quick_json': quickJson,
              'plan_goal': def.planGoal,
              'reminder_mode': def.reminderMode,
              'reminder_time': def.reminderTime,
            },
            where: 'id = ?',
            whereArgs: [id]);
      }
      return RoutineSaveResult(id: id, version: version);
    });
  }

  static Future<void> setEnabled(Database db, int id, bool on) async {
    await db.update('routines', {'enabled': on ? 1 : 0},
        where: 'id = ?', whereArgs: [id]);
  }

  /// 医疗类事件做完了，往医疗流水补一条。
  ///
  /// 放在这里而不是 medical_page，是因为「现在」页也会推医疗事件——
  /// 执行完得记一笔，但 routine_page 不能反过来 import 医疗页（会成环）。
  /// helped：1 好一点 / -1 没用 / 0 没评价。只记录，不动电量。
  static Future<void> recordMedicalDone(
    Database db,
    RoutineDef r, {
    int helped = 0,
    int battery = 0,
  }) async {
    if (r.domain != kDomMedical) return;
    try {
      final now = DateTime.now();
      final d = '${now.year.toString().padLeft(4, '0')}-'
          '${now.month.toString().padLeft(2, '0')}-'
          '${now.day.toString().padLeft(2, '0')}';
      await db.insert('medical_events', {
        'date': d,
        'kind': 'treat',
        'plan_id': 0,
        'routine_id': r.id,
        'before_b': battery,
        'after_b': 0,
        'result': helped,
        'note': '',
        'created_at': now.toIso8601String(),
      });
    } catch (_) {}
  }

  static Future<void> remove(Database db, int id) async {
    await ToolDb.removeAllOf(db, id);
    await db
        .delete('routine_versions', where: 'routine_id = ?', whereArgs: [id]);
    await db.delete('routine_runs', where: 'routine_id = ?', whereArgs: [id]);
    await db.delete('routines', where: 'id = ?', whereArgs: [id]);
  }

  /// 一件事件的所有版本，新的在前。给「版本记录」用。
  static Future<List<RoutineVersion>> versionsOf(Database db, int id) async {
    final rows = await db.query('routine_versions',
        where: 'routine_id = ?', whereArgs: [id], orderBy: 'version DESC');
    return rows
        .map((r) => RoutineVersion(
              routineId: id,
              version: (r['version'] as num?)?.toInt() ?? 1,
              steps: _parseSteps('${r['steps_json'] ?? ''}'),
              source: '${r['source'] ?? ''}',
              note: '${r['note'] ?? ''}',
              createdAt: '${r['created_at'] ?? ''}',
            ))
        .toList();
  }

  static Future<List<RoutineRun>> runsToday(Database db, DateTime now) async {
    final rows = await db.query('routine_runs',
        where: 'date = ?', whereArgs: [_dateKey(now)], orderBy: 'id DESC');
    return rows.map(RoutineRun.fromRow).toList();
  }

  static Future<List<RoutineRun>> recentRuns(Database db,
      {int days = 7}) async {
    final since = _dateKey(DateTime.now().subtract(Duration(days: days)));
    final rows = await db.query('routine_runs',
        where: 'date >= ?', whereArgs: [since], orderBy: 'id DESC');
    return rows.map(RoutineRun.fromRow).toList();
  }

  /// 今天还没结束的执行（end_state 为 '' 或 'paused'），最多一条。
  static Future<RoutineRun?> unfinishedRun(Database db,
      {DateTime? now}) async {
    final t = now ?? DateTime.now();
    try {
      await ensureRunColumns(db);
      final rows = await db.query(
          'routine_runs',
          where: "date = ? AND (end_state IS NULL OR end_state = '' OR end_state = ?)",
          whereArgs: [_dateKey(t), kEndPaused],
          orderBy: 'id DESC',
          limit: 1);
      if (rows.isEmpty) return null;
      return RoutineRun.fromRow(rows.first);
    } catch (_) {
      return null;
    }
  }

  /// 取某条 run（暂停恢复 / 系统闹钟按 runId 找回同一条）。
  static Future<RoutineRun?> loadRun(Database db, int id) async {
    if (id <= 0) return null;
    try {
      await ensureRunColumns(db);
      final rows = await db.query('routine_runs',
          where: 'id = ?', whereArgs: [id], limit: 1);
      if (rows.isEmpty) return null;
      return RoutineRun.fromRow(rows.first);
    } catch (_) {
      return null;
    }
  }

  /// 取某个事件的**指定版本**步骤。版本不存在返回 null（用来区分「空脚本」和「原版本丢了」）。
  static Future<RoutineVersion?> loadVersion(
      Database db, int routineId, int version) async {
    try {
      final rows = await db.query('routine_versions',
          where: 'routine_id = ? AND version = ?',
          whereArgs: [routineId, version],
          limit: 1);
      if (rows.isEmpty) return null;
      final r = rows.first;
      return RoutineVersion(
        routineId: routineId,
        version: (r['version'] as num?)?.toInt() ?? version,
        steps: _parseSteps('${r['steps_json'] ?? ''}'),
        source: '${r['source'] ?? ''}',
        note: '${r['note'] ?? ''}',
        createdAt: '${r['created_at'] ?? ''}',
      );
    } catch (_) {
      return null;
    }
  }

  /// 跨天还没结束的 run：下次进来转 unset（走首页原「未结算」补记）。
  /// 只处理 date 早于今天的；今天正在进行的/暂停的不动。
  static Future<int> expireUnfinishedRuns(Database db, {DateTime? now}) async {
    final today = _dateKey(now ?? DateTime.now());
    try {
      await ensureRunColumns(db);
      final rows = await db.query(
          'routine_runs',
          columns: ['id'],
          where:
              "date < ? AND (end_state IS NULL OR end_state = '' OR end_state = ?)",
          whereArgs: [today, kEndPaused]);
      for (final r in rows) {
        await db.update('routine_runs', {'end_state': kEndUnset},
            where: 'id = ?', whereArgs: [r['id']]);
      }
      return rows.length;
    } catch (_) {
      return 0;
    }
  }

  /// 把今天还没结束的 run 都标成 paused（30 分钟自动回首页前调用）。
  /// 只改 end_state，不写 ended_at、不动进度与计时。
  static Future<int> pauseUnfinishedRuns(Database db, {DateTime? now}) async {
    final today = _dateKey(now ?? DateTime.now());
    try {
      await ensureRunColumns(db);
      final rows = await db.query(
          'routine_runs',
          columns: ['id'],
          where:
              "date = ? AND (end_state IS NULL OR end_state = '' OR end_state = ?)",
          whereArgs: [today, kEndPaused]);
      for (final r in rows) {
        await db.update('routine_runs', {'end_state': kEndPaused},
            where: 'id = ?', whereArgs: [r['id']]);
      }
      return rows.length;
    } catch (_) {
      return 0;
    }
  }

  /// 把某条未结束的 run 过期成 unset（跨天 / 原版本丢失）。
  static Future<void> expireRun(Database db, int id,
      {String state = kEndUnset}) async {
    try {
      await ensureRunColumns(db);
      await db.update('routine_runs', {'end_state': state},
          where: 'id = ?', whereArgs: [id]);
    } catch (_) {}
  }

  /// 离开页面算不算误触：0 步、无日志、还在第 0 步、进页不到 10 秒（且不是续做）。
  static bool isMistouch({
    required int doneSteps,
    required int curStep,
    required String stepLog,
    required Duration elapsed,
    bool resumed = false,
  }) {
    if (resumed) return false;
    if (doneSteps != 0 || curStep != 0) return false;
    if (stepLog.trim().isNotEmpty) return false;
    return !elapsed.isNegative && elapsed.inSeconds < 10;
  }

  /// 暂停 checkpoint：把当前现场立刻落库，end_state='paused'。
  /// **不写 ended_at，不转 unset**——人回来还是同一条 run。
  static Future<void> checkpointRun(
    Database db,
    int id, {
    required int doneSteps,
    required int totalSteps,
    required int curStep,
    required int timerEnd,
    required int timerStep,
    required String stepLog,
  }) async {
    try {
      await ensureRunColumns(db);
      await db.update(
          'routine_runs',
          {
            'done_steps': doneSteps,
            'total_steps': totalSteps,
            'cur_step': curStep,
            'timer_end': timerEnd,
            'timer_step': timerStep,
            'step_log': stepLog,
            'end_state': kEndPaused,
          },
          where: 'id = ?',
          whereArgs: [id]);
    } catch (_) {}
  }

  static Future<int> startRun(Database db, RoutineDef r, int totalSteps,
      {bool quick = false,
      String source = '',
      int startTier = -1,
      DateTime? now}) async {
    final t = now ?? DateTime.now();
    try {
      // 老库可能还没跑到 V6.15 / V6.16 的补列（测试里直接建库时）：补一下，
      // 不能因为一条新字段让「开始」写不进去。
      await _ensureColumn(db, 'routine_runs', 'quick', 'INTEGER DEFAULT 0');
      await _ensureColumn(db, 'routine_runs', 'source', "TEXT DEFAULT ''");
      await _ensureColumn(db, 'routine_runs', 'abort_reason', "TEXT DEFAULT ''");
      await _ensureColumn(db, 'routine_runs', 'step_log', "TEXT DEFAULT ''");
      await _ensureColumn(db, 'routine_runs', 'start_tier', 'INTEGER DEFAULT -1');
      await _ensureColumn(db, 'routine_runs', 'end_state', "TEXT DEFAULT ''");
      await ensureRunColumns(db);
    } catch (_) {}
    // 跨天未结束的先过期；然后今天只允许一条未结束 run（暂停也占位）。
    await expireUnfinishedRuns(db, now: t);
    final existing = await unfinishedRun(db, now: t);
    if (existing != null) throw UnfinishedRunException(existing);
    return db.insert('routine_runs', {
      'routine_id': r.id,
      'version': r.activeVersion,
      'date': _dateKey(t),
      'started_at': t.toIso8601String(),
      'total_steps': totalSteps,
      'feel': -1,
      'completed': 0,
      'quick': quick ? 1 : 0,
      'source': source,
      'start_tier': startTier,
      'cur_step': 0,
      'timer_end': 0,
      'timer_step': -1,
      'end_state': '',
    });
  }

  static Future<void> finishRun(
    Database db,
    int id, {
    required int doneSteps,
    required int totalSteps,
    required bool completed,
    int abortedAt = 0,
    int feel = -1,
    String abortReason = '',
    String stepLog = '',
    String endState = '',
    int? curStep,
  }) async {
    try {
      await _ensureColumn(db, 'routine_runs', 'abort_reason', "TEXT DEFAULT ''");
      await _ensureColumn(db, 'routine_runs', 'step_log', "TEXT DEFAULT ''");
      await _ensureColumn(db, 'routine_runs', 'end_state', "TEXT DEFAULT ''");
      await ensureRunColumns(db);
    } catch (_) {}
    // 没显式给结局时按最保守的算：完成了才算完成，其余都是「未结算」。
    final st = endState.isNotEmpty
        ? endState
        : (completed ? kEndDone : kEndUnset);
    final patch = <String, Object?>{
      'ended_at': DateTime.now().toIso8601String(),
      'done_steps': doneSteps,
      'total_steps': totalSteps,
      'aborted_at': abortedAt,
      'feel': feel,
      'completed': completed ? 1 : 0,
      'abort_reason': abortReason,
      'step_log': stepLog,
      'end_state': st,
      // 完成 / 跳过 / 不做了才清计时；系统闹钟也由页面同步撤掉。
      'timer_end': 0,
      'timer_step': -1,
    };
    if (curStep != null) patch['cur_step'] = curStep;
    await db.update('routine_runs', patch,
        where: 'id = ?', whereArgs: [id]);
  }

  /// 最近两天还没结算的执行（没点过任何按钮就离开了）。首页拿来补一句。
  static Future<List<Map<String, dynamic>>> unsettledRuns(Database db,
      {DateTime? now}) async {
    final n = now ?? DateTime.now();
    final from = _dateKey(n.subtract(const Duration(days: 1)));
    try {
      final rows = await db.rawQuery(
          'SELECT r.*, d.name AS routine_name FROM routine_runs r '
          'LEFT JOIN routines d ON d.id = r.routine_id '
          "WHERE r.end_state = 'unset' AND r.date >= ? "
          'ORDER BY r.id DESC LIMIT 3',
          [from]);
      return rows.map((e) => Map<String, dynamic>.from(e)).toList();
    } catch (_) {
      return const [];
    }
  }

  /// 给一条「未结算」补结局：做完了 / 没做 / 误点。
  static Future<void> resolveUnsettled(
      Database db, int runId, String state) async {
    final patch = <String, Object?>{'end_state': state};
    if (state == kEndDone) {
      patch['completed'] = 1;
    } else if (state == kEndAborted) {
      patch['abort_reason'] = '事后补记：没做';
    }
    await db.update('routine_runs', patch,
        where: 'id = ?', whereArgs: [runId]);
  }

  // ---- 时间模板 ----
  static const String _presetKey = 'routine_time_presets';

  /// 返回 null 表示「从没存过」，交给调用方塞默认值；
  /// 返回空列表表示用户自己把模板全删了，不要再塞回去。
  static Future<List<TimePreset>?> loadPresets(Database db) async {
    try {
      final raw = await getState(db, _presetKey);
      if (raw == null || raw.trim().isEmpty) return null;
      final d = jsonDecode(raw);
      if (d is! List) return null;
      return d.map(TimePreset.fromJson).whereType<TimePreset>().toList();
    } catch (_) {
      return null;
    }
  }

  static Future<void> savePresets(Database db, List<TimePreset> list) async {
    await setState(
        db, _presetKey, jsonEncode(list.map((e) => e.toJson()).toList()));
  }

  static Future<String?> getState(Database db, String key) async {
    final rows = await db.query('ui_states',
        where: 'state_key = ?', whereArgs: [key], limit: 1);
    if (rows.isEmpty) return null;
    return '${rows.first['state_val'] ?? ''}';
  }

  static Future<void> setState(Database db, String key, String val) async {
    await db.insert('ui_states', {'state_key': key, 'state_val': val},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// 当前的档位。V5.7 起不再读 ui_states 里的旧值——
  /// 那份只有首页知道，医疗页写的是另一套，两边永远对不上。
  static Future<int> energy(Database db, DateTime now) =>
      BatteryDb.current(db, now);

  static Future<void> setEnergy(Database db, int v, DateTime now) =>
      BatteryDb.set(db, v, source: 'home', at: now);

  // ---------- 反馈流 ----------

  /// 记一次反馈。所有信号都走这里，避免各处写法不一致。
  ///
  /// [energy] / [slot] 记录下来是为了以后能按上下文分桶重算，
  /// 而不是把当时的判断冻结进分数里。
  ///
  /// V6.18 起多带几样上下文（只增列，老调用不受影响）：
  ///   - [tierSrc]：这个电量是手点的还是按时间段猜的（不传就现查）；
  ///   - [fromId]：这次拒绝是从哪一条轮过来的（连拒时能串成一条链）；
  ///   - [rejN]：合并了几次点击（一次滑走连点 3 下 = 1 条、rej_n=3）；
  ///   - [via]：完成/开始是从哪来的（pick/swap/reject/choose）。
  static Future<void> recordFeedback(Database db, int routineId, int signal,
      {int? energy,
      DateTime? now,
      String note = '',
      int? tierSrc,
      int fromId = 0,
      int rejN = 1,
      String via = ''}) async {
    if (routineId <= 0) return;
    final t = now ?? DateTime.now();
    try {
      final e = energy ?? await BatteryDb.current(db, t);
      var src = tierSrc;
      if (src == null) {
        src = await BatteryDb.isManualFresh(db, t) ? kTierManual : kTierGuessed;
      }
      await db.insert('routine_feedback', {
        'routine_id': routineId,
        'at': t.toIso8601String(),
        'signal': signal,
        'energy': e.clamp(0, 2),
        'slot': energySlot(t),
        'note': note,
        'tier_src': src,
        'from_id': fromId,
        'rej_n': rejN,
        'via': via,
      });
    } catch (_) {
      // 记不上不该影响主流程：推荐退化成纯规则也比崩强。
    }
  }

  /// 推出去就记一次曝光。
  ///
  /// V6.18：同一事件 30 分钟内最多记一次（反复 _load 重新挑不算又推了一遍），
  /// 每天上限 8 次。这样「推到 N 次」才是真的露出次数，而不是「今天露过面」。
  /// 学习分里 shown 仍按每天最多 1 次计（见 computeLearnScores），
  /// 曝光数变真实，不会连带把「推了没点」的惩罚变重。
  static Future<void> recordShown(Database db, int routineId,
      {DateTime? now}) async {
    if (routineId <= 0) return;
    final t = now ?? DateTime.now();
    final day = _dateKey(t);
    try {
      final rows = await db.query('routine_feedback',
          columns: ['at'],
          where: "routine_id = ? AND signal = ? AND at LIKE ?",
          whereArgs: [routineId, kFbShown, '$day%'],
          orderBy: 'at DESC');
      if (rows.isNotEmpty) {
        final last = DateTime.tryParse('${rows.first['at'] ?? ''}');
        if (last != null && t.difference(last) < kShownGap) return;
        if (rows.length >= kShownCapPerDay) return;
      }
    } catch (_) {}
    await recordFeedback(db, routineId, kFbShown, now: t);
  }

  /// 记一次「不是这个」。
  ///
  /// - 2 分钟内对同一事件的连续点击合并成一条（rej_n 计数），不重复记负反馈；
  /// - [fromId] 记「从哪一条轮过来的」，方便复盘把连续拒绝串成「一次没找到」；
  /// - 调用方要保证：没有别的可换时不要调用（卡片没变，那不算拒绝）。
  static Future<void> recordReject(Database db, int routineId,
      {int fromId = 0, DateTime? now}) async {
    if (routineId <= 0) return;
    final t = now ?? DateTime.now();
    try {
      final since = t.subtract(kRejectMergeWindow).toIso8601String();
      final rows = await db.query('routine_feedback',
          columns: ['id', 'rej_n'],
          where: 'routine_id = ? AND signal = ? AND at >= ? AND at <= ?',
          whereArgs: [routineId, kFbRejected, since, t.toIso8601String()],
          orderBy: 'id DESC',
          limit: 1);
      if (rows.isNotEmpty) {
        final id = (rows.first['id'] as num).toInt();
        final n = (rows.first['rej_n'] as num?)?.toInt() ?? 1;
        // at 保留第一次点击的时间（那才是「什么时候拒的」），只累加次数。
        await db.update('routine_feedback', {'rej_n': n + 1},
            where: 'id = ?', whereArgs: [id]);
        return;
      }
    } catch (_) {}
    await recordFeedback(db, routineId, kFbRejected,
        now: t, fromId: fromId, rejN: 1);
  }

  /// 近 [days] 天算出来的学习分。查不到就返回空表（纯规则推荐）。
  static Future<Map<int, LearnScore>> learnScores(
      Database db, int energy, int slot,
      {DateTime? now, int days = 28}) async {
    final until = now ?? DateTime.now();
    final from = until.subtract(Duration(days: days)).toIso8601String();
    try {
      final rows = await db.query('routine_feedback',
          columns: ['routine_id', 'signal', 'energy', 'slot', 'at'],
          where: 'at >= ?',
          whereArgs: [from]);
      return computeLearnScores(rows, energy, slot);
    } catch (_) {
      return const {};
    }
  }
}
