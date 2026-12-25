// 事件的管理面：列表 + 编辑。
//
// 这一版补上 V5.0 欠的东西：
//   - 事件能新建 / 改 / 删 / 停用（以前只能长按换一条）；
//   - 步骤脚本能改，改完自动升版本，旧版本留档；
//   - 2 分钟版：累的时候不必跳过整件事，做一个缩水版也算数；
//   - 首页的「今天完成 N 件」后面，终于有地方看这一周到底跑成什么样。

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sqflite/sqflite.dart';

import 'app_picker.dart';
import 'app_update.dart';
import 'event_domain.dart';
import 'event_icons.dart';
import 'event_reminders.dart';
import 'event_tile.dart';
import 'module_pick.dart';
import 'plan.dart';
import 'routine.dart';
import 'routine_page.dart' show openScheduledEvent;
import 'routine_tool.dart';
import 'routine_tools.dart';

const Color _kBg = Color(0xFF0B0F17);
const Color _kInk = Color(0xFFF8FAFC);
const Color _kSub = Color(0xFF94A3B8);
const Color _kCard = Color(0xFF151B26);
const Color _kLine = Color(0xFF243044);
const Color _kAmber = Color(0xFFFBBF24);
const Color _kGreen = Color(0xFF4ADE80);
const Color _kBlue = Color(0xFF7DD3FC);
const Color _kRed = Color(0xFFF87171);

String _hm(int minutes) {
  final m = minutes % (24 * 60);
  return '${(m ~/ 60).toString().padLeft(2, '0')}:${(m % 60).toString().padLeft(2, '0')}';
}

String _onceLabel(int timestamp) {
  final time = DateTime.fromMillisecondsSinceEpoch(timestamp);
  return '${_dateOf(time.toIso8601String())} ${_hm(time.hour * 60 + time.minute)}';
}

String _dateOf(String iso) {
  if (iso.length < 10) return iso;
  return iso.substring(0, 10);
}

// 事件列表换成亮色。
//
// 文化页、医疗页的入口本来就是浅底白卡，只有这一层列表是照着首页那套深色写的，
// 点进去像掉进另一个 App。这里单独给一组暖白的纸面：珊瑚做强调，
// 文字压到深灰——亮但不刺眼。
const Color _lbBg = Color(0xFFFFFAF7);
const Color _lbInk = Color(0xFF332F2D);
const Color _lbSub = Color(0xFF9A918C);
const Color _lbLine = Color(0xFFF2E9E4);
const Color _lbCard = Colors.white;
const Color _lbAccent = Color(0xFFDA8A9B);

/// 亮底上的三类色：耗电偏冷、回电偏暖、中性发灰。
Color _lbAccentOf(String kind) {
  if (kind == 'drain') return const Color(0xFF6E9FC4);
  if (kind == 'charge') return const Color(0xFFDE9B58);
  return const Color(0xFF9C9691);
}

// ==================== 事件列表 ====================

class RoutineListPage extends StatefulWidget {
  final Database db;

  /// null = 全部来源（从「现在」页进）。传 culture / medical 就只看那一类。
  /// 模块页进来的都是这一种——文化页不该看见治疗，医疗页也不该看见读书。
  final String? domain;
  const RoutineListPage({super.key, required this.db, this.domain});

  @override
  State<RoutineListPage> createState() => _RoutineListPageState();
}

class _RoutineListPageState extends State<RoutineListPage> {
  List<RoutineDef> _defs = [];
  Map<int, RoutineVersion> _versions = {};
  Map<int, int> _toolCounts = {};
  List<RoutineRun> _week = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final all = await RoutineDb.load(widget.db);
      final defs = widget.domain == null
          ? all
          : all.where((e) => e.domain == widget.domain).toList();
      final versions = await RoutineDb.loadVersions(widget.db, defs);
      final week = await RoutineDb.recentRuns(widget.db, days: 7);
      Map<int, int> tools = const {};
      try {
        tools = await ToolDb.counts(widget.db);
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _defs = defs;
        _versions = versions;
        _toolCounts = tools;
        _week = week;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _openEdit([RoutineDef? r]) async {
    final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => RoutineEditPage(
        db: widget.db,
        routine: r,
        initialDomain: widget.domain,
        initialSteps:
            r == null ? const [] : (_versions[r.id]?.steps ?? const []),
      ),
    ));
    if (ok == true) await _load();
  }

  Future<void> _toggle(RoutineDef r, bool on) async {
    // 先改界面，库在背后写；开关不该等一次 IO 才动。
    setState(() {
      final i = _defs.indexWhere((e) => e.id == r.id);
      if (i >= 0) _defs[i] = _defs[i].copyWith(enabled: on);
    });
    await RoutineDb.setEnabled(widget.db, r.id, on);
  }

  @override
  Widget build(BuildContext context) {
    final done = _week.where((e) => e.completed).length;
    final starts = _week.length;
    return Scaffold(
      backgroundColor: _lbBg,
      appBar: AppBar(
        backgroundColor: _lbBg,
        surfaceTintColor: _lbBg,
        elevation: 0,
        iconTheme: const IconThemeData(color: _lbInk),
        title: Text(
            widget.domain == null ? '全部事件' : '${domainName(widget.domain!)}事件',
            style: const TextStyle(
                fontSize: 16, fontWeight: FontWeight.w600, color: _lbInk)),
        actions: [
          TextButton(
            onPressed: () => _openEdit(),
            child: const Text('+ 新建',
                style: TextStyle(fontSize: 13, color: _lbAccent)),
          ),
          const SizedBox(width: 6),
        ],
      ),
      body: _loading
          ? const Center(
              child: SizedBox(
                  width: 20,
                  height: 20,
                  child:
                      CircularProgressIndicator(strokeWidth: 2, color: _kSub)))
          : _defs.isEmpty
              ? _empty()
              : RefreshIndicator(
                  onRefresh: _load,
                  color: _lbAccent,
                  backgroundColor: _lbCard,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                    children: [
                      Text(
                        '${_defs.length} 个${widget.domain == null ? '' : domainName(widget.domain!)}事件'
                        ' · 本周开始 $starts 次 · 完成 $done 次',
                        style:
                            const TextStyle(fontSize: 11, color: _lbSub),
                      ),
                      if (widget.domain == null) ...[
                        const SizedBox(height: 6),
                        Text(
                          '全部来源都在这里。各模块页只列自己的那一类，'
                          '「现在」页不看来源，谁合适推谁。',
                          style: TextStyle(
                              fontSize: 10.5,
                              height: 1.6,
                              color: _lbSub.withOpacity(0.75)),
                        ),
                      ],
                      const SizedBox(height: 14),
                      for (final r in _defs) _row(r),
                      const SizedBox(height: 18),
                      Text(
                        '关掉开关会暂停推荐和提醒，执行记录会保留。\n点一行进去改时间、结束条件、步骤脚本。',
                        style: TextStyle(
                            fontSize: 10.5,
                            height: 1.7,
                            color: _lbSub.withOpacity(0.65)),
                      ),
                    ],
                  ),
                ),
    );
  }

  Widget _empty() {
    return Center(
      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        Text(
            widget.domain == null
                ? '还没有事件'
                : '还没有${domainName(widget.domain!)}事件',
            style: const TextStyle(fontSize: 16, color: _lbInk)),
        const SizedBox(height: 8),
        const Text('事件 = 什么时候 + 做到哪算完 + 怎么做',
            style: TextStyle(fontSize: 11.5, color: _lbSub)),
        const SizedBox(height: 18),
        FilledButton(
          onPressed: () => _openEdit(),
          style: FilledButton.styleFrom(
            backgroundColor: _lbAccent,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
          ),
          child: const Text('建第一个', style: TextStyle(fontSize: 13)),
        ),
      ]),
    );
  }

  Widget _row(RoutineDef r) {
    final runs = _week.where((e) => e.routineId == r.id).toList();
    final done = runs.where((e) => e.completed).length;
    final last = runs.isEmpty ? null : runs.first;
    final version = _versions[r.id]?.version ?? r.activeVersion;
    // 没设时段的事件，windowLabel 会写成 00:00–00:00。那不是在说「随时」，
    // 只是在暴露一个默认值，别显示；星期为空时 weekdaysLabel 也是「每天」，
    // 和后面那句「每天 N 次」重复，一并省掉。
    final sub = <String>[
      if (widget.domain == null)
        '${domainIcon(r.domain)} ${domainName(r.domain)}',
      if (r.reminderMode != 'once' && (r.windowStart != 0 || r.windowEnd != 0))
        r.windowLabel,
      if (r.reminderMode != 'once' && r.weekdays.trim().isNotEmpty) r.weekdaysLabel,
      if (r.reminderMode != 'once') '每天 ${r.quotaPerDay} 次',
      if (r.reminderMode == 'daily') '每日提醒 ${_hm(r.reminderTime)}',
      if (r.reminderMode == 'once') '单次提醒 ${_onceLabel(r.reminderTime)}',
      'v$version',
    ];
    if ((_toolCounts[r.id] ?? 0) > 0) sub.add('${_toolCounts[r.id]} 个工具');
    if (done > 0) sub.add('本周完成 $done 次');
    if (last != null && last.feel == 2) sub.add('上次：太难');
    if (last != null && last.abortedAt > 0)
      sub.add('上次断在第 ${last.abortedAt} 步');

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: EventTile(
        routine: r,
        lines: sub,
        accent: _lbAccentOf(r.kind),
        ink: _lbInk,
        sub: _lbSub,
        card: _lbCard,
        line: _lbLine,
        dim: !r.enabled,
        onTap: () => _openEdit(r),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (r.enabled && r.reminderMode.isNotEmpty)
              IconButton(
                tooltip: '开始执行',
                icon: const Icon(Icons.play_circle_outline, color: _lbInk),
                onPressed: () async {
                  await openScheduledEvent(context, widget.db, r.id);
                  if (mounted) await _load();
                },
              ),
            Transform.scale(
              scale: 0.78,
              child: Switch(
                value: r.enabled,
                onChanged: (v) => _toggle(r, v),
                activeTrackColor: _lbAccent.withOpacity(0.45),
                activeColor: _lbAccent,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ==================== 编辑一件事件 ====================

class RoutineEditPage extends StatefulWidget {
  final Database db;
  final RoutineDef? routine;
  final List<RoutineStep> initialSteps;

  /// 新建时默认落在哪个模块（从文化页进来就是 culture，医疗页就是 medical）。
  final String? initialDomain;
  const RoutineEditPage({
    super.key,
    required this.db,
    this.routine,
    this.initialSteps = const [],
    this.initialDomain,
  });

  @override
  State<RoutineEditPage> createState() => _RoutineEditPageState();
}

class _RoutineEditPageState extends State<RoutineEditPage>
    with WidgetsBindingObserver {
  late String _reminderMode;
  late int _reminderTime;
  Map<String, bool>? _reminderStatus;
  late final TextEditingController _name;
  late final TextEditingController _end;
  late final TextEditingController _iconCtrl;

  late String _icon;

  /// 用户手动挑过图标之后，改名字就不再自动跟着换。
  bool _iconTouched = false;

  /// 自己填 emoji 的输入框默认收起，省地方。
  bool _customIcon = false;

  late String _domain;
  late String _kind;

  /// 归属的规划目标（路径文本，如「科技树 › 健康 › 体重减到105斤」）。
  late String _planGoal;

  /// 这个事件的时段，至少一段。每项 [开始, 结束]，分钟。
  late List<List<int>> _wins;

  /// 预设 chip 套用到哪一段（点过哪个时间段就是哪个）。
  int _seg = 0;
  late Set<int> _days;
  late int _minEnergy;
  late int _quota;
  late bool _material;
  late bool _enabled;
  late bool _quickOn;
  late List<RoutineStep> _steps;
  late List<RoutineStep> _quick;
  List<TimePreset> _presets = kDefaultTimePresets;

  List<RoutineVersion> _history = [];
  bool _saving = false;

  bool get _isNew => widget.routine == null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final r = widget.routine;
    _reminderMode = r?.reminderMode ?? '';
    _reminderTime = r?.reminderTime ?? 0;
    if (_reminderMode.isNotEmpty) _refreshReminderStatus();
    _name = TextEditingController(text: r?.name ?? '');
    _end = TextEditingController(text: r?.endCondition ?? '');
    _icon = r?.icon ?? kDefaultEventIcon;
    _iconTouched = r != null;
    _customIcon = r != null && r.icon.trim().isNotEmpty && !isPresetEventIcon(r.icon);
    _iconCtrl = TextEditingController(text: _icon);
    _domain = r?.domain ?? widget.initialDomain ?? kDomToday;
    _kind = r?.kind ?? 'drain';
    _planGoal = r?.planGoal ?? '';
    _wins = r == null
        ? [
            [19 * 60, 21 * 60]
          ]
        : r.spans.map((e) => [e[0], e[1]]).toList();
    _days = <int>{
      for (final p in (r?.weekdays ?? '').split(','))
        if (int.tryParse(p.trim()) != null) int.parse(p.trim())
    };
    _minEnergy = r?.minEnergy ?? 1;
    _quota = r?.quotaPerDay ?? 1;
    _material = r?.material == 'culture';
    _enabled = r?.enabled ?? true;
    _quick = List<RoutineStep>.from(r?.quickSteps ?? const []);
    _quickOn = _quick.isNotEmpty;
    _steps = List<RoutineStep>.from(r == null
        ? widget.initialSteps
        : (widget.initialSteps.isEmpty ? const [] : widget.initialSteps));
    // 老的「直接打开 App」事件：那个 App 现在就是第一步。
    if (r != null && r.isOpen && r.openPackage.trim().isNotEmpty) {
      _steps.insert(
          0,
          RoutineStep.openApp(r.openPackage,
              name: r.openAppName, url: r.openUrl));
    }
    if (r != null && _steps.isEmpty) _loadSteps();
    if (r != null) _loadHistory();
    _loadPresets();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _reminderMode.isNotEmpty) {
      _refreshReminderStatus();
    }
  }

  Future<void> _refreshReminderStatus() async {
    try {
      final status = await EventReminders.channel.invokeMapMethod<String, bool>('status');
      if (mounted) setState(() => _reminderStatus = status);
    } on MissingPluginException {
      if (mounted) setState(() => _reminderStatus = const {});
    } on PlatformException {
      if (mounted) setState(() => _reminderStatus = const {});
    }
  }

  Future<void> _testReminder() async {
    final info = await EventReminders.testReminder();
    if (!mounted) return;
    if (info == null || info['ok'] == false) {
      _snack('测试提醒没发出去：${info?['error'] ?? '原生通道不可用'}');
      return;
    }
    final at = (info['scheduled'] as num?)?.toInt() ?? 0;
    final String when = at > 0
        ? _hm(DateTime.fromMillisecondsSinceEpoch(at).hour * 60 +
            DateTime.fromMillisecondsSinceEpoch(at).minute)
        : '已排上';
    _snack('已排上系统闹钟（$when）。3 秒后到点：持续振动 + 自动打开 App；现在可锁屏或切到桌面。');
    // 5 秒后自查：真实闹钟到底有没有在后台触发。
    await Future<void>.delayed(const Duration(milliseconds: 5000));
    if (!mounted) return;
    final fired = await EventReminders.lastFiredAt();
    if (!mounted) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (fired > 0 && now - fired < 8000) {
      _snack('✅ 闹钟已在后台触发。若屏幕没亮、没跳到 App，是系统拦了后台弹出——去「应用信息」允许自启动与后台运行。');
    } else {
      _snack('⚠️ 闹钟没在后台触发（可能被系统冻结）。去「应用信息」允许自启动 / 后台运行后，再点一次测试。');
    }
  }

  Future<void> _reminderSettings(String method) async {
    try {
      await EventReminders.channel.invokeMethod<void>(method);
      await _refreshReminderStatus();
    } on PlatformException {
      if (mounted) _snack('无法打开系统设置');
    }
  }

  Future<void> _pickReminderTime() async {
    final now = DateTime.now();
    if (_reminderMode == 'daily') {
      final time = await showTimePicker(
        context: context,
        initialTime: TimeOfDay(hour: _reminderTime ~/ 60, minute: _reminderTime % 60),
      );
      if (time != null && mounted) {
        setState(() => _reminderTime = time.hour * 60 + time.minute);
      }
      return;
    }
    final previous = DateTime.fromMillisecondsSinceEpoch(_reminderTime);
    final initial = previous.isAfter(now) ? previous : now.add(const Duration(minutes: 5));
    final last = DateTime(now.year + 20, 12, 31);
    final date = await showDatePicker(
      context: context,
      initialDate: initial.isAfter(last) ? now : initial,
      firstDate: DateUtils.dateOnly(now),
      lastDate: last,
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(initial));
    if (time == null || !mounted) return;
    final at = DateTime(date.year, date.month, date.day, time.hour, time.minute);
    if (!at.isAfter(DateTime.now())) {
      _snack('请选择未来的提醒时间');
      return;
    }
    setState(() => _reminderTime = at.millisecondsSinceEpoch);
  }

  Widget _reminderSection() => _section('到点提醒', [
    Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final type in const {'': '不提醒', 'daily': '每日定时', 'once': '一次性'}.entries)
          _chip(type.value, _reminderMode == type.key, () {
            if (_reminderMode == type.key) return;
            setState(() {
              _reminderMode = type.key;
              _reminderTime = type.key == 'daily' ? _wins.first[0] : 0;
            });
            if (type.key.isNotEmpty) _refreshReminderStatus();
            if (type.key == 'once') _pickReminderTime();
          }),
      ],
    ),
    if (_reminderMode.isNotEmpty) ...[
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.notifications_active_outlined, color: _kBlue),
        title: Text(_reminderMode == 'daily' ? '每天 ${_hm(_reminderTime)}' :
            (_reminderTime == 0 ? '选择日期和时间' : _onceLabel(_reminderTime)),
            style: const TextStyle(color: _kInk, fontSize: 13)),
        trailing: const Icon(Icons.edit_calendar_outlined, color: _kSub),
        onTap: _pickReminderTime,
      ),
      Text(
        _reminderMode == 'once'
            ? '用系统闹钟排程：到点持续振动并打开本 App，停在该事件的开始确认页；锁屏、其他 App 里也会震（不出声）。'
            : '用系统闹钟排程：按手机本地时间持续振动并打开本 App，进入开始确认页；锁屏、其他 App 里也会震（不出声）。',
        style: const TextStyle(color: _kSub, fontSize: 11),
      ),
      if (_reminderMode == 'once' && _reminderTime > 0 &&
          _reminderTime <= DateTime.now().millisecondsSinceEpoch)
        const Text('提醒时间已过，可选择新的时间。', style: TextStyle(color: _kSub, fontSize: 11)),
      if (!_enabled)
        const Text('事件已停用，启用后才会提醒。', style: TextStyle(color: _kAmber, fontSize: 11)),
      if (_reminderStatus?.isEmpty == true)
        const Text('系统提醒需要 Android 原生构建。', style: TextStyle(color: _kAmber, fontSize: 11)),
      if (_reminderStatus?['notifications'] == false)
        TextButton(
          onPressed: () => _reminderSettings('notificationSettings'),
          child: const Text('开启通知权限'),
        ),
      if (_reminderStatus?['fullscreen'] == false)
        TextButton(
          onPressed: () => _reminderSettings('fullScreenSettings'),
          child: const Text('开启全屏通知 · 锁屏时自动弹出'),
        ),
      if (_reminderStatus?['overlay'] == false)
        TextButton(
          onPressed: () => _reminderSettings('overlaySettings'),
          child: const Text('允许显示在其他应用上层 · 到点自动弹出页面'),
        ),
      if (_reminderStatus?['battery'] == false)
        TextButton(
          onPressed: () => _reminderSettings('batterySettings'),
          child: const Text('允许后台运行 · 忽略电池优化'),
        ),
      if (_reminderStatus != null && _reminderStatus!.isNotEmpty)
        TextButton(
          onPressed: _testReminder,
          child: const Text('3 秒后测试提醒（可先锁屏 / 切到桌面）'),
        ),
      const Text(
        '若锁屏 / 后台不响：到系统「应用信息」里允许自启动与后台运行（「强行停止」会清掉闹钟）。',
        style: TextStyle(color: _kSub, fontSize: 11),
      ),
    ],
  ]);

  /// 工具库只能挂在已经存在的事件上——新建时 id 还是 0，没有可挂的地方。
  Future<void> _openTools() async {
    final r = widget.routine;
    if (r == null) return;
    final name = _name.text.trim().isEmpty ? r.name : _name.text.trim();
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => RoutineToolsPage(
        db: widget.db,
        routineId: r.id,
        routineName: name,
      ),
    ));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _name.dispose();
    _end.dispose();
    _iconCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadSteps() async {
    final r = widget.routine;
    if (r == null) return;
    final map = await RoutineDb.loadVersions(widget.db, [r]);
    if (!mounted) return;
    final list = List<RoutineStep>.from(map[r.id]?.steps ?? const []);
    if (r.isOpen && r.openPackage.trim().isNotEmpty) {
      list.insert(0,
          RoutineStep.openApp(r.openPackage, name: r.openAppName, url: r.openUrl));
    }
    setState(() => _steps = list);
  }

  Future<void> _loadHistory() async {
    final r = widget.routine;
    if (r == null) return;
    final list = await RoutineDb.versionsOf(widget.db, r.id);
    if (!mounted) return;
    setState(() => _history = list);
  }

  Future<void> _loadPresets() async {
    final list = await RoutineDb.loadPresets(widget.db);
    if (!mounted || list == null) return;
    setState(() => _presets = list);
  }

  /// 当前编辑的那一段。删到只剩一段时 _seg 归零，越界也夹住。
  List<int> get _cur => _wins[_seg.clamp(0, _wins.length - 1)];

  Future<void> _persistPresets(List<TimePreset> list) async {
    await RoutineDb.savePresets(widget.db, list);
    if (!mounted) return;
    setState(() => _presets = list);
  }

  /// 把当前这对时间存成一档。同名就覆盖——「上班」改时间不该留两行。
  Future<void> _savePreset() async {
    final c = TextEditingController(text: suggestPresetName(_cur[0], _cur[1]));
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF151B26),
        title: const Text('存成模板', style: TextStyle(fontSize: 15, color: _kInk)),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(
              _wins.length > 1
                  ? '第 ${_seg + 1} 段 ${_hm(_cur[0])}–${_hm(_cur[1])}'
                  : '时段 ${_hm(_cur[0])}–${_hm(_cur[1])}',
              style: const TextStyle(fontSize: 11.5, color: _kSub)),
          const SizedBox(height: 12),
          TextField(
            controller: c,
            autofocus: true,
            style: const TextStyle(fontSize: 13.5, color: _kInk),
            decoration: _dec('给这一档起个名，比如「上班」'),
          ),
        ]),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child:
                const Text('算了', style: TextStyle(fontSize: 13, color: _kSub)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(c.text.trim()),
            child:
                const Text('存下', style: TextStyle(fontSize: 13, color: _kBlue)),
          ),
        ],
      ),
    );
    final label = (v ?? '').trim();
    c.dispose();
    if (label.isEmpty || !mounted) return;
    final list = List<TimePreset>.from(_presets)
      ..removeWhere((e) => e.label == label);
    list.add(TimePreset(label, _cur[0], _cur[1]));
    await _persistPresets(list);
    if (mounted) _snack('存好了：$label ${_hm(_cur[0])}–${_hm(_cur[1])}');
  }

  Future<void> _presetMenu(TimePreset p) async {
    final act = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: const Color(0xFF151B26),
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 6),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text('${p.label} · ${_hm(p.start)}–${_hm(p.end)}',
                  style: const TextStyle(fontSize: 12, color: _kSub)),
            ),
          ),
          ListTile(
            dense: true,
            leading: const Icon(Icons.update, size: 18, color: _kBlue),
            title: const Text('用现在的时间覆盖它',
                style: TextStyle(fontSize: 13.5, color: _kInk)),
            subtitle: Text('${_hm(_cur[0])}–${_hm(_cur[1])}',
                style: const TextStyle(fontSize: 10.5, color: _kSub)),
            onTap: () => Navigator.of(ctx).pop('update'),
          ),
          ListTile(
            dense: true,
            leading: const Icon(Icons.edit, size: 18, color: _kSub),
            title: const Text('改个名字',
                style: TextStyle(fontSize: 13.5, color: _kInk)),
            onTap: () => Navigator.of(ctx).pop('rename'),
          ),
          ListTile(
            dense: true,
            leading: const Icon(Icons.delete_outline, size: 18, color: _kRed),
            title: const Text('删掉这一档',
                style: TextStyle(fontSize: 13.5, color: _kRed)),
            onTap: () => Navigator.of(ctx).pop('delete'),
          ),
          const SizedBox(height: 6),
        ]),
      ),
    );
    if (act == null || !mounted) return;

    if (act == 'update') {
      final list = [
        for (final e in _presets)
          e.label == p.label ? TimePreset(e.label, _cur[0], _cur[1]) : e
      ];
      await _persistPresets(list);
      return;
    }
    if (act == 'delete') {
      await _persistPresets([
        for (final e in _presets)
          if (e.label != p.label) e
      ]);
      return;
    }
    final c = TextEditingController(text: p.label);
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF151B26),
        title: const Text('改个名字', style: TextStyle(fontSize: 15, color: _kInk)),
        content: TextField(
          controller: c,
          autofocus: true,
          style: const TextStyle(fontSize: 13.5, color: _kInk),
          decoration: _dec('比如「上班」「带娃」'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child:
                const Text('算了', style: TextStyle(fontSize: 13, color: _kSub)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(c.text.trim()),
            child:
                const Text('改', style: TextStyle(fontSize: 13, color: _kBlue)),
          ),
        ],
      ),
    );
    final label = (v ?? '').trim();
    c.dispose();
    if (label.isEmpty || !mounted) return;
    await _persistPresets([
      for (final e in _presets)
        e.label == p.label ? TimePreset(label, e.start, e.end) : e
    ]);
  }

  void _snack(String s) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(s, style: const TextStyle(fontSize: 12.5)),
        backgroundColor: const Color(0xFF1B2230),
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.fromLTRB(14, 0, 14, 18),
        duration: const Duration(seconds: 2),
      ));
  }

  Future<void> _save() async {
    if (_saving) return;
    final name = _name.text.trim();
    if (name.isEmpty) {
      _snack('先给它起个名字');
      return;
    }
    if (_steps.isEmpty) {
      _snack('至少写一步：打开 App、或者「深蹲 15 个」都行');
      return;
    }
    if (_end.text.trim().isEmpty) {
      _snack('写一句「做到哪算完」，这是它和刷手机的区别');
      return;
    }
    if (_reminderMode == 'once' &&
        _reminderTime <= DateTime.now().millisecondsSinceEpoch &&
        (_reminderTime == 0 || widget.routine?.reminderMode != 'once' ||
            widget.routine?.reminderTime != _reminderTime ||
            (_enabled && widget.routine?.enabled == false))) {
      _snack('请选择未来的一次性提醒时间');
      return;
    }
    setState(() => _saving = true);
    final def = RoutineDef(
      id: widget.routine?.id ?? 0,
      name: name,
      kind: _kind,
      icon: normalizeEventIcon(_icon),
      windowStart: _wins.first[0],
      windowEnd: _wins.first[1],
      windows: _wins.length > 1 ? _wins : const [],
      weekdays: (_days.toList()..sort()).join(','),
      endCondition: _end.text.trim(),
      minEnergy: _minEnergy,
      quotaPerDay: _quota,
      // V6.9：不再有「整件事就是打开一个 App」这种模式。打开 App 是
      // 步骤里的一步，老字段留空，读的人只有一个来源。
      mode: 'steps',
      openPackage: '',
      openUrl: '',
      activeVersion: widget.routine?.activeVersion ?? 1,
      material: _material ? 'culture' : '',
      domain: _domain,
      gain: widget.routine?.gain ?? 0,
      minutes: widget.routine?.minutes ?? 0,
      enabled: _enabled,
      quickSteps: _quickOn ? _quick : const [],
      planGoal: _planGoal,
      reminderMode: _reminderMode,
      reminderTime: _reminderTime,
    );
    try {
      final res = await RoutineDb.save(
        widget.db,
        def: def,
        steps: _steps,
        quickSteps: _quickOn ? _quick : const [],
      );
      final info = await EventReminders.syncAll(widget.db);
      if (!mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      String msg = _isNew ? '建好了 · v${res.version}' : '存好了 · v${res.version}';
      if (_reminderMode.isNotEmpty) {
        final bool failed = info != null && info['ok'] == false;
        final int count = (info?['count'] as num?)?.toInt() ?? -1;
        final int next = (info?['scheduled'] as num?)?.toInt() ?? 0;
        if (failed) {
          msg = '事件已保存，提醒没排上：${info['error'] ?? '未知原因'}';
        } else if (count == 0) {
          msg = '事件已保存，但系统没读到提醒（请重开 App 再试）';
        } else if (count > 0 && next <= 0) {
          msg = '事件已保存，但下次闹钟没排上';
        } else if (next > 0) {
          final at = DateTime.fromMillisecondsSinceEpoch(next);
          msg = '${_isNew ? '建好了' : '存好了'} · 下次闹钟 ${_hm(at.hour * 60 + at.minute)}';
        }
      }
      Navigator.of(context).pop(true);
      messenger.showSnackBar(SnackBar(
        content: Text(msg, style: const TextStyle(fontSize: 12.5)),
        backgroundColor: const Color(0xFF1B2230),
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.fromLTRB(14, 0, 14, 18),
        duration: const Duration(seconds: 2),
      ));
    } catch (_) {
      if (mounted) setState(() => _saving = false);
      _snack('没存上，再试一次');
    }
  }

  Future<void> _pickPlanGoal() async {
    final nodes = await loadPlanNodes(widget.db);
    if (!mounted) return;
    if (nodes.isEmpty) {
      _snack('先去「规划」页导入或新建一张导图，才能挂目标');
      return;
    }
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: _kCard,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (c) => _PlanGoalSheet(nodes: nodes, current: _planGoal),
    );
    if (picked == null) return;
    setState(() => _planGoal = picked == '__none__' ? '' : picked);
  }

  Future<void> _delete() async {
    final r = widget.routine;
    if (r == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: _kCard,
        title: const Text('删掉这件事件？', style: TextStyle(fontSize: 16)),
        content: Text('「${r.name}」和它的执行记录都会没。只想暂时不推的话，用上面的开关。',
            style: const TextStyle(fontSize: 12.5, color: _kSub)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('算了', style: TextStyle(color: _kSub))),
          TextButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('删掉', style: TextStyle(color: _kRed))),
        ],
      ),
    );
    if (ok != true) return;
    await RoutineDb.remove(widget.db, r.id);
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  Future<void> _pickTime(int i, bool start) async {
    final seg = _wins[i];
    final cur = start ? seg[0] : seg[1];
    final t = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: cur ~/ 60, minute: cur % 60),
      helpText: start ? '几点开始' : '几点结束',
      builder: (c, child) {
        // 系统时间选择器是浅色的，套一层深色主题，别在夜里闪一下白屏。
        return Theme(
          data: ThemeData.dark().copyWith(
            colorScheme: const ColorScheme.dark(
              primary: _kBlue,
              surface: _kCard,
              onSurface: _kInk,
            ),
            timePickerTheme: const TimePickerThemeData(backgroundColor: _kCard),
          ),
          child: child ?? const SizedBox(),
        );
      },
    );
    if (t == null) return;
    setState(() {
      final v = t.hour * 60 + t.minute;
      if (start) {
        _wins[i][0] = v;
      } else {
        _wins[i][1] = v;
      }
      _seg = i;
    });
  }

  // ---------- 步骤编辑 ----------

  Future<RoutineStep?> _stepDialog(
      {RoutineStep? init, String title = '这一步做什么'}) async {
    final text = TextEditingController(text: init?.text ?? '');
    final secs = TextEditingController(
        text: (init != null && init.secs > 0) ? '${init.secs}' : '');
    final counts = TextEditingController(
        text: (init != null && init.counts > 0) ? '${init.counts}' : '');
    var useMaterial = (init?.ref ?? '') == 'culture';
    // 去处：这一步在哪个模块的哪一块做。空＝就在这一页做完。
    var go = init?.go ?? '';
    var goLabel = init?.goLabel ?? '';
    final out = await showDialog<RoutineStep>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setLocal) => AlertDialog(
          backgroundColor: _kCard,
          title: Text(title, style: const TextStyle(fontSize: 15.5)),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                controller: text,
                autofocus: init == null,
                maxLines: null,
                style: const TextStyle(fontSize: 14, color: _kInk),
                decoration: _dec('比如：深蹲 15 个'),
              ),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(
                  child: TextField(
                    controller: secs,
                    keyboardType: TextInputType.number,
                    style: const TextStyle(fontSize: 13, color: _kInk),
                    decoration: _dec('计时提醒（秒）'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: counts,
                    keyboardType: TextInputType.number,
                    style: const TextStyle(fontSize: 13, color: _kInk),
                    decoration: _dec('个数'),
                  ),
                ),
              ]),
              const SizedBox(height: 4),
              const Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '填了秒数：到这一步点「开始计时」，到点持续震动并打开本 App 回到这一步；切到别的 App 或锁屏也会震（不会强制结束）。',
                  style: TextStyle(fontSize: 10, height: 1.4, color: _kSub),
                ),
              ),
              const SizedBox(height: 6),
              // 去处：只在这一小块里编辑。选了模块才出现「换 / 去掉」，
              // 没选就只是一句邀请——不把七八个下拉框一起摊在对话框里。
              Align(
                alignment: Alignment.centerLeft,
                child: go.isEmpty
                    ? TextButton.icon(
                        onPressed: () async {
                          final t = await pickModuleTarget(context, widget.db);
                          if (t == null) return;
                          setLocal(() {
                            go = t.nav.encode();
                            goLabel = t.label;
                          });
                        },
                        icon: const Icon(Icons.arrow_forward,
                            size: 15, color: _kBlue),
                        label: const Text('去某个模块做',
                            style: TextStyle(fontSize: 12, color: _kBlue)),
                      )
                    : Wrap(
                        spacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 9, vertical: 5),
                            decoration: BoxDecoration(
                              color: _kBlue.withOpacity(0.10),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              goLabel.isEmpty ? describeGo(go) : goLabel,
                              style: const TextStyle(
                                  fontSize: 11.5, color: _kBlue),
                            ),
                          ),
                          TextButton(
                            onPressed: () async {
                              final t =
                                  await pickModuleTarget(context, widget.db);
                              if (t == null) return;
                              setLocal(() {
                                go = t.nav.encode();
                                goLabel = t.label;
                              });
                            },
                            child: const Text('换',
                                style: TextStyle(fontSize: 11.5, color: _kSub)),
                          ),
                          IconButton(
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                                minWidth: 26, minHeight: 26),
                            onPressed: () => setLocal(() {
                              go = '';
                              goLabel = '';
                            }),
                            icon: const Icon(Icons.close,
                                size: 14, color: Colors.white24),
                            tooltip: '去掉去处',
                          ),
                        ],
                      ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: useMaterial,
                onChanged: (v) => setLocal(() => useMaterial = v),
                title: const Text('用素材库今天那条',
                    style: TextStyle(fontSize: 12.5, color: _kInk)),
              ),
            ]),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('取消', style: TextStyle(color: _kSub))),
            TextButton(
              onPressed: () {
                final t = text.text.trim();
                // 只选了去处、没写文字，就拿去处当这一步的名字——
                // 人心里那一步本来就是「去家庭找老婆」，不必再憋一句描述。
                if (t.isEmpty && go.isEmpty) {
                  Navigator.pop(c);
                  return;
                }
                Navigator.pop(
                  c,
                  RoutineStep(
                    t.isEmpty
                        ? (goLabel.isEmpty ? describeGo(go) : goLabel)
                        : t,
                    secs: int.tryParse(secs.text.trim()) ?? 0,
                    counts: int.tryParse(counts.text.trim()) ?? 0,
                    ref: useMaterial ? 'culture' : '',
                    go: go,
                    goLabel: goLabel,
                  ),
                );
              },
              child: const Text('定了', style: TextStyle(color: _kBlue)),
            ),
          ],
        ),
      ),
    );
    text.dispose();
    secs.dispose();
    counts.dispose();
    return out;
  }

  Future<void> _addStep(bool quick) async {
    final list = quick ? _quick : _steps;
    final max = quick ? 3 : 7;
    if (list.length >= max) {
      _snack('最多 $max 步，再多就没人做了');
      return;
    }
    // 两步问清：是自己写一句话，还是去别的模块里做。
    // 直接弹输入框的话，人根本想不到「这一步可以去家庭」。
    final how = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: _kCard,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, 6),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text('加一步',
                  style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: _kInk)),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.edit_outlined, size: 19, color: _kSub),
            title: const Text('自己写一句',
                style: TextStyle(fontSize: 13.5, color: _kInk)),
            subtitle: const Text('深蹲 15 个、读两页',
                style: TextStyle(fontSize: 11, color: _kSub)),
            onTap: () => Navigator.pop(c, 'text'),
          ),
          ListTile(
            leading: const Icon(Icons.arrow_forward, size: 19, color: _kBlue),
            title: const Text('去某个模块做',
                style: TextStyle(fontSize: 13.5, color: _kInk)),
            subtitle: const Text('家庭里找个人、今日的焦点、医疗的急救',
                style: TextStyle(fontSize: 11, color: _kSub)),
            onTap: () => Navigator.pop(c, 'go'),
          ),
          // V6.9：以前「直接打开 App」是整件事件的一种模式，现在它就是一步。
          // 一个事件可以先打开游戏、再回来记一句，不用二选一。
          ListTile(
            leading: const Icon(Icons.phone_iphone, size: 19, color: _kAmber),
            title: const Text('打开一个 App',
                style: TextStyle(fontSize: 13.5, color: _kInk)),
            subtitle: const Text('点开就走，玩够 / 用完回来点一下就算完成',
                style: TextStyle(fontSize: 11, color: _kSub)),
            onTap: () => Navigator.pop(c, 'app'),
          ),
          const SizedBox(height: 8),
        ]),
      ),
    );
    if (how == null) return;

    if (how == 'app') {
      final made = await _appStepDialog();
      if (made == null || !mounted) return;
      setState(() => list.add(made));
      return;
    }

    RoutineStep? init;
    if (how == 'go') {
      final t = await pickModuleTarget(context, widget.db);
      if (t == null) return;
      init = RoutineStep('', go: t.nav.encode(), goLabel: t.label);
    }
    final s = await _stepDialog(init: init);
    if (s == null) return;
    setState(() => list.add(s));
  }

  Future<void> _editStepAt(bool quick, int i) async {
    final list = quick ? _quick : _steps;
    final cur = list[i];
    final s = cur.opensApp
        ? await _appStepDialog(init: cur)
        : await _stepDialog(init: cur);
    if (s == null) return;
    setState(() => list[i] = s);
  }

  /// 「打开某个 App」这一步。
  ///
  /// 不给它文字 / 时长 / 去处三个输入框：这一步只有两件事要定——打开谁、
  /// 打不开时退到哪。多问一个「这一步叫什么」，人就得多想一次。
  Future<RoutineStep?> _appStepDialog({RoutineStep? init}) async {
    var pkg = init?.appPackage ?? '';
    var name = init?.opensApp == true ? init!.appName : '';
    final url = TextEditingController(text: init?.url ?? '');
    final secs = TextEditingController(
        text: (init != null && init.secs > 0) ? '${init.secs}' : '');
    final out = await showDialog<RoutineStep>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setLocal) {
          final chosen = pkg.trim().isNotEmpty;
          return AlertDialog(
            backgroundColor: _kCard,
            title: Text(init == null ? '打开哪个 App' : '改这一步',
                style: const TextStyle(fontSize: 15.5)),
            content: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                InkWell(
                  onTap: () async {
                    final picked = await Navigator.of(context)
                        .push<InstalledApp>(MaterialPageRoute(
                            builder: (_) =>
                                AppPickerPage(currentPackage: pkg.trim())));
                    if (picked == null) return;
                    setLocal(() {
                      pkg = picked.package;
                      name = picked.name == picked.package ? '' : picked.name;
                    });
                  },
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 13),
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.03),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                          color: chosen ? _kAmber.withOpacity(0.35) : _kLine),
                    ),
                    child: Row(children: [
                      Icon(
                          chosen
                              ? Icons.check_circle_outline
                              : Icons.apps_outlined,
                          size: 17,
                          color: chosen ? _kAmber : _kSub),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              chosen
                                  ? (name.isEmpty ? pkg : name)
                                  : '点这里挑一个',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 13.5,
                                  color: chosen ? _kInk : _kSub),
                            ),
                            if (chosen && name.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(pkg.trim(),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                        fontSize: 10, color: Colors.white24)),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(chosen ? '换一个 ›' : '选择 ›',
                          style:
                              const TextStyle(fontSize: 11.5, color: _kBlue)),
                    ]),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: url,
                  style: const TextStyle(fontSize: 12.5, color: _kInk),
                  decoration: _dec('打不开 App 时退到的网页（可选）'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: secs,
                  keyboardType: TextInputType.number,
                  style: const TextStyle(fontSize: 12.5, color: _kInk),
                  decoration: _dec('计时提醒（秒，可选）'),
                ),
                const SizedBox(height: 4),
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '比如「玩 20 分钟」填 1200：到点持续震动并打开本 App 回到这一步，人在别的 App 或锁屏也能感觉到（不会强制退出 App）。',
                    style: TextStyle(fontSize: 10, height: 1.4, color: _kSub),
                  ),
                ),
                const SizedBox(height: 8),
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '装了就打开 App，没装就开网页。从那边回来，点「这一步做完了」。',
                    style: TextStyle(
                        fontSize: 10.5, height: 1.6, color: Colors.white30),
                  ),
                ),
              ]),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(c),
                  child: const Text('取消', style: TextStyle(color: _kSub))),
              TextButton(
                onPressed: () {
                  if (pkg.trim().isEmpty) {
                    Navigator.pop(c);
                    return;
                  }
                  Navigator.pop(
                      c,
                      RoutineStep.openApp(pkg,
                          name: name,
                          url: url.text.trim(),
                          secs: int.tryParse(secs.text.trim()) ?? 0));
                },
                child: const Text('定了', style: TextStyle(color: _kBlue)),
              ),
            ],
          );
        },
      ),
    );
    url.dispose();
    secs.dispose();
    return out;
  }

  void _moveStep(bool quick, int i, int d) {
    final list = quick ? _quick : _steps;
    final j = i + d;
    if (j < 0 || j >= list.length) return;
    setState(() {
      final s = list.removeAt(i);
      list.insert(j, s);
    });
  }

  Widget _stepsBlock({required bool quick}) {
    final list = quick ? _quick : _steps;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < list.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Material(
              color: Colors.white.withOpacity(0.03),
              borderRadius: BorderRadius.circular(10),
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => _editStepAt(quick, i),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
                  child: Row(children: [
                    Text('${i + 1}',
                        style: const TextStyle(fontSize: 11, color: _kSub)),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(children: [
                            if (list[i].opensApp) ...[
                              const Text('📱 ',
                                  style: TextStyle(fontSize: 11.5)),
                            ],
                            Expanded(
                              child: Text(list[i].text,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontSize: 13,
                                      height: 1.4,
                                      color: _kInk)),
                            ),
                          ]),
                          if (list[i].detail.isNotEmpty ||
                              list[i].ref == 'culture' ||
                              list[i].hasGo) ...[
                            const SizedBox(height: 2),
                            Text(
                              [
                                if (list[i].opensApp)
                                  '打开 App${list[i].url.trim().isEmpty ? '' : ' · 有退路网页'}'
                                else if (list[i].hasGo)
                                  '去 ${list[i].goLabel.isNotEmpty ? list[i].goLabel : describeGo(list[i].go)}',
                                if (list[i].detail.isNotEmpty) list[i].detail,
                                if (list[i].ref == 'culture') '用素材库',
                              ].join(' · '),
                              style:
                                  const TextStyle(fontSize: 10, color: _kBlue),
                            ),
                          ],
                        ],
                      ),
                    ),
                    IconButton(
                      onPressed: i == 0 ? null : () => _moveStep(quick, i, -1),
                      icon: const Icon(Icons.keyboard_arrow_up, size: 17),
                      color: _kSub,
                      visualDensity: VisualDensity.compact,
                    ),
                    IconButton(
                      onPressed: () => setState(() => list.removeAt(i)),
                      icon: const Icon(Icons.close, size: 15),
                      color: Colors.white24,
                      visualDensity: VisualDensity.compact,
                    ),
                  ]),
                ),
              ),
            ),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => _addStep(quick),
            icon: const Icon(Icons.add, size: 16, color: _kBlue),
            label: Text(quick ? '加一步（最多 3 步）' : '加一步（最多 7 步）',
                style: const TextStyle(fontSize: 12, color: _kBlue)),
          ),
        ),
      ],
    );
  }

  // ---------- 小控件 ----------

  InputDecoration _dec(String hint) => InputDecoration(
        hintText: hint,
        hintStyle: const TextStyle(fontSize: 12.5, color: Colors.white24),
        filled: true,
        fillColor: Colors.white.withOpacity(0.04),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide.none,
        ),
      );

  Widget _label(String s) => Padding(
        padding: const EdgeInsets.only(bottom: 8, top: 2),
        child: Text(s,
            style: const TextStyle(
                fontSize: 11.5, fontWeight: FontWeight.w600, color: _kSub)),
      );

  /// 模板比普通 chip 多一行时间：名字在上、时段在下，一行能排开四五个。
  Widget _presetChip(TimePreset p, bool on) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
      decoration: BoxDecoration(
        color: on ? _kBlue.withOpacity(0.14) : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        border:
            Border.all(color: on ? _kBlue.withOpacity(0.5) : Colors.white12),
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(p.label,
            style: TextStyle(
                fontSize: 12,
                color: on ? _kInk : _kSub,
                fontWeight: on ? FontWeight.w600 : FontWeight.w400)),
        const SizedBox(height: 1),
        Text('${_hm(p.start)}–${_hm(p.end)}',
            style: TextStyle(fontSize: 9, color: on ? _kBlue : Colors.white30)),
      ]),
    );
  }

  Widget _chip(String label, bool on, VoidCallback onTap,
      {Color accent = _kBlue}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: on ? accent.withOpacity(0.14) : Colors.transparent,
          borderRadius: BorderRadius.circular(20),
          border:
              Border.all(color: on ? accent.withOpacity(0.5) : Colors.white12),
        ),
        child: Text(label,
            style: TextStyle(
                fontSize: 12,
                color: on ? _kInk : _kSub,
                fontWeight: on ? FontWeight.w600 : FontWeight.w400)),
      ),
    );
  }

  /// 图标：当前预览 + 12 枚插画图标，两行挑完；自己填 emoji 收在右边。
  Widget _iconPicker() {
    final cur = _icon.trim().isEmpty ? kDefaultEventIcon : _icon.trim();
    final def = eventIconDef(cur);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [
          Container(
            width: 46,
            height: 46,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: def == null ? _kBlue.withOpacity(0.10) : null,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: _kBlue.withOpacity(0.35)),
            ),
            child: EventIcon(cur, size: 40, fallbackFontSize: 18),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(def?.label ?? '自定义图标',
                    style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: _kInk)),
                const SizedBox(height: 2),
                Text(def != null ? '点下面换一个；新事件会按名字自己挑' : '正在用自己填的图标',
                    style: const TextStyle(fontSize: 10, color: _kSub)),
              ],
            ),
          ),
          TextButton(
            onPressed: () => setState(() {
              _customIcon = !_customIcon;
              _iconCtrl.text = _icon;
            }),
            child: Text(_customIcon ? '收起' : '自己填',
                style: const TextStyle(fontSize: 11.5, color: _kBlue)),
          ),
        ]),
        if (_customIcon) ...[
          const SizedBox(height: 6),
          TextField(
            controller: _iconCtrl,
            maxLines: 1,
            style: const TextStyle(fontSize: 13, color: _kInk),
            inputFormatters: [
              LengthLimitingTextInputFormatter(kEventIconMaxLength),
            ],
            decoration: _dec('填一个 emoji、一个字或短词都行'),
            onChanged: (v) => setState(() {
              _icon = v.trim();
              _iconTouched = true;
            }),
          ),
        ],
        const SizedBox(height: 12),
        LayoutBuilder(builder: (ctx, cs) {
          final w = ((cs.maxWidth - 5 * 8) / 6).clamp(40.0, 56.0);
          return Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final d in kEventIcons)
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setState(() {
                    _icon = d.token;
                    _iconTouched = true;
                    _iconCtrl.text = d.token;
                  }),
                  child: SizedBox(
                    width: w,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(2),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: cur == d.token
                                  ? _kBlue
                                  : Colors.transparent,
                              width: 1.5,
                            ),
                          ),
                          child: EventIcon(d.token, size: 36),
                        ),
                        const SizedBox(height: 3),
                        Text(d.label,
                            style: TextStyle(
                                fontSize: 9.5,
                                color: cur == d.token ? _kBlue : _kSub,
                                fontWeight: cur == d.token
                                    ? FontWeight.w600
                                    : FontWeight.w400)),
                      ],
                    ),
                  ),
                ),
            ],
          );
        }),
      ],
    );
  }

  Widget _section(String title, List<Widget> children) => Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
        decoration: BoxDecoration(
          color: _kCard,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title,
                style: const TextStyle(
                    fontSize: 11,
                    letterSpacing: 0.6,
                    fontWeight: FontWeight.w700,
                    color: _kAmber)),
            const SizedBox(height: 12),
            ...children,
            const SizedBox(height: 6),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final canDelete = widget.routine != null;
    return Scaffold(
      backgroundColor: _kBg,
      appBar: AppBar(
        backgroundColor: _kBg,
        elevation: 0,
        title: Text(_isNew ? '新建事件' : '编辑事件',
            style: const TextStyle(fontSize: 15.5)),
        actions: [
          TextButton(
            onPressed: _saving ? null : _save,
            child: Text(_saving ? '存…' : '保存',
                style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: _kGreen)),
          ),
          const SizedBox(width: 6),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(14, 6, 14, 30),
        children: [
          _section('它是什么', [
            TextField(
              controller: _name,
              style: const TextStyle(fontSize: 15, color: _kInk),
              decoration: _dec('比如：晚上·运动'),
              onChanged: (v) {
                // 新事件：还没自己挑图标时，按名字自动挑一个贴的。
                if (!_isNew || _iconTouched) return;
                final g = suggestEventIcon(v);
                if (g != null && g != _icon) setState(() => _icon = g);
              },
            ),
            const SizedBox(height: 14),
            // 来源：决定这件事件归谁管。文化页只列文化类，医疗页只列治疗类，
            // 「现在」页不看这个字段——它谁都调。
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final d in kEventDomains)
                  _chip('${d.icon} ${d.name}', _domain == d.key,
                      () => setState(() => _domain = d.key)),
              ],
            ),
            const SizedBox(height: 6),
            Text(domainOf(_domain).hint,
                style: const TextStyle(
                    fontSize: 10.5, height: 1.6, color: Colors.white30)),
            const SizedBox(height: 12),
            _iconPicker(),
            const SizedBox(height: 12),
            Row(children: [
              _chip('耗电', _kind == 'drain',
                  () => setState(() => _kind = 'drain')),
              const SizedBox(width: 6),
              _chip('回电', _kind == 'charge',
                  () => setState(() => _kind = 'charge'),
                  accent: _kAmber),
              const SizedBox(width: 6),
              _chip('中性', _kind == 'neutral',
                  () => setState(() => _kind = 'neutral'),
                  accent: _kSub),
            ]),
            const SizedBox(height: 4),
            const Text('耗电＝要费脑子的事，累的时候不推；回电＝刷手机、散步这种，越累越推。',
                style: TextStyle(
                    fontSize: 10.5, height: 1.6, color: Colors.white30)),
            const SizedBox(height: 10),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: _enabled,
              activeColor: _kGreen,
              activeTrackColor: _kGreen.withOpacity(0.4),
              onChanged: (v) => setState(() => _enabled = v),
              title: const Text('启用事件',
                  style: TextStyle(fontSize: 13, color: _kInk)),
              subtitle: const Text('停用后暂停推荐和系统提醒',
                  style: TextStyle(fontSize: 10.5, color: _kSub)),
            ),
          ]),
          _reminderSection(),
          _section('什么时候', [
            for (var i = 0; i < _wins.length; i++) ...[
              Row(children: [
                GestureDetector(
                  onTap: () => setState(() => _seg = i),
                  child: Container(
                    width: 44,
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    decoration: BoxDecoration(
                      color: _seg == i
                          ? _kBlue.withOpacity(0.10)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      _wins.length == 1 ? '时段' : '第 ${i + 1} 段',
                      style: TextStyle(
                          fontSize: 10.5, color: _seg == i ? _kBlue : _kSub),
                    ),
                  ),
                ),
                Expanded(
                  child: _timeBox('开始', _wins[i][0], () => _pickTime(i, true)),
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6),
                  child: Text('–', style: TextStyle(color: _kSub)),
                ),
                Expanded(
                  child: _timeBox('结束', _wins[i][1], () => _pickTime(i, false)),
                ),
                if (_wins.length > 1)
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.close, size: 16, color: _kSub),
                    tooltip: '去掉这一段',
                    onPressed: () => setState(() {
                      _wins.removeAt(i);
                      if (_seg >= _wins.length) _seg = _wins.length - 1;
                    }),
                  ),
              ]),
              if (_wins[i][0] > _wins[i][1])
                const Padding(
                  padding: EdgeInsets.only(top: 4, bottom: 2),
                  child: Text('结束早于开始＝跨零点（睡前那一档就该这样）',
                      style: TextStyle(fontSize: 10.5, color: _kAmber)),
                ),
              const SizedBox(height: 6),
            ],
            Align(
              alignment: Alignment.centerLeft,
              child: _chip('＋ 再加一段', false, () {
                setState(() {
                  // 新段默认接在上一段之后两小时，省得每次都从 19:00 拖。
                  final last = _wins.isEmpty ? 12 * 60 : _wins.last[1];
                  final st = (last + 30) % (24 * 60);
                  _wins.add([st, (st + 60) % (24 * 60)]);
                  _seg = _wins.length - 1;
                });
              }),
            ),
            const SizedBox(height: 10),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final p in _presets)
                GestureDetector(
                  onLongPress: () => _presetMenu(p),
                  onTap: () => setState(() {
                    _wins[_seg.clamp(0, _wins.length - 1)] = [p.start, p.end];
                  }),
                  child: _presetChip(p, _cur[0] == p.start && _cur[1] == p.end),
                ),
              _chip('＋ 存这一档', false, _savePreset),
            ]),
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('点一下套用到第 ${_seg + 1} 段；长按能改名、用现在的时间覆盖或删掉。',
                  style:
                      const TextStyle(fontSize: 10.5, color: Colors.white30)),
            ),
            const SizedBox(height: 14),
            _label('哪几天'),
            Wrap(spacing: 6, runSpacing: 6, children: [
              _chip('每天', _days.isEmpty, () => setState(_days.clear)),
              for (var d = 1; d <= 7; d++)
                _chip(
                  const ['一', '二', '三', '四', '五', '六', '日'][d - 1],
                  _days.contains(d),
                  () => setState(() {
                    if (_days.contains(d)) {
                      _days.remove(d);
                    } else {
                      _days.add(d);
                    }
                  }),
                ),
            ]),
          ]),
          _section('做到哪算完', [
            TextField(
              controller: _end,
              style: const TextStyle(fontSize: 13.5, color: _kInk),
              decoration: _dec('比如：玩完 1 局就停 / 做完 3 轮'),
            ),
            const SizedBox(height: 14),
            Row(children: [
              const Expanded(
                child: Text('每天最多几次',
                    style: TextStyle(fontSize: 13, color: _kInk)),
              ),
              _stepBtn(Icons.remove, () {
                if (_quota > 1) setState(() => _quota--);
              }),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text('$_quota',
                    style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: _kInk)),
              ),
              _stepBtn(Icons.add, () {
                if (_quota < 6) setState(() => _quota++);
              }),
            ]),
            const SizedBox(height: 10),
            _label('至少要剩多少电才推它'),
            Row(children: [
              _chip(
                  '累也行', _minEnergy == 0, () => setState(() => _minEnergy = 0)),
              const SizedBox(width: 6),
              _chip(
                  '一般以上', _minEnergy == 1, () => setState(() => _minEnergy = 1),
                  accent: _kAmber),
              const SizedBox(width: 6),
              _chip(
                  '得清醒', _minEnergy == 2, () => setState(() => _minEnergy = 2),
                  accent: _kGreen),
            ]),
            const SizedBox(height: 12),
            _label('归属哪个目标（事件为规划里的哪条出力）'),
            GestureDetector(
              onTap: _pickPlanGoal,
              child: Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: const Color(0xFF1B2230),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: _kLine),
                ),
                child: Row(children: [
                  Icon(
                    _planGoal.isEmpty
                        ? Icons.flag_outlined
                        : Icons.flag,
                    size: 17,
                    color: _planGoal.isEmpty ? _kSub : _kAmber,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _planGoal.isEmpty ? '未挂目标（复盘里算「规划外」）' : _planGoal,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: _planGoal.isEmpty ? _kSub : _kInk,
                      ),
                    ),
                  ),
                  const Icon(Icons.chevron_right, size: 18, color: _kSub),
                ]),
              ),
            ),
            const SizedBox(height: 6),
          ]),
          _section('怎么执行', [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: _material,
              activeColor: _kGreen,
              activeTrackColor: _kGreen.withOpacity(0.4),
              onChanged: (v) => setState(() => _material = v),
              title: const Text('用素材库今天那条',
                  style: TextStyle(fontSize: 13, color: _kInk)),
              subtitle: const Text('比如「早上·学习」，第一步会带出今天该看的那条',
                  style: TextStyle(fontSize: 10.5, color: _kSub)),
            ),
            const SizedBox(height: 6),
            _label('步骤'),
            _stepsBlock(quick: false),
            const Divider(height: 22, color: _kLine),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: _quickOn,
              activeColor: _kGreen,
              activeTrackColor: _kGreen.withOpacity(0.4),
              onChanged: (v) => setState(() => _quickOn = v),
              title: const Text('准备一个 2 分钟版',
                  style: TextStyle(fontSize: 13, color: _kInk)),
              subtitle: const Text('累到做不完时，用缩水版顶一下，别整天归零',
                  style: TextStyle(fontSize: 10.5, color: _kSub)),
            ),
            if (_quickOn) ...[
              const SizedBox(height: 4),
              _stepsBlock(quick: true),
            ],
          ]),
          if (!_isNew) _toolsSection(),
          if (canDelete) _historySection(),
          if (canDelete)
            TextButton(
              onPressed: _delete,
              child: const Text('删掉这件事件',
                  style: TextStyle(fontSize: 12.5, color: _kRed)),
            ),
        ],
      ),
    );
  }

  Widget _timeBox(String label, int minutes, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.04),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: const TextStyle(fontSize: 9.5, color: _kSub)),
          const SizedBox(height: 3),
          Text(_hm(minutes),
              style: const TextStyle(
                  fontSize: 17, fontWeight: FontWeight.w600, color: _kInk)),
        ]),
      ),
    );
  }

  Widget _stepBtn(IconData icon, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 30,
        height: 30,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          border: Border.all(color: Colors.white12),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Icon(icon, size: 15, color: _kSub),
      ),
    );
  }

  Widget _toolsSection() {
    return _section('工具库', [
      InkWell(
        onTap: _openTools,
        borderRadius: BorderRadius.circular(9),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(children: [
            const Text('🧰', style: TextStyle(fontSize: 16)),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('地图、攻略、今天要刷的',
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: _kInk)),
                    const SizedBox(height: 3),
                    const Text('主程序还是上面那个 App，这些是围着它转的',
                        style: TextStyle(fontSize: 10.5, color: _kSub)),
                  ]),
            ),
            const Text('管理 ›', style: TextStyle(fontSize: 11.5, color: _kBlue)),
          ]),
        ),
      ),
    ]);
  }

  Widget _historySection() {
    if (_history.isEmpty) return const SizedBox.shrink();
    return _section('版本记录', [
      for (final v in _history.take(6))
        InkWell(
          onTap: () => _showVersion(v),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 7),
            child: Row(children: [
              Text('v${v.version}',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: v.version == widget.routine?.activeVersion
                          ? _kGreen
                          : _kSub)),
              const SizedBox(width: 10),
              Expanded(
                child: Text('${_dateOf(v.createdAt)}  ${v.note}'.trim(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11, color: _kSub)),
              ),
              Text('${v.steps.length} 步',
                  style: const TextStyle(fontSize: 10, color: Colors.white24)),
            ]),
          ),
        ),
      const Padding(
        padding: EdgeInsets.only(top: 6),
        child: Text('改步骤才会升版本；改时间/配额不算。',
            style: TextStyle(fontSize: 10, color: Colors.white24)),
      ),
    ]);
  }

  void _showVersion(RoutineVersion v) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _kCard,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (c) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('v${v.version} · ${v.note}',
                  style: const TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w600, color: _kInk)),
              const SizedBox(height: 12),
              for (var i = 0; i < v.steps.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text('${i + 1}. ${v.steps[i].text}',
                      style: const TextStyle(
                          fontSize: 12.5, height: 1.4, color: _kInk)),
                ),
              if (v.steps.isEmpty)
                const Text('这一版没有步骤（直接打开 App 那种）',
                    style: TextStyle(fontSize: 12, color: _kSub)),
            ],
          ),
        ),
      ),
    );
  }
}

/// 规划目标选择器：把规划树按层级缩进摊成一张列表。
class _PlanGoalSheet extends StatelessWidget {
  final List<PlanNode> nodes;
  final String current;
  const _PlanGoalSheet({required this.nodes, required this.current});

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.7,
        ),
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('挂到哪个目标',
                style: TextStyle(
                    fontSize: 15, fontWeight: FontWeight.w600, color: _kInk)),
            const SizedBox(height: 4),
            const Text('选一个节点，事件就算为它出力；没选就是「规划外」。',
                style: TextStyle(fontSize: 11, color: _kSub)),
            const SizedBox(height: 8),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  _goalTile(context, '', '不挂目标（规划外）',
                      depth: -1, selected: current.isEmpty),
                  const Divider(height: 16, color: _kLine),
                  for (final n in nodes)
                    _goalTile(context, n.key, n.text,
                        depth: n.path.length - 1,
                        selected: n.key == current),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _goalTile(BuildContext context, String key, String text,
      {required int depth, required bool selected}) {
    return InkWell(
      onTap: () => Navigator.pop(context, key.isEmpty ? '__none__' : key),
      child: Padding(
        padding: EdgeInsets.only(left: (depth.clamp(0, 6)) * 14.0, top: 6, bottom: 6),
        child: Row(children: [
          Icon(
            selected ? Icons.radio_button_checked : Icons.radio_button_off,
            size: 16,
            color: selected ? _kAmber : _kSub,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 13,
                color: selected ? _kAmber : _kInk,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ),
        ]),
      ),
    );
  }
}
