// 文化模块的新首页：节目单。
//
// 一屏只有一条——这是「消除选择」的全部实现。选不出来的时候不是给更多选项，
// 是把选项删到只剩一个。
//
// 长按卡片可以换一条（会计数），因为「换」这个动作本身就是推荐准不准的成绩单。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sqflite/sqflite.dart';

import 'active_routine.dart';
import 'app_update.dart';
import 'battery.dart';
import 'event_domain.dart';
import 'event_icons.dart';
import 'event_reminders.dart';
import 'module_pick.dart';
import 'nav_intent.dart';
import 'overlay_bubble.dart';
import 'player_target.dart';
import 'routine.dart';
import 'routine_edit.dart';
import 'routine_tool.dart';
import 'routine_tools.dart';
import 'reflect_page.dart';

const Color _kBg = Color(0xFF0B0F17);
const Color _kInk = Color(0xFFF8FAFC);
const Color _kSub = Color(0xFF94A3B8);
const Color _kCard = Color(0xFF151B26);
const Color _kLine = Color(0xFF243044);
const Color _kAmber = Color(0xFFFBBF24);
const Color _kBlue = Color(0xFF7DD3FC);

String _todayKey([DateTime? at]) {
  final n = at ?? DateTime.now();
  return '${n.year}-${n.month.toString().padLeft(2, '0')}-${n.day.toString().padLeft(2, '0')}';
}

/// 「学习」事件今天要用的那条素材：没看完的、收藏的、没怎么打开过的优先。
Future<Map<String, dynamic>?> _pickMaterial(Database db) async {
  try {
    final rows = await db.rawQuery('''
      SELECT i.* FROM culture_items i
      JOIN culture_libraries l ON l.id = i.lib_id
      WHERE COALESCE(i.state, 0) <> 2 AND COALESCE(l.hidden, 0) = 0
      ORDER BY COALESCE(i.fav, 0) DESC, COALESCE(i.open_count, 0) ASC, i.id DESC
      LIMIT 1
    ''');
    if (rows.isEmpty) return null;
    return Map<String, dynamic>.from(rows.first);
  } catch (_) {
    return null;
  }
}

/// 通知和事件列表共用正式执行页。
Future<void> openScheduledEvent(BuildContext context, Database db, int id,
    {bool fromNotification = false}) async {
  final routines = await RoutineDb.load(db);
  final matches = routines.where((r) => r.id == id && r.enabled);
  if (matches.isEmpty) {
    // 事件已删/停用：别让震动一直响着。
    unawaited(EventReminders.stopRing());
    return;
  }
  if (!context.mounted) return;
  final routine = matches.first;
  final version = (await RoutineDb.loadVersions(db, [routine]))[id];
  if (version == null || !context.mounted) return;

  if (fromNotification) {
    // 通知被点开就算一次真实曝光；30 分钟内重复打开只记一次。
    await RoutineDb.recordShown(db, id, now: DateTime.now());
  }
  final start = await showDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text(routine.name),
      content: Text(routine.endCondition),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('先不开始')),
        FilledButton(
          onPressed: () => Navigator.pop(dialog, true),
          child: const Text('开始执行'),
        ),
      ],
    ),
  );
  // 弹窗有结果（开始 / 先不开始 / 点外面关掉）就收掉正在响的闹铃。
  unawaited(EventReminders.stopRing());
  if (start != true || !context.mounted) return;
  final allowed = await guardUnfinishedBeforeStart(context, db, routine);
  if (!allowed || !context.mounted) return;
  final tier = await RoutineDb.energy(db, DateTime.now());
  final material = routine.material == 'culture' ? await _pickMaterial(db) : null;
  if (!context.mounted) return;
  final source = fromNotification ? 'reminder' : 'choose';
  final done = await Navigator.of(context, rootNavigator: true).push<bool>(
    MaterialPageRoute(
      builder: (_) => RoutineRunPage(
        db: db, routine: routine, version: version, material: material,
        tier: tier, source: source,
      ),
    ),
  );
  if (done == true) {
    await RoutineDb.recordFeedback(db, id, kFbDone, energy: tier,
        now: DateTime.now(), via: source);
    await RoutineDb.recordMedicalDone(db, routine, battery: tier);
  }
}

/// 恢复同一条 run（暂停继续 / 系统闹钟按 runId 找回）。
///
/// 只用原 run 的日期、原 version 的步骤、原 quick / 进度 / 日志 / 计时；
/// 原版本找不到、跨天、或事件已删 → 这条 run 过期成 unset，不新建。
/// 返回执行页的结果（true = 完成）。
Future<bool?> openResumeRun(
  BuildContext context,
  Database db,
  RoutineRun run, {
  Map<String, dynamic>? material,
  bool rootNavigator = false,
}) async {
  if (!run.isUnfinished || run.date != _todayKey()) {
    await RoutineDb.expireRun(db, run.id);
    return false;
  }
  final defs = await RoutineDb.load(db);
  RoutineDef? routine;
  for (final d in defs) {
    if (d.id == run.routineId) routine = d;
  }
  if (routine == null) {
    await RoutineDb.expireRun(db, run.id);
    return false;
  }
  final version = await RoutineDb.loadVersion(db, run.routineId, run.version);
  if (version == null) {
    // 原版本找不到了：过期成未结算，不拿新版步骤硬续。
    await RoutineDb.expireRun(db, run.id);
    return false;
  }
  final tier = run.startTier >= 0
      ? run.startTier
      : await RoutineDb.energy(db, DateTime.now());
  final mat = material ??
      (routine.material == 'culture' ? await _pickMaterial(db) : null);
  if (!context.mounted) return null;
  final nav = rootNavigator
      ? Navigator.of(context, rootNavigator: true)
      : Navigator.of(context);
  return nav.push<bool>(MaterialPageRoute(
    builder: (_) => RoutineRunPage(
      db: db,
      routine: routine!,
      version: version,
      material: mat,
      quick: run.quick,
      source: run.source,
      tier: tier,
      resumeRun: run,
    ),
  ));
}

/// 有未结束 run 时，任何入口开始别的事件前先处理当前那一条。
/// 返回 true = 可以开始新的；false = 用户选择继续/取消。
Future<bool> guardUnfinishedBeforeStart(
  BuildContext context,
  Database db,
  RoutineDef target,
) async {
  await RoutineDb.expireUnfinishedRuns(db);
  final run = await RoutineDb.unfinishedRun(db);
  if (run == null) return true;
  final defs = await RoutineDb.load(db);
  RoutineDef? cur;
  for (final d in defs) {
    if (d.id == run.routineId) cur = d;
  }
  if (cur == null) {
    await RoutineDb.expireRun(db, run.id);
    return true;
  }
  var total = run.totalSteps;
  if (total <= 0) {
    if (run.quick) {
      total = cur.quickSteps.length;
    } else {
      total =
          (await RoutineDb.loadVersion(db, run.routineId, run.version))
                  ?.steps
                  .length ??
              0;
    }
  }
  final curNo = total > 0
      ? (run.curStep >= total ? total : run.curStep + 1)
      : 0;
  if (!context.mounted) return false;
  final act = await showDialog<String>(
    context: context,
    builder: (d) => AlertDialog(
      title: const Text('还有一件事没做完'),
      content: Text(
          '「${cur!.name}」${total > 0 ? ' · 第 $curNo/$total 步' : ''} 还没结束。\n'
          '先继续或结束它，才能开始「${target.name}」。'),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(d, 'cancel'),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(d, 'end'),
          child: const Text('结束当前'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(d, 'resume'),
          child: const Text('继续那件'),
        ),
      ],
    ),
  );
  if (act == 'resume') {
    await openResumeRun(context, db, run);
    return false;
  }
  if (act == 'end') {
    await RoutineDb.finishRun(
      db,
      run.id,
      doneSteps: run.doneSteps,
      totalSteps: total,
      completed: false,
      abortedAt: total > 0 ? curNo : 0,
      feel: 2,
      abortReason: '开始新事件前结束',
      stepLog: run.stepLogRaw,
      endState: kEndAborted,
      curStep: run.curStep,
    );
    unawaited(EventReminders.cancelStepTimer());
    return true;
  }
  return false;
}

/// 步骤计时到点，原生侧把 App 直接拉到前台后落到这里。
///
/// 有 runId 时必须恢复**同一条** run（不新建）；没有 runId 的旧闹钟也只找今天
/// 同事件未结束的 run 恢复，找不到就不动。
Future<void> openStepTimerTarget(BuildContext context, Database db, int routineId,
    {int stepIndex = 0, bool quick = false, int runId = 0}) async {
  if (RoutineRunPage.isActive(routineId)) {
    // 可能正赶上「离开 30 分钟自动回首页」的退场动画；等页面真销毁了再判断。
    await Future<void>.delayed(const Duration(milliseconds: 500));
    if (RoutineRunPage.isActive(routineId) || !context.mounted) return;
  }
  RoutineRun? run;
  if (runId > 0) {
    run = await RoutineDb.loadRun(db, runId);
    if (run == null) return;
  } else {
    final un = await RoutineDb.unfinishedRun(db);
    if (un != null && un.routineId == routineId) run = un;
  }
  if (run == null) return;
  if (run.date != _todayKey()) {
    await RoutineDb.expireRun(db, run.id);
    return;
  }
  final done = await openResumeRun(context, db, run, rootNavigator: true);
  if (done == true) {
    final routines = await RoutineDb.load(db);
    RoutineDef? routine;
    for (final r in routines) {
      if (r.id == run.routineId) routine = r;
    }
    final tier = await RoutineDb.energy(db, DateTime.now());
    await RoutineDb.recordFeedback(db, run.routineId, kFbDone,
        energy: tier, now: DateTime.now(), via: 'timer');
    if (routine != null) {
      await RoutineDb.recordMedicalDone(db, routine, battery: tier);
    }
  }
}

class RoutineHomePage extends StatefulWidget {
  final Database db;
  final VoidCallback? onOpenShelf; // 素材库
  final VoidCallback? onManage; // 事件列表

  /// 打开模块抽屉。底部栏去掉之后，这是首页右上角那个 ≡。
  final VoidCallback? onOpenMenu;

  /// 「现在」。测试注入固定时刻，否则快照会随时钟漂。
  final DateTime? now;
  const RoutineHomePage({
    super.key,
    required this.db,
    this.onOpenShelf,
    this.onManage,
    this.onOpenMenu,
    this.now,
  });

  @override
  State<RoutineHomePage> createState() => _RoutineHomePageState();
}

class _RoutineHomePageState extends State<RoutineHomePage> {
  DateTime get _now => widget.now ?? DateTime.now();
  bool _loading = true;
  int _energy = 1;
  /// 现在是「混乱」态。不是电量档，所以单独放一个标记。
  bool _chaos = false;
  Map<int, RoutineVersion> _versions = {};
  List<RoutineRun> _runs = [];
  RoutinePick? _pick;

  /// 今天未结束的 run（进行中 / 暂停）。有它时首屏只给「继续」。
  RoutineRun? _activeRun;
  RoutineDef? _activeRoutine;
  RoutineVersion? _activeVersion;
  Set<int> _skipped = {};
  /// 今天点了几次「不是这个」。到 3 次就改成三选一。
  int _swaps = 0;

  /// 最近两天开始了、没点任何按钮就离开的（未结算）。首页拿一条来问一句。
  List<Map<String, dynamic>> _unsettled = const [];

  /// 这一条是怎么来的：系统推的 / 自己换的 / 拒绝后轮到的 / 自己挑的。
  /// 复盘要靠它区分「推荐的准不准」和「你本来就想做」。
  String _pickSource = 'pick';
  /// 上一次被拒/被换掉的事件 id。下一次记拒绝时带上它，
  /// 复盘才能把「拒 A → 轮到 B → 又拒 B」串成「一次没找到」而不是两次独立的不喜欢。
  int _rejectedFrom = 0;
  Map<String, dynamic>? _material; // 「学习」事件今天要用的那条

  /// 有新版才显示的那个图标。空＝当前是最新（或者没查出来）。
  String _newTag = '';
  // 一次进程只探一次，别把 GitHub 的匿名额度烧完，也别每次回首页都卡一下。
  static bool _updateProbed = false;

  @override
  void initState() {
    super.initState();
    _load();
    _probeUpdate();
  }

  /// 静默问一次有没有新版。不弹窗、不打扰，有就给个图标。
  Future<void> _probeUpdate() async {
    if (_updateProbed) return;
    _updateProbed = true;
    try {
      final r = await checkAppUpdate();
      final u = r.update;
      if (u == null) return;
      final cur = await AppNative.version();
      if (compareVersion(u.version, cur.name) <= 0) return;
      if (!mounted) return;
      setState(() => _newTag = u.tag);
    } catch (_) {}
  }

  String get _lastPickKey => 'routine_last_pick_${_todayKey(_now)}';

  Future<void> _rememberPick(int routineId) async {
    if (routineId <= 0) return;
    await RoutineDb.setState(widget.db, _lastPickKey, '$routineId');
  }

  Future<void> _load() async {
    final db = widget.db;
    try {
      await RoutineDb.ensureTables(db);
      await RoutineDb.seed(db);
      // 跨天未结束的 run 下次进入转 unset（走原「未结算」补记）。
      await RoutineDb.expireUnfinishedRuns(db, now: _now);
      final defs = await RoutineDb.load(db);
      final versions = await RoutineDb.loadVersions(db, defs);
      final runs = await RoutineDb.runsToday(db, _now);
      final e = await RoutineDb.energy(db, _now);
      final skipRaw = await RoutineDb.getState(db, 'routine_skip_${_todayKey(_now)}');
      final skipped = <int>{};
      if (skipRaw != null && skipRaw.isNotEmpty) {
        for (final p in skipRaw.split(',')) {
          final v = int.tryParse(p.trim());
          if (v != null) skipped.add(v);
        }
      }
      final swapRaw =
          await RoutineDb.getState(db, 'routine_swaps_${_todayKey(_now)}');
      final swaps = int.tryParse('${swapRaw ?? ''}') ?? 0;

      // 今天未结束的 run（含暂停）：校验事件与原版本是否还在。
      RoutineRun? active = await RoutineDb.unfinishedRun(db, now: _now);
      RoutineDef? activeDef;
      RoutineVersion? activeVer;
      if (active != null) {
        for (final d in defs) {
          if (d.id == active.routineId) activeDef = d;
        }
        if (activeDef == null) {
          await RoutineDb.expireRun(db, active.id);
          active = null;
        } else {
          activeVer =
              await RoutineDb.loadVersion(db, active.routineId, active.version);
          if (activeVer == null) {
            await RoutineDb.expireRun(db, active.id);
            active = null;
            activeDef = null;
          }
        }
      }

      final pool = defs.where((d) => !skipped.contains(d.id)).toList();
      // 混乱时不推荐任何事。推一条「现在做这个」等于假装人还能做决定，
      // 而混乱的定义就是做不了决定——这时候只该去急救。
      final chaos = e == kChaosTier;
      RoutinePick? pick;
      if (active == null && !chaos) {
        final learn = await RoutineDb.learnScores(
            db, chaos ? 1 : e, energySlot(_now),
            now: _now);
        final lastRaw = await RoutineDb.getState(db, _lastPickKey);
        final lastPick = int.tryParse('${lastRaw ?? ''}') ?? 0;
        pick = pickRoutine(
          all: pool,
          versions: versions,
          runsToday: runs,
          energy: e,
          now: _now,
          learn: learn,
          avoidId: lastPick,
        );
      }
      final material = await _pickMaterial(db);
      final unsettled = await RoutineDb.unsettledRuns(db, now: _now);
      // 有暂停 run 时不显示推荐、不记曝光、不更新「上次推荐」。
      if (active == null && pick != null) {
        await RoutineDb.recordShown(db, pick.routine.id, now: _now);
        await _rememberPick(pick.routine.id);
      }
      if (!mounted) return;
      setState(() {
        _versions = versions;
        _runs = runs;
        _unsettled = unsettled;
        _energy = e;
        _chaos = chaos;
        _pick = pick;
        _activeRun = active;
        _activeRoutine = activeDef;
        _activeVersion = activeVer;
        _skipped = skipped;
        _swaps = swaps;
        _pickSource = 'pick';
        _rejectedFrom = 0;
        _material = material;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// 继续今天暂停的那条 run（同一条，不新建）。
  Future<void> _resumeRun(RoutineRun run) async {
    final routine = _activeRoutine;
    final before = _energy;
    final done = await openResumeRun(
      context,
      widget.db,
      run,
      material: routine?.material == 'culture' ? _material : null,
    );
    if (done == true) {
      await RoutineDb.recordFeedback(
        widget.db,
        run.routineId,
        kFbDone,
        energy: before,
        now: _now,
        via: run.source.isEmpty ? 'resume' : run.source,
      );
      if (routine != null && routine.domain == kDomMedical) {
        await RoutineDb.recordMedicalDone(widget.db, routine, battery: before);
      }
      _snack(routine != null && routine.domain == kDomMedical
          ? '记下了，已进医疗流水'
          : '记下了');
    }
    await _load();
  }

  Future<void> _setEnergy(int v) async {
    await RoutineDb.setEnergy(widget.db, v, _now);
    setState(() => _energy = v);
    await _load();
  }

  Future<void> _skipToday() async {
    final p = _pick;
    if (p == null) return;
    _skipped.add(p.routine.id);
    await RoutineDb.setState(
        widget.db, 'routine_skip_${_todayKey(_now)}', _skipped.join(','));
    await _load();
  }

  /// 长按卡片：把剩下的全列出来，我自己挑。
  ///
  /// 和「不是这个」不是一回事——那是快速跳过（一次负反馈），
  /// 这是「我想看看还有什么」。两个都算换，但只有前者进学习分。
  Future<void> _swap() async {
    final p = _pick;
    if (p == null) return;
    final pool = <RoutineDef>[...p.others];
    if (pool.isEmpty) {
      _snack('这个点只有这一件，别挑了');
      return;
    }
    final picked = await _sheetPick(
      pool,
      title: '换一条',
      sub: '换得越多，说明推荐越不准',
    );
    if (picked == null) return;
    await _countSwap();
    await RoutineDb.recordReject(widget.db, p.routine.id,
        fromId: _rejectedFrom, now: _now);
    _rejectedFrom = p.routine.id;
    if (!mounted) return;
    setState(() {
      _pickSource = 'swap';
      _pick = RoutinePick(
        routine: picked,
        version: _versions[picked.id] ??
            RoutineVersion(routineId: picked.id, version: 1, steps: const []),
        reason: '你自己换的',
        others: [p.routine, ...p.others.where((e) => e.id != picked.id)],
      );
    });
    await _rememberPick(picked.id);
  }

  /// 卡片上那个「不是这个」。
  ///
  /// 连续拒三次就不再一条一条换了——那说明不是某条不准，
  /// 是「只给一条」这个形式不适用了，直接给三条挑。
  Future<void> _reject() async {
    final p = _pick;
    if (p == null) return;
    // 只剩这一件时卡片不会变，再点只是确认「真的没别的」——不算一次拒绝。
    // 以前先记拒再判断 others，一天连点 4 下就变成「被拒 4 次」。
    if (p.others.isEmpty) {
      _snack('这个点只剩这一件了，要不先做两分钟版？');
      return;
    }
    await RoutineDb.recordReject(widget.db, p.routine.id,
        fromId: _rejectedFrom, now: _now);
    _rejectedFrom = p.routine.id;
    await _countSwap();
    if (!mounted) return;
    if (_swaps >= 3) {
      await _pickFromThree(p);
      return;
    }
    final next = p.others.first;
    setState(() {
      _pickSource = 'reject';
      _pick = RoutinePick(
        routine: next,
        version: _versions[next.id] ??
            RoutineVersion(routineId: next.id, version: 1, steps: const []),
        reason: '上一条你不想要',
        others: [...p.others.skip(1), p.routine],
      );
    });
    await _rememberPick(next.id);
  }

  Future<void> _pickFromThree(RoutinePick p) async {
    final pool = <RoutineDef>[...p.others];
    if (pool.isEmpty) {
      _snack('真的只剩这一件了');
      return;
    }
    final picked = await _sheetPick(
      pool.take(3).toList(),
      title: '换了三次了，从这几条里挑',
      sub: '我不猜了，你更清楚现在能做哪件',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _pickSource = 'choose';
      _pick = RoutinePick(
        routine: picked,
        version: _versions[picked.id] ??
            RoutineVersion(routineId: picked.id, version: 1, steps: const []),
        reason: '你自己挑的',
        others: [p.routine, ...p.others.where((e) => e.id != picked.id)],
      );
    });
    await _rememberPick(picked.id);
  }

  Future<RoutineDef?> _sheetPick(List<RoutineDef> pool,
      {required String title, required String sub}) {
    return showModalBottomSheet<RoutineDef>(
      context: context,
      backgroundColor: _kCard,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (c) => SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(height: 14),
          Text(title,
              style: const TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w700, color: _kInk)),
          const SizedBox(height: 2),
          Text(sub,
              style: const TextStyle(fontSize: 10.5, color: _kSub)),
          const SizedBox(height: 8),
          for (final r in pool)
            ListTile(
              dense: true,
              leading: EventIcon(r.icon, size: 30),
              title: Text(r.name,
                  style: const TextStyle(fontSize: 13.5, color: _kInk)),
              subtitle: Text('${r.endCondition} · ${r.windowLabel}',
                  style: const TextStyle(fontSize: 10.5, color: _kSub)),
              onTap: () => Navigator.pop(c, r),
            ),
          const SizedBox(height: 8),
        ]),
      ),
    );
  }

  /// 今天换了几次。到 3 就换一种形式，不再一条条试。
  Future<void> _countSwap() async {
    _swaps++;
    await RoutineDb.setState(
        widget.db, 'routine_swaps_${_todayKey(_now)}', '$_swaps');
  }

  Future<void> _start({bool quick = false}) async {
    final p = _pick;
    if (p == null) return;
    // 守卫：今天已有未结束 run 时先处理/结束它，不允许两条未结束 run。
    final allowed = await guardUnfinishedBeforeStart(context, widget.db, p.routine);
    if (!allowed || !mounted) {
      await _load();
      return;
    }
    final before = _energy;
    final done = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => RoutineRunPage(
          db: widget.db,
          routine: p.routine,
          version: p.version,
          material: _material,
          quick: quick,
          source: _pickSource,
          tier: _energy,
        ),
      ),
    );
    if (done == true) {
      // V6.15.1：不再拿「做完前后电量档升没升」当「这件事有用」的证据。
      // 电量是随手点的自评，受工作、休息、时间推移影响，不是这件事造成的；
      // 而且 current() 超过 4 小时会退回按时间段猜，前后一比较全是噪音。
      // 统一按普通完成记，历史上的 kFbDoneUp 仍可读，但不再新增。
      await RoutineDb.recordFeedback(
        widget.db,
        p.routine.id,
        kFbDone,
        energy: before,
        now: _now,
        // 记下这条是从哪进来的：系统推的 / 自己换的 / 拒后轮到的 / 自己挑的。
        // 「完成 2 次」里可能一次都不是推荐来的，不分开就会高估推荐。
        via: _pickSource,
      );
      // 医疗类事件顺手记一条医疗流水（只记做过，不改电量）。
      if (p.routine.domain == kDomMedical) {
        await RoutineDb.recordMedicalDone(widget.db, p.routine,
            battery: before);
      }
      _snack(p.routine.domain == kDomMedical
          ? '记下了，已进医疗流水'
          : '记下了');
    }
    await _load();
  }

  Future<void> _edit(RoutineDef r, RoutineVersion v) async {
    final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => RoutineEditPage(
        db: widget.db,
        routine: r,
        initialSteps: v.steps,
      ),
    ));
    if (ok == true) await _load();
  }

  Future<void> _newRoutine() async {
    final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => RoutineEditPage(db: widget.db),
    ));
    if (ok == true) await _load();
  }

  void _snack(String s) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(s), duration: const Duration(seconds: 2)));
  }

  /// 长按卡片直接进工具库，跳过「编辑事件」那张长表单。
  /// 做到一半想到「得加个链接」，不该先填一遍名称时段。
  Future<void> _openToolsFor(RoutineDef r) async {
    if (r.id == 0) return;
    await Navigator.of(context).push(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => RoutineToolsPage(
        db: widget.db,
        routineId: r.id,
        routineName: r.name,
      ),
    ));
    await _load();
  }

  /// 卡片右上角那个「⋮」。三个动作原来都挤在卡片上，现在收起来，
  /// 卡片正面只剩「开始」和「换一个」——正面越干净，越不用做决定。
  Future<void> _cardMenu(RoutineDef r, RoutineVersion v) async {
    final act = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: _kCard,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (c) => SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(height: 12),
          ListTile(
            dense: true,
            leading: const Icon(Icons.edit_outlined, size: 18, color: _kSub),
            title: const Text('改这条',
                style: TextStyle(fontSize: 13.5, color: _kInk)),
            onTap: () => Navigator.pop(c, 'edit'),
          ),
          ListTile(
            dense: true,
            leading: const Icon(Icons.list_alt, size: 18, color: _kSub),
            title: const Text('看看还有什么能做的',
                style: TextStyle(fontSize: 13.5, color: _kInk)),
            onTap: () => Navigator.pop(c, 'swap'),
          ),
          ListTile(
            dense: true,
            leading: const Icon(Icons.visibility_off_outlined,
                size: 18, color: _kSub),
            title: const Text('今天不看了',
                style: TextStyle(fontSize: 13.5, color: _kInk)),
            onTap: () => Navigator.pop(c, 'skip'),
          ),
          const SizedBox(height: 8),
        ]),
      ),
    );
    if (act == 'edit') await _edit(r, v);
    if (act == 'swap') await _swap();
    if (act == 'skip') await _skipToday();
  }

  @override
  Widget build(BuildContext context) {
    final completed = _runs.where((e) => e.completed).length;
    return Scaffold(
      backgroundColor: _kBg,
      body: SafeArea(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 10, 0),
            child: Row(children: [
              const Text('现在',
                  style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w700,
                      color: _kInk,
                      letterSpacing: -0.4)),
              const Spacer(),
              if (_newTag.isNotEmpty)
                IconButton(
                  onPressed: () => showUpdateDialog(context),
                  icon: const Icon(Icons.system_update_alt, size: 19),
                  color: _kAmber,
                  tooltip: '有新版本 $_newTag',
                ),
              IconButton(
                onPressed: () => openReflectPage(context,
                    db: widget.db, initialTab: 0),
                icon: const Icon(Icons.auto_awesome, size: 18),
                color: _kSub,
                tooltip: '问 AI / 反思',
              ),
              if (widget.onOpenShelf != null)
                IconButton(
                  onPressed: widget.onOpenShelf,
                  icon: const Icon(Icons.library_books_outlined, size: 19),
                  color: _kSub,
                  tooltip: '素材库',
                ),
              if (widget.onManage != null)
                IconButton(
                  onPressed: widget.onManage,
                  icon: const Icon(Icons.tune, size: 19),
                  color: _kSub,
                  tooltip: '全部事件',
                ),
              if (widget.onOpenMenu != null)
                IconButton(
                  onPressed: widget.onOpenMenu,
                  icon: const Icon(Icons.drag_handle, size: 20),
                  color: _kSub,
                  tooltip: '其它模块',
                ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 2, 18, 6),
            child: Row(children: [
              _energyChip(0, '累'),
              const SizedBox(width: 6),
              _energyChip(1, '一般'),
              const SizedBox(width: 6),
              _energyChip(2, '清醒'),
              const Spacer(),
              // 「乱」和左边三个隔开一段：它们不是一根轴上的四个刻度，
              // 是「按状态挑事」和「先处理状态」两条路。
              _chaosChip(),
            ]),
          ),
          if (_unsettled.isNotEmpty) _unsettledBar(),
          Expanded(
            child: _loading
                ? const Center(
                    child: SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: _kSub)))
                : _activeRun != null
                    ? _activeCard()
                    : _chaos
                        ? _chaosCard()
                        : _pick == null
                            ? _empty()
                            : _card(_pick!),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
            child: Text(
              _pick == null && _activeRun == null
                  ? ''
                  : '今天完成 $completed 件 · 左滑工具箱 · 右滑家庭 · 双指上滑聚焦执行',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 10, color: Colors.white24),
            ),
          ),
        ]),
      ),
    );
  }

  /// 给一条未结算补结局。只补一个标签，不假装知道当时发生了什么。
  Future<void> _resolveUnsettled(int runId, String state) async {
    await RoutineDb.resolveUnsettled(widget.db, runId, state);
    await _load();
  }

  Widget _unsettledBar() {
    final r = _unsettled.first;
    final id = (r['id'] as num?)?.toInt() ?? 0;
    final name = '${r['routine_name'] ?? '一件事'}';
    final day = '${r['date'] ?? ''}' == _todayKey(_now) ? '今天' : '昨天';
    final more = _unsettled.length > 1 ? '　还有 ${_unsettled.length - 1} 条' : '';
    return Container(
      margin: const EdgeInsets.fromLTRB(18, 0, 18, 8),
      padding: const EdgeInsets.fromLTRB(12, 9, 8, 6),
      decoration: BoxDecoration(
        color: _kCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _kLine),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('$day「$name」开始了没结算$more',
            style: const TextStyle(fontSize: 11, color: _kSub)),
        const SizedBox(height: 2),
        Row(children: [
          _unsettledBtn(id, '做完了', kEndDone),
          _unsettledBtn(id, '没做', kEndAborted),
          _unsettledBtn(id, '误点', kEndDiscard),
        ]),
      ]),
    );
  }

  Widget _unsettledBtn(int runId, String label, String state) {
    return TextButton(
      onPressed: () => _resolveUnsettled(runId, state),
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        minimumSize: const Size(0, 28),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      child: Text(label,
          style: const TextStyle(fontSize: 11.5, color: _kBlue)),
    );
  }

  Widget _energyChip(int v, String label) {
    final on = _energy == v;
    return GestureDetector(
      onTap: () => _setEnergy(v),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: on ? Colors.white.withOpacity(0.10) : Colors.transparent,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
              color: on ? Colors.white.withOpacity(0.22) : Colors.white12),
        ),
        child: Text(label,
            style: TextStyle(
                fontSize: 11.5,
                color: on ? _kInk : _kSub,
                fontWeight: on ? FontWeight.w600 : FontWeight.w400)),
      ),
    );
  }

  /// 「乱」不是第四档电量。
  ///
  /// 电量低是没油了，混乱是方向盘被抢——混乱的时候电量可能还有 60。
  /// 所以它是独立的一个红色入口：点下去先记一笔，然后直接送到急救页，
  /// 不在「今天做什么」上耗任何一秒。
  Widget _chaosChip() {
    final on = _chaos;
    return GestureDetector(
      onTap: _goChaos,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: on ? const Color(0xFFDC2626).withOpacity(0.22) : Colors.transparent,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
              color: on ? const Color(0xFFDC2626) : const Color(0xFF7F1D1D),
              width: on ? 1.2 : 1),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.bolt, size: 12,
              color: on ? const Color(0xFFFCA5A5) : const Color(0xFFB91C1C)),
          const SizedBox(width: 3),
          Text('乱',
              style: TextStyle(
                  fontSize: 11.5,
                  color: on ? const Color(0xFFFCA5A5) : const Color(0xFFDC2626),
                  fontWeight: on ? FontWeight.w700 : FontWeight.w500)),
        ]),
      ),
    );
  }

  /// 点「乱」：记一笔，然后直接进急救。
  Future<void> _goChaos() async {
    await BatteryDb.set(widget.db, kChaosTier, source: 'home', at: _now);
    if (!mounted) return;
    setState(() => _chaos = true);
    requestNav(const NavIntent(NavIntent.kMedical, 'emergency'));
    // 从急救回来时，人可能已经缓过来了，重算一次。
    await _load();
  }

  /// 混乱时首页只显示这一张。不给任何事件。
  Widget _chaosCard() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 30),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('⚡', style: TextStyle(fontSize: 34)),
            const SizedBox(height: 16),
            const Text('现在不适合决定做什么',
                style: TextStyle(
                    fontSize: 24,
                    height: 1.3,
                    fontWeight: FontWeight.w700,
                    color: _kInk,
                    letterSpacing: -0.4)),
            const SizedBox(height: 10),
            const Text('先把方向盘拿回来。急救里是你自己写过的解法。',
                style: TextStyle(fontSize: 12.5, height: 1.6, color: _kSub)),
            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: _goChaos,
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFFDC2626),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 15),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                child: const Text('打开急救',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
              ),
            ),
            const SizedBox(height: 8),
            // 误点了 / 其实没那么乱：点一下就回到正常推荐。
            Center(
              child: TextButton(
                onPressed: () => _setEnergy(1),
                child: const Text('其实还好，按「一般」重算',
                    style: TextStyle(fontSize: 12, color: _kSub)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _empty() {    return Center(
      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        const Text('这个点没有安排',
            style: TextStyle(fontSize: 15, color: _kInk)),
        const SizedBox(height: 6),
        const Text('要么是真没事，要么是今天的额度都做完了',
            style: TextStyle(fontSize: 11, color: _kSub)),
        const SizedBox(height: 16),
        TextButton(
          onPressed: () async {
            // 放开今天的跳过记录，重新排一遍
            await RoutineDb.setState(
                widget.db, 'routine_skip_${_todayKey(_now)}', '');
            await _load();
          },
          child: const Text('重排今天的',
              style: TextStyle(fontSize: 12, color: _kBlue)),
        ),
        TextButton(
          onPressed: _newRoutine,
          child: const Text('加一件事件',
              style: TextStyle(fontSize: 12, color: _kSub)),
        ),
      ]),
    );
  }

  /// 今天有未结束的 run：首屏只给这一个主动作。
  /// 计时到点 > 暂停 run > 推荐（推荐此时不显示、不记曝光、不动上次推荐）。
  Widget _activeCard() {
    final run = _activeRun!;
    final r = _activeRoutine!;
    final total = run.quick
        ? r.quickSteps.length
        : (_activeVersion?.steps.length ?? run.totalSteps);
    final stepNo = total <= 0
        ? 0
        : (run.curStep >= total ? total : run.curStep + 1);
    final timerDue = run.timerEnd > 0 &&
        run.timerStep >= 0 &&
        run.timerEnd <= _now.millisecondsSinceEpoch;
    final label = timerDue
        ? '${r.name} · 计时已到'
        : (total > 0
            ? '继续：${r.name} · 第 $stepNo/$total 步'
            : '继续：${r.name}');
    final accent = timerDue
        ? _kAmber
        : (r.kind == 'drain'
            ? _kBlue
            : (r.kind == 'charge' ? _kAmber : _kSub));
    return GestureDetector(
      onTap: () => _resumeRun(run),
      child: Container(
        margin: const EdgeInsets.fromLTRB(14, 6, 14, 6),
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 18),
        decoration: BoxDecoration(
          color: _kCard,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: accent.withOpacity(0.30)),
          boxShadow: [
            BoxShadow(
                color: accent.withOpacity(0.08),
                blurRadius: 24,
                offset: const Offset(0, 8)),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                    color: accent.withOpacity(0.14),
                    borderRadius: BorderRadius.circular(6)),
                child: Text(timerDue ? '计时已到' : '暂停中',
                    style: TextStyle(
                        fontSize: 9.5,
                        color: accent,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.5)),
              ),
              const SizedBox(width: 8),
              Text(r.windowLabel,
                  style: const TextStyle(fontSize: 10, color: _kSub)),
            ]),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                EventIcon(r.icon, size: 60, fallbackFontSize: 34),
                const SizedBox(height: 14),
                Text(label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 22,
                        height: 1.25,
                        fontWeight: FontWeight.w700,
                        color: timerDue ? _kAmber : _kInk,
                        letterSpacing: -0.4)),
                const SizedBox(height: 10),
                Text(
                    timerDue
                        ? '到点了，接着做这一步；或者点「知道了」收掉计时'
                        : '上次没做完，现场还在；点一下从第 $stepNo 步接着做',
                    style: const TextStyle(
                        fontSize: 12, height: 1.6, color: _kSub)),
              ],
            ),
            Row(children: [
              Icon(Icons.play_arrow_rounded, size: 16, color: _kInk),
              const SizedBox(width: 5),
              const Text('点一下继续',
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: _kInk)),
              const Spacer(),
              const Text('离开=暂停，自动留在今天',
                  style: TextStyle(fontSize: 10, color: Colors.white24)),
            ]),
          ],
        ),
      ),
    );
  }

  Widget _card(RoutinePick p) {
    final r = p.routine;
    final accent = r.kind == 'drain' ? _kBlue : (r.kind == 'charge' ? _kAmber : _kSub);
    // 一屏只有这一张，所以不摆按钮：
    //   点一下 = 开始；长按 = 直接开工具库；「换一个」在底行，一小句。
    // 卡片本身不吃左右滑——那两个方向留给整页：右滑家庭，左滑工具箱。
    return GestureDetector(
      onTap: _start,
      onLongPress: () => _openToolsFor(r),
      child: Container(
        margin: const EdgeInsets.fromLTRB(14, 6, 14, 6),
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 18),
        decoration: BoxDecoration(
          color: _kCard,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: accent.withOpacity(0.22)),
          boxShadow: [
            BoxShadow(
                color: accent.withOpacity(0.06),
                blurRadius: 24,
                offset: const Offset(0, 8)),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                    color: accent.withOpacity(0.14),
                    borderRadius: BorderRadius.circular(6)),
                child: Text(r.kindLabel,
                    style: TextStyle(
                        fontSize: 9.5,
                        color: accent,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.5)),
              ),
              // 来源：这件事件是从哪个模块调过来的。常规执行是默认，不标，省一点眼睛。
              if (r.domain != kDomToday) ...[
                const SizedBox(width: 5),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                  decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.05),
                      borderRadius: BorderRadius.circular(6)),
                  child: Text('${domainIcon(r.domain)} ${domainName(r.domain)}',
                      style: const TextStyle(fontSize: 9.5, color: _kSub)),
                ),
              ],
              const SizedBox(width: 8),
              Text(r.windowLabel,
                  style: const TextStyle(fontSize: 10, color: _kSub)),
              const Spacer(),
              InkWell(
                onTap: () => _cardMenu(r, p.version),
                borderRadius: BorderRadius.circular(6),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                  child: Row(children: [
                    Text('v${p.version.version}',
                        style:
                            const TextStyle(fontSize: 9.5, color: Colors.white24)),
                    const SizedBox(width: 3),
                    const Icon(Icons.more_horiz,
                        size: 13, color: Colors.white30),
                  ]),
                ),
              ),
            ]),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                EventIcon(r.icon, size: 60, fallbackFontSize: 34),
                const SizedBox(height: 14),
                Text(r.name,
                    style: const TextStyle(
                        fontSize: 25,
                        height: 1.2,
                        fontWeight: FontWeight.w700,
                        color: _kInk,
                        letterSpacing: -0.5)),
                const SizedBox(height: 10),
                Text('做完就算完成：${r.endCondition}',
                    style:
                        const TextStyle(fontSize: 12, height: 1.6, color: _kSub)),
                if (r.material == 'culture' && _material != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                    decoration: BoxDecoration(
                        color: Colors.white.withOpacity(0.04),
                        borderRadius: BorderRadius.circular(8)),
                    child: Row(children: [
                      const Icon(Icons.play_circle_outline,
                          size: 15, color: _kBlue),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text('${_material!['title'] ?? ''}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style:
                                const TextStyle(fontSize: 11, color: _kInk)),
                      ),
                    ]),
                  ),
                ],
              ],
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(p.reason,
                    style: const TextStyle(
                        fontSize: 10.5, height: 1.5, color: _kAmber)),
                if (r.hasQuick)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () => _start(quick: true),
                      style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          minimumSize: const Size(0, 26),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                      icon: const Icon(Icons.bolt, size: 14, color: _kAmber),
                      label: const Text('只有 2 分钟',
                          style: TextStyle(fontSize: 11, color: _kAmber)),
                    ),
                  )
                else
                  const SizedBox(height: 4),
                const SizedBox(height: 10),
                Row(children: [
                  Icon(r.isOpen ? Icons.open_in_new : Icons.play_arrow_rounded,
                      size: 15, color: _kInk),
                  const SizedBox(width: 5),
                  Text(r.isOpen ? '点一下去打开' : '点一下开始',
                      style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: _kInk)),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text('长按加工具',
                        style: TextStyle(fontSize: 10, color: Colors.white24)),
                  ),
                  // 「不是这个」原来靠左滑，现在那个方向归整页了。
                  // 留一句小字：想换的时候手不用离开卡面。
                  InkWell(
                    onTap: () => _reject(),
                    borderRadius: BorderRadius.circular(6),
                    child: const Padding(
                      padding:
                          EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                      child: Text('换一个',
                          style: TextStyle(fontSize: 11, color: _kSub)),
                    ),
                  ),
                ]),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ==================== 执行页 ====================

class RoutineRunPage extends StatefulWidget {
  final Database db;
  final RoutineDef routine;
  final RoutineVersion version;
  final Map<String, dynamic>? material;
  final bool quick; // 2 分钟版：只跑 quickSteps

  /// 这一条是怎么开始的（pick / swap / reject / choose），复盘时用来区分
  /// 「系统推的」和「自己本来就想做」。
  final String source;

  /// 进来时的电量档（0 累 / 1 一般 / 2 清醒，3 混乱）。
  /// 工具按它藏起「现在用不动」的那些。传 -1 就当场读一次。
  final int tier;

  /// 步骤计时到点被系统唤起：直接落在第几步。
  final int initialStep;

  /// 一进来就显示「时间到」（计时在后台已经响过了）。
  final bool initialRung;

  /// 从 DB 恢复同一条 run（暂停继续 / 系统闹钟按 runId 找回）：不新建 run，
  /// 沿用原 version 步骤、原 quick / 进度 / 日志 / 计时。
  final RoutineRun? resumeRun;

  /// 当前还挂在栈上的执行页。查找：事件 id -> 页数。
  static final Map<int, int> _active = {};
  static bool isActive(int id) => (_active[id] ?? 0) > 0;

  const RoutineRunPage({
    super.key,
    required this.db,
    required this.routine,
    required this.version,
    this.material,
    this.quick = false,
    this.source = '',
    this.tier = -1,
    this.initialStep = 0,
    this.initialRung = false,
    this.resumeRun,
  });

  @override
  State<RoutineRunPage> createState() => _RoutineRunPageState();
}

class _RoutineRunPageState extends State<RoutineRunPage>
    with WidgetsBindingObserver {
  int _idx = 0;
  int _done = 0;
  int _skipped = 0;
  bool _finished = false; // 走到收尾面板
  /// 这条 run 的结局已经写进库了。dispose 时靠它判断要不要补记。
  bool _saved = false;
  bool _openStarted = false;
  int? _runId;
  /// 这一页是续做同一条 run，不是新开。
  bool _resumed = false;
  /// 已经在离开页面时 checkpoint 过，dispose 不再重复写。
  bool _pausedOnExit = false;
  bool _handlingBack = false;
  Future<void>? _beginFuture;
  List<RoutineTool> _tools = const [];

  /// 每一步做完/跳过的时间戳，复盘用来看是哪一步开始变慢。
  final List<Map<String, dynamic>> _stepLog = [];

  /// 步骤计时提醒：哪一步在计时、什么时候到点、响没响过。
  Timer? _timerTick;
  DateTime? _timerEnd;
  int _timerStep = -1;
  bool _timerRung = false;

  /// 这一页是什么时候开的。用来判断「点开几秒就退出」是不是误触。
  DateTime _startedAt = DateTime.now();

  List<RoutineStep> get _steps =>
      widget.quick ? widget.routine.quickSteps : widget.version.steps;

  bool get _noSteps => !widget.routine.isOpen && _steps.isEmpty;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    RoutineRunPage._active.update(widget.routine.id, (v) => v + 1,
        ifAbsent: () => 1);
    _startedAt = DateTime.now();
    _tier = widget.tier;
    final run = widget.resumeRun;
    if (run != null) {
      _resumed = true;
      _runId = run.id;
      _stepLog.addAll(run.stepLog);
      _done = run.doneSteps;
      _skipped = run.skippedSteps;
      _idx = run.curStep;
      final len = _steps.length;
      if (len > 0 && _idx >= len) {
        _idx = len - 1;
        _finished = true;
      } else if (_idx < 0) {
        _idx = 0;
      }
      if (run.timerEnd > 0 && run.timerStep >= 0) {
        _timerEnd = DateTime.fromMillisecondsSinceEpoch(run.timerEnd);
        _timerStep = run.timerStep;
        if (!DateTime.now().isBefore(_timerEnd!)) {
          // 已过期：直接显示「计时已到」，不再排闹钟、不再重复响。
          _timerRung = true;
        } else {
          _timerRung = false;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || _timerEnd == null || _timerRung) return;
            _startTickLoop();
            unawaited(_armSystemTimer());
          });
        }
      }
    } else {
      _idx = widget.initialStep;
      if (_idx < 0 || _idx >= _steps.length) _idx = 0;
      if (widget.initialRung && _steps.isNotEmpty) {
        _timerStep = _idx;
        _timerEnd = DateTime.now().subtract(const Duration(seconds: 1));
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_timerRung) _ringTimer();
        });
      }
      _beginFuture = _begin();
    }
    _loadTools();
    if (_tier < 0) _readTier();
  }

  /// 当前电量档。工具按它分「现在能点」和「等缓过来」。
  int _tier = -1;

  Future<void> _readTier() async {
    try {
      final t = await BatteryDb.current(widget.db, DateTime.now());
      if (mounted) setState(() => _tier = t);
    } catch (_) {}
  }

  /// 配件架。加载失败就当没有，不能因为一张表把执行页拖白。
  Future<void> _loadTools() async {
    try {
      final list = await ToolDb.list(widget.db, widget.routine.id);
      if (mounted) setState(() => _tools = list);
    } catch (_) {}
  }

  Future<void> _openTools() async {
    if (widget.routine.id == 0) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => RoutineToolsPage(
        db: widget.db,
        routineId: widget.routine.id,
        routineName: widget.routine.name,
      ),
    ));
    await _loadTools();
  }

  /// 点开一个工具就算它被用过一次——排序全靠这个数。
  ///
  /// 文本和图片是「打开即算」：不等页面关掉，看两眼就退也不算白点。
  /// 链接和 App 得真跳成功了才算，跳失败不该给它加分。
  Future<void> _useTool(RoutineTool t) async {
    if (t.isNote) {
      await ToolDb.touch(widget.db, t.id);
      await _loadTools();
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => ToolNoteReadPage(
              tool: t, routineName: widget.routine.name)));
      return;
    }
    if (t.isImage) {
      await ToolDb.touch(widget.db, t.id);
      await _loadTools();
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => ToolImageViewer(path: t.target, title: t.title)));
      return;
    }
    if (t.isGo) {
      // 跳到本 App 的别处：先关掉执行页，再投递意图。
      // 不关的话回来还停在这一步，人以为没跳成功。
      await ToolDb.touch(widget.db, t.id);
      final it = NavIntent.parse(t.target);
      if (!mounted) return;
      // 把「我是谁」带走：目标页顶部会挂一条工具条，人不用退回来找。
      activeRoutine.value = ActiveRoutine(
        id: widget.routine.id,
        name: widget.routine.name,
        tools: _tools,
        tier: _tier,
      );
      // 这是主动走的，不是「做不下去」——但离开也保留现场（暂停）。
      await _checkpointPause(allowDiscard: false, leavingPage: true);
      if (!mounted) return;
      Navigator.of(context).pop(false);
      if (it != null) requestNav(it);
      return;
    }
    var ok = true;
    if (t.isUrl) {
      ok = await AppNative.openUrl(t.target);
    } else if (t.isApp) {
      ok = await AppNative.openApp(t.target);
    }
    if (!ok) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('这个现在打不开，去工具库里改一下地址'),
          duration: Duration(seconds: 2)));
      return;
    }
    await ToolDb.touch(widget.db, t.id);
    await _loadTools();
    // 跳去外部了：工具球挂在他眼前，回来时 MainShell 会收掉。
    await OverlayBubble.show(widget.routine.name, _tools);
  }

  Future<void> _begin() async {
    try {
      final id = await RoutineDb.startRun(
          widget.db, widget.routine, widget.routine.isOpen ? 0 : _steps.length,
          quick: widget.quick,
          source: widget.source,
          startTier: widget.tier);
      _runId = id;
      if (mounted) setState(() {});
    } on UnfinishedRunException {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('还有一件没做完，先继续或结束它')));
        Navigator.of(context).pop(false);
      }
    } catch (_) {
      if (mounted) setState(() {});
    }
  }

  Future<int?> _ensureRunId() async {
    if (_runId != null) return _runId;
    final f = _beginFuture;
    if (f != null) {
      try {
        await f;
      } catch (_) {}
    }
    return _runId;
  }

  String get _logJson => _stepLog.isEmpty ? '' : jsonEncode(_stepLog);

  /// checkpoint 里的 cur_step 是「下一步下标」：走完全部步骤时等于步骤数。
  int get _checkpointCurStep => _finished ? _steps.length : _idx;

  /// 立刻把现场落库：end_state='paused'，不写 ended_at、不转 unset。
  /// 保留误触规则：新开 run、0 步、无日志、进页 <10 秒离开 → discard。
  Future<void> _checkpointPause({
    bool allowDiscard = false,
    bool leavingPage = false,
  }) async {
    if (_saved) return;
    final id = await _ensureRunId();
    if (id == null) return;
    final log = _logJson;
    if (allowDiscard &&
        RoutineDb.isMistouch(
          doneSteps: _done,
          curStep: _idx,
          stepLog: log,
          elapsed: DateTime.now().difference(_startedAt),
          resumed: _resumed,
        )) {
      await RoutineDb.finishRun(
        widget.db,
        id,
        doneSteps: _done,
        totalSteps: _steps.length,
        completed: false,
        abortedAt: 0,
        feel: -1,
        abortReason: '',
        stepLog: log,
        endState: kEndDiscard,
        curStep: _idx,
      );
      _saved = true;
      _pausedOnExit = true;
      return;
    }
    await RoutineDb.checkpointRun(
      widget.db,
      id,
      doneSteps: _done,
      totalSteps: _steps.length,
      curStep: _checkpointCurStep,
      timerEnd: _timerEnd?.millisecondsSinceEpoch ?? 0,
      timerStep: _timerEnd != null ? _timerStep : -1,
      stepLog: log,
    );
    if (leavingPage) _pausedOnExit = true;
  }

  Future<void> _handleBack() async {
    if (_handlingBack) return;
    _handlingBack = true;
    if (!_saved) {
      await _checkpointPause(allowDiscard: true, leavingPage: true);
    }
    if (!mounted) return;
    Navigator.of(context).pop(false);
  }

  /// 结束这次执行。
  ///
  /// [endState] 只有显式点按钮才会给：做完了 → done，这次不做了 → aborted。
  /// 其余路径（返回键、切出去、被系统收掉）走 dispose，记 unset。
  Future<void> _finish({
    required bool completed,
    int abortedAt = 0,
    int feel = -1,
    String abortReason = '',
    String? endState,
    bool askAi = false,
    String askContext = '',
  }) async {
    _stopTimer();
    final id = await _ensureRunId();
    if (id != null) {
      await RoutineDb.finishRun(widget.db, id,
          doneSteps: _done,
          totalSteps: _steps.length,
          completed: completed,
          abortedAt: abortedAt,
          feel: feel,
          abortReason: abortReason,
          stepLog: _stepLog.isEmpty ? '' : jsonEncode(_stepLog),
          endState: endState ?? (completed ? kEndDone : kEndUnset),
          curStep: _checkpointCurStep);
      _saved = true;
      _pausedOnExit = true;
    }
    if (askAi && mounted) {
      await openReflectPage(context,
          db: widget.db, initialTab: 0, contextLine: askContext);
    }
    if (!mounted) return;
    Navigator.of(context).pop(completed);
  }

  /// 停下来的原因。一个按钮就好——复盘靠它区分「太难」是要拆步骤、
  /// 「太累」是排错时间、「不想做」是该考虑删。
  Future<void> _askAbort() async {
    const reasons = ['太难了', '太累 / 没电了', '没时间', '被打断了', '不想做', '晚点再做'];
    final res = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      backgroundColor: _kCard,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (c) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('停在这儿，是因为——',
                  style: TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w700, color: _kInk)),
              const SizedBox(height: 2),
              const Text('点一下就行；只用来让下次复盘知道该改什么',
                  style: TextStyle(fontSize: 10.5, color: _kSub)),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final r in reasons)
                    GestureDetector(
                      onTap: () =>
                          Navigator.pop(c, {'reason': r, 'ask': false}),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 9),
                        decoration: BoxDecoration(
                          color: Colors.white10,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: Colors.white24),
                        ),
                        child: Text(r,
                            style: const TextStyle(
                                fontSize: 12.5, color: _kInk)),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Row(children: [
                TextButton(
                  onPressed: () => Navigator.pop(
                      c, {'reason': '未说明', 'ask': false}),
                  child: const Text('直接停',
                      style: TextStyle(fontSize: 12, color: _kSub)),
                ),
                const Spacer(),
                TextButton.icon(
                  onPressed: () => Navigator.pop(
                      c, {'reason': '停下来了', 'ask': true}),
                  icon: const Icon(Icons.auto_awesome, size: 14, color: _kAmber),
                  label: const Text('停，并问 AI 卡在哪',
                      style: TextStyle(fontSize: 12, color: _kAmber)),
                ),
              ]),
            ],
          ),
        ),
      ),
    );
    if (res == null || !mounted) return;
    final reason = '${res['reason'] ?? ''}';
    final ask = res['ask'] == true;
    final stepText = _idx < _steps.length ? _steps[_idx].text : '';
    final ctx = '刚在「${widget.routine.name}」${widget.quick ? '（2 分钟版）' : ''}'
        '${_steps.isEmpty ? '' : '做到第 ${_idx + 1}/${_steps.length} 步'}'
        '${stepText.isEmpty ? '' : '：$stepText'}，停下来了；原因：$reason'
        '${_tier >= 0 && _tier != kChaosTier ? '；当时电量：${batteryName(_tier)}' : ''}';
    await _finish(
        completed: false,
        abortedAt: _steps.isEmpty ? 0 : (_idx + 1).clamp(1, _steps.length),
        feel: 2,
        abortReason: reason,
        endState: kEndAborted,
        askAi: ask,
        askContext: ask ? ctx : '');
  }

  /// 执行中随时问一句：带上当前事件、第几步、电量。
  Future<void> _askAiNow() async {
    final stepText = _idx < _steps.length ? _steps[_idx].text : '';
    final ctx = '正在做「${widget.routine.name}」${widget.quick ? '（2 分钟版）' : ''}'
        '${_steps.isEmpty ? '（直接打开 App 型事件）' : '，第 ${_idx + 1}/${_steps.length} 步${stepText.isEmpty ? '' : '：$stepText'}'}'
        '${_tier >= 0 && _tier != kChaosTier ? '；当前电量：${batteryName(_tier)}' : ''}';
    await openReflectPage(context,
        db: widget.db, initialTab: 0, contextLine: ctx);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    final left = (RoutineRunPage._active[widget.routine.id] ?? 1) - 1;
    if (left <= 0) {
      RoutineRunPage._active.remove(widget.routine.id);
    } else {
      RoutineRunPage._active[widget.routine.id] = left;
    }
    _timerTick?.cancel();
    // 离开页面 = 暂停：不取消系统步骤计时（完成/跳过/不做了才清）。
    // dispose 兜底：如果没经过 PopScope / 生命周期，仍然立刻 checkpoint 成 paused。
    if (!_saved && !_pausedOnExit) {
      unawaited(_checkpointPause(allowDiscard: true, leavingPage: true));
    }
    super.dispose();
  }

  /// 走到「打开某个 App」这一步。
  ///
  /// 这和老的「整件事就是打开 App」是同一条路：先试包名、失败退网页、
  /// 成功就把工具球挂到他眼前——只不过现在它只是脚本里的一步。
  Future<void> _openStepApp(RoutineStep s) async {
    final pkg = s.appPackage;
    var ok = pkg.isNotEmpty && await AppNative.openApp(pkg);
    final fallback = s.url.trim();
    if (!ok && fallback.isNotEmpty) ok = await AppNative.openUrl(fallback);
    if (!mounted) return;
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              '打不开「${s.appName.isEmpty ? '这个 App' : s.appName}」，可能卸了或者包名变了。'),
          duration: const Duration(seconds: 3)));
      return;
    }
    setState(() => _openStarted = true);
    await OverlayBubble.show(widget.routine.name, _tools);
    activeRoutine.value = ActiveRoutine(
      id: widget.routine.id,
      name: widget.routine.name,
      tools: _tools,
      tier: _tier,
    );
  }

  Future<void> _openTarget() async {
    final r = widget.routine;
    var ok = false;
    if (r.openPackage.isNotEmpty) {
      ok = await AppNative.openApp(r.openPackage);
      // V5.1 之前包名是手填的，很多人填的是「蓝色星原：旅谣」这种中文名。
      // 打不开就去装了的 App 里按名字认一次，别让人重新配。
      if (!ok) {
        final apps = await AppNative.listApps();
        final key = (r.openAppName.isNotEmpty ? r.openAppName : r.openPackage).trim();
        for (final a in apps) {
          if (a.name == key || a.package == key) {
            ok = await AppNative.openApp(a.package);
            break;
          }
        }
      }
    }
    if (!ok && r.openUrl.isNotEmpty) {
      ok = await AppNative.openUrl(r.openUrl);
    }
    if (!mounted) return;
    setState(() => _openStarted = true);
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('跳不过去，回桌面自己打开也行，回来点「做完了」'),
          duration: Duration(seconds: 3)));
      return;
    }
    // 人已经走到别人家里了，把这件事的配件挂在他眼前。
    // 权限没开就安静跳过——不能因为一个悬浮球把「打开 App」这一步搞失败。
    await OverlayBubble.show(r.name, _tools);
    // 从那边回来时，内部工具条要知道还在做哪件事。
    activeRoutine.value = ActiveRoutine(
      id: r.id,
      name: r.name,
      tools: _tools,
      tier: _tier,
    );
  }

  /// 这一步要去别的模块做。
  ///
  /// 优先推一个子页（执行页留在下面，退回来还停在这一步）；
  /// 没有宿主（单独打开的执行页 / 测试）就退回老办法：关掉执行页再切 tab。
  Future<void> _openStepTarget(RoutineStep s) async {
    final it = NavIntent.parse(s.go);
    if (it == null) return;
    final op = openModulePeek;
    if (op != null) {
      await op(context, it,
          step: '第 ${_idx + 1} 步 · ${widget.routine.name}');
      return;
    }
    if (!mounted) return;
    activeRoutine.value = ActiveRoutine(
      id: widget.routine.id,
      name: widget.routine.name,
      tools: _tools,
      tier: _tier,
    );
    await _checkpointPause(allowDiscard: false, leavingPage: true);
    if (!mounted) return;
    Navigator.of(context).pop(false);
    requestNav(it);
  }

  Future<void> _openMaterial() async {
    final m = widget.material;
    if (m == null) return;
    final url = '${m['url'] ?? ''}'.trim();
    final bv = extractBvId(url) ?? '';
    var ok = false;
    if (bv.isNotEmpty) {
      ok = await AppNative.openUrl('bilibili://video/$bv');
    }
    if (!ok && url.isNotEmpty) {
      ok = await AppNative.openUrl(url);
    }
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('打不开这条，可以在「素材库」里再试'),
          duration: Duration(seconds: 2)));
    }
  }

  void _logStep(bool skip) {
    _stepLog.add({
      'i': _idx + 1,
      'at': DateTime.now().toIso8601String(),
      if (skip) 'skip': true,
    });
  }

  // ---- 步骤计时提醒 ----
  //
  // 步骤设了秒数，执行到这一步会出现「开始计时」。到点：持续震动 + 系统通知，
  // 不强制结束、不翻页——它只负责喊一声，什么时候停由人决定。
  // 人在前台时用页内提示；切到别的 App / 锁屏时交给系统闹钟，回来再撤掉并补判。

  String _clock(int totalSecs) {
    final int s = totalSecs < 0 ? 0 : totalSecs;
    final int m = s ~/ 60;
    final int r = s % 60;
    return m > 0 ? '$m:${r.toString().padLeft(2, '0')}' : '$s 秒';
  }

  Future<void> _startTimer(RoutineStep s) async {
    _timerTick?.cancel();
    // 重新计时：先撤掉上一轮可能还挂着的系统闹钟 / 通知。
    unawaited(EventReminders.cancelStepTimer());
    unawaited(_warnTimerPermissions());
    setState(() {
      _timerStep = _idx;
      _timerEnd = DateTime.now().add(Duration(seconds: s.secs));
      _timerRung = false;
    });
    _startTickLoop();
    // 起计时立刻 checkpoint（含 timer_end / timer_step）。
    await _checkpointPause();
    // 一按下就把到点时间挂给系统闹钟：进程被系统收掉 / 直接锁屏也不会漏。
    await _armSystemTimer();
  }

  /// 开始计时先看系统权限：闹钟与提醒、通知、全屏通知 / 悬浮窗、忽略电池优化。
  /// 缺哪一项都可能让到点不响 / 不弹出，一律提示一条并可直接跳到对应设置页。
  Future<void> _warnTimerPermissions() async {
    final status = await EventReminders.status();
    if (!mounted || status == null) return;
    String? msg;
    String? method;
    if (status['exact'] == false) {
      msg = '「闹钟和提醒」权限没开：到点可能不会准时响';
      method = 'exactSettings';
    } else if (status['notifications'] == false) {
      msg = '通知没开：到点仍会振动，但通知栏看不到提醒';
      method = 'notificationSettings';
    } else if (status['fullscreen'] == false && status['overlay'] == false) {
      msg = '「全屏通知」和「显示在其他应用上层」都没开：到点只会振动，不会自动弹出页面';
      method = 'overlaySettings';
    } else if (status['battery'] == false) {
      msg = '没允许「忽略电池优化」：锁屏或切到别的 App 后，到点可能被系统压住';
      method = 'batterySettings';
    }
    if (msg == null || method == null) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(
      content: Text(msg, style: const TextStyle(fontSize: 12.5)),
      backgroundColor: const Color(0xFF92400E),
      duration: const Duration(seconds: 7),
      action: SnackBarAction(
        label: '去开启',
        textColor: _kAmber,
        onPressed: () => unawaited(EventReminders.openSettings(method!)),
      ),
    ));
  }

  /// 计时在后台：把到点时间交给系统闹钟（锁屏 / 别的软件也响）。
  Future<void> _armSystemTimer() async {
    final end = _timerEnd;
    if (end == null || _timerRung || !end.isAfter(DateTime.now())) return;
    final int at = _steps.isEmpty ? 0 : _timerStep.clamp(0, _steps.length - 1);
    final String text = _steps.isEmpty ? '' : _steps[at].text;
    final int runId = (await _ensureRunId()) ?? 0;
    await _startSystemTimer(end, text, runId);
  }

  /// 真的把闹钟排到系统里。失败时必须说出来——否则界面照常倒计时，
  /// 实际系统闹钟没排上，切到后台或锁屏后到点什么都不会发生。
  Future<void> _startSystemTimer(DateTime end, String text, int runId) async {
    final bool ok = await EventReminders.startStepTimer(
      endAt: end,
      routine: widget.routine.name,
      step: text,
      routineId: widget.routine.id,
      stepIndex: _timerStep,
      quick: widget.quick,
      // 到点回到执行页必须恢复同一条 run，不能新建。
      runId: runId,
    );
    if (ok || !mounted) return;
    final String why = await EventReminders.lastTimerError();
    if (!mounted) return;
    final String detail = why.trim().isEmpty ? '' : '（$why）';
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(
      content: Text('系统闹钟没排上$detail：切到后台或锁屏后到点可能不会自动跳回这一步',
          style: const TextStyle(fontSize: 12.5)),
      backgroundColor: const Color(0xFF92400E),
      duration: const Duration(seconds: 7),
    ));
  }

  void _startTickLoop() {
    _timerTick?.cancel();
    _timerTick = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (!mounted || _timerEnd == null) return;
      if (!_timerRung && !DateTime.now().isBefore(_timerEnd!)) {
        _ringTimer();
      } else {
        setState(() {});
      }
    });
  }

  void _ringTimer() {
    _timerTick?.cancel();
    _timerTick = null;
    if (_timerRung) return;
    _timerRung = true;
    if (mounted) setState(() {});
    // 到点了：撤掉系统闹钟和通知（震动继续，由 _playAlarmRing / 页面提示接手）。
    // 页内循环在后台已经停掉（见 didChangeAppLifecycleState），所以走到这里时
    // 要么 App 就在前台，要么是系统闹钟已经把 App 拉起来了——这时撤销是安全的，
    // 不会再把「负责打开页面的 Activity 闹钟」提前清掉。
    unawaited(EventReminders.dismissStepTimer());
    unawaited(_playAlarmRing());
    unawaited(_checkpointPause());
    if (!mounted) return;
    final int at = _steps.isEmpty
        ? 0
        : _timerStep.clamp(0, _steps.length - 1);
    final String text = _steps.isEmpty ? '' : _steps[at].text;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('⏰ 计时已到：$text'),
      backgroundColor: const Color(0xFF92400E),
      duration: const Duration(seconds: 6),
    ));
  }

  /// 前台到点也让原生侧持续震动；桌面 / 测试环境没有原生通道时退回一次系统震动。
  Future<void> _playAlarmRing() async {
    final ok = await EventReminders.ringNow();
    if (!ok) {
      HapticFeedback.vibrate();
    }
  }

  /// 停掉这一步的计时（完成 / 跳过 / 不做了 / 手动点停）。
  /// 只有这些明确结束计时的动作才撤系统闹钟；暂停/离开不调用这里。
  void _stopTimer() {
    _timerTick?.cancel();
    _timerTick = null;
    unawaited(EventReminders.cancelStepTimer());
    if (_timerEnd == null && _timerStep < 0 && !_timerRung) return;
    if (!mounted) return;
    setState(() {
      _timerEnd = null;
      _timerStep = -1;
      _timerRung = false;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 人可能正在别的 App 里（「打开一个 App」那一步）或锁屏。
    // 退到后台时必须**停掉页内 250ms 倒计时循环**：进程还活着时它会在后台先跑到点，
    // 自己调 dismissStepTimer 把刚排上的系统闹钟取消掉，系统就再也不会拉起 App。
    // 到点交给系统闹钟负责；回到前台时如果已经过点，再在这里补判一次。
    // 退后台 = 暂停：立刻 checkpoint（保留计时，不取消系统闹钟）。
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      _timerTick?.cancel();
      _timerTick = null;
      unawaited(_armSystemTimer());
      unawaited(_checkpointPause(allowDiscard: false));
      return;
    }
    if (state != AppLifecycleState.resumed) return;
    if (_timerEnd == null) return;
    if (!_timerRung && !DateTime.now().isBefore(_timerEnd!)) {
      _ringTimer();
    } else if (_timerTick == null && !_timerRung) {
      _startTickLoop();
    }
  }

  Future<void> _stepDone() async {
    _stopTimer();
    _logStep(false);
    _done++;
    _openStarted = false;
    if (_idx + 1 >= _steps.length) {
      setState(() => _finished = true);
    } else {
      setState(() => _idx++);
    }
    await _checkpointPause(allowDiscard: false);
  }

  Future<void> _stepSkip() async {
    _stopTimer();
    _logStep(true);
    _skipped++;
    _openStarted = false;
    if (_idx + 1 >= _steps.length) {
      setState(() => _finished = true);
    } else {
      setState(() => _idx++);
    }
    await _checkpointPause(allowDiscard: false);
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.routine;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        _handleBack();
      },
      child: Scaffold(
      backgroundColor: _kBg,
      appBar: AppBar(
        backgroundColor: _kBg,
        elevation: 0,
        title: Text(widget.quick ? '${r.name} · 2 分钟版' : r.name,
            style: const TextStyle(fontSize: 14, color: _kInk)),
        actions: [
          IconButton(
            icon: const Icon(Icons.auto_awesome, size: 18),
            color: _kSub,
            tooltip: '问 AI',
            onPressed: _askAiNow,
          ),
          if (widget.routine.id > 0)
            IconButton(
              icon: const Icon(Icons.widgets_outlined, size: 18),
              color: _kSub,
              tooltip: '工具库',
              onPressed: _openTools,
            ),
          Padding(
            padding: const EdgeInsets.only(right: 14),
            child: Center(
              child: Text(
                r.isOpen ? 'v${widget.version.version}' : '${_idx + 1} / ${_steps.length}',
                style: const TextStyle(fontSize: 11, color: _kSub),
              ),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: _noSteps
            ? _noStepsBody()
            : (_finished
                ? _feelPanel()
                : (r.isOpen ? _openBody() : _stepBody())),
      ),
      ),
    );
  }

  /// 老版本落下的事件可能没有步骤（mode=steps 但脚本空），别让它白屏。
  Widget _noStepsBody() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 26),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('这件事件还没有步骤',
              style: TextStyle(
                  fontSize: 20, fontWeight: FontWeight.w700, color: _kInk)),
          const SizedBox(height: 10),
          const Text('去「管理事件」里给它写两步，或者改成「直接打开 App」。',
              style: TextStyle(fontSize: 12, height: 1.7, color: _kSub)),
          const SizedBox(height: 24),
          FilledButton(
            onPressed: () async {
              final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(
                builder: (_) => RoutineEditPage(
                  db: widget.db,
                  routine: widget.routine,
                  initialSteps: widget.version.steps,
                ),
              ));
              if (ok == true && mounted) Navigator.of(context).pop(false);
            },
            style: FilledButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: Colors.black87,
            ),
            child: const Text('去写步骤', style: TextStyle(fontSize: 13)),
          ),
        ],
      ),
    );
  }

  // ---- 有脚本的事件：一屏一步 ----
  Widget _stepBody() {
    // 防御：编辑页把步骤删短了、或者页面被系统恢复时 _idx 越过了末尾，
    // 越界会直接抛 RangeError，界面只剩底部那排按钮——看着像「只剩跳过」。
    final s = _steps[_idx.clamp(0, _steps.length - 1)];
    final isCultureStep = s.ref == 'culture';
    return Column(
      children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 26),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('第 ${_idx + 1} 步',
                    style: const TextStyle(fontSize: 11, color: _kSub)),
                const SizedBox(height: 14),
                Text(s.text,
                    style: const TextStyle(
                        fontSize: 28,
                        height: 1.35,
                        fontWeight: FontWeight.w700,
                        color: _kInk,
                        letterSpacing: -0.5)),
                if (s.detail.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(s.detail,
                      style: const TextStyle(fontSize: 15, color: _kBlue)),
                ],
                if (s.secs > 0) ...[
                  const SizedBox(height: 14),
                  _timerBar(s),
                ],
                if (isCultureStep && widget.material != null) ...[
                  const SizedBox(height: 18),
                  Container(
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                    decoration: BoxDecoration(
                        color: _kCard,
                        borderRadius: BorderRadius.circular(10)),
                    child: Row(children: [
                      const Icon(Icons.play_arrow_rounded,
                          size: 18, color: _kBlue),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text('${widget.material!['title'] ?? ''}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11.5, color: _kInk)),
                      ),
                      TextButton(
                        onPressed: _openMaterial,
                        child: const Text('打开',
                            style: TextStyle(fontSize: 11.5, color: _kBlue)),
                      ),
                    ]),
                  ),
                ],
                // 这一步就是去用某个 App：点开就走，回来点下面那条算完成。
                if (s.opensApp) ...[
                  const SizedBox(height: 18),
                  Material(
                    color: _kCard,
                    borderRadius: BorderRadius.circular(12),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => _openStepApp(s),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
                        child: Row(children: [
                          const Icon(Icons.open_in_new,
                              size: 18, color: _kAmber),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    s.appName.isEmpty ? '这个 App' : s.appName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        color: _kInk),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    s.url.trim().isEmpty
                                        ? '点开就走，回来点下面那条'
                                        : '点开就走；没装就开网页',
                                    style: const TextStyle(
                                        fontSize: 10.5, color: _kSub),
                                  ),
                                ]),
                          ),
                          Text('去',
                              style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: _kAmber)),
                          const Icon(Icons.chevron_right,
                              size: 17, color: _kSub),
                        ]),
                      ),
                    ),
                  ),
                  if (_openStarted)
                    const Padding(
                      padding: EdgeInsets.only(top: 10),
                      child: Text('已经送你去 App 了，回来点「做完了」就是',
                          style:
                              TextStyle(fontSize: 10.5, color: _kSub)),
                    ),
                ],
                // 这一步要去别的模块做：只开那一小块，退回来还停在这一步。
                if (s.hasGo && !s.opensApp) ...[
                  const SizedBox(height: 18),
                  Material(
                    color: _kCard,
                    borderRadius: BorderRadius.circular(12),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => _openStepTarget(s),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
                        child: Row(children: [
                          const Icon(Icons.subdirectory_arrow_right,
                              size: 18, color: _kBlue),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    s.goLabel.isEmpty
                                        ? describeGo(s.go)
                                        : s.goLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        color: _kInk),
                                  ),
                                  const SizedBox(height: 2),
                                  const Text('只开出这一块，做完了回来接着下一步',
                                      style: TextStyle(
                                          fontSize: 10.5, color: _kSub)),
                                ]),
                          ),
                          Text('去',
                              style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: _kBlue)),
                          const Icon(Icons.chevron_right,
                              size: 17, color: _kSub),
                        ]),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
          child: Column(children: [
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: _stepDone,
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: Colors.black87,
                  padding: const EdgeInsets.symmetric(vertical: 15),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                child: Text(_idx + 1 >= _steps.length ? '做完了' : '这一步做完了',
                    style: const TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w700)),
              ),
            ),
            const SizedBox(height: 6),
            Row(children: [
              Expanded(
                child: TextButton(
                  onPressed: _stepSkip,
                  child: const Text('跳过',
                      style: TextStyle(fontSize: 12, color: _kSub)),
                ),
              ),
              Expanded(
                child: TextButton(
                  onPressed: _askAbort,
                  child: const Text('这次不做了',
                      style: TextStyle(fontSize: 12, color: _kAmber)),
                ),
              ),
            ]),
          ]),
        ),
      ],
    );
  }

  /// 这一步的计时条：未开始是「开始计时」按钮，跑起来是倒计时，到点变「时间到」。
  Widget _timerBar(RoutineStep s) {
    final bool mine = _timerStep == _idx && _timerEnd != null;
    if (!mine) {
      return Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton.icon(
          onPressed: () => _startTimer(s),
          icon: const Icon(Icons.timer_outlined, size: 16),
          label: Text('开始计时 · ${_clock(s.secs)}'),
          style: OutlinedButton.styleFrom(
            foregroundColor: _kBlue,
            side: const BorderSide(color: _kLine),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            minimumSize: const Size(0, 34),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            textStyle:
                const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
          ),
        ),
      );
    }
    final int left = _timerEnd!.difference(DateTime.now()).inSeconds;
    final int show = left < 0 ? 0 : left;
    final bool rung = _timerRung;
    final Color accent = rung ? _kAmber : _kBlue;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
      decoration: BoxDecoration(
        color: _kCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accent.withOpacity(0.45)),
      ),
      child: Row(children: [
        Icon(rung ? Icons.alarm_on : Icons.timer_outlined,
            size: 16, color: accent),
        const SizedBox(width: 8),
        Text(
          rung ? '计时已到' : _clock(show),
          style: TextStyle(
              fontSize: 16, fontWeight: FontWeight.w700, color: accent),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            rung ? '该停了，或者再来一遍' : '到点震动提醒你（切出去也会）',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 10.5, color: _kSub),
          ),
        ),
        if (rung) ...[
          TextButton(
            onPressed: () => _startTimer(s),
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 30),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('再来一次', style: TextStyle(fontSize: 11.5)),
          ),
          TextButton(
            onPressed: () {
              _stopTimer();
              unawaited(_checkpointPause(allowDiscard: false));
            },
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 30),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('知道了',
                style: TextStyle(fontSize: 11.5, color: _kSub)),
          ),
        ] else
          TextButton(
            onPressed: () {
              _stopTimer();
              unawaited(_checkpointPause(allowDiscard: false));
            },
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 30),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('停', style: TextStyle(fontSize: 11.5, color: _kSub)),
          ),
      ]),
    );
  }

  // ---- 跳 App 的事件：主程序 + 配件架 ----
  //
  // 上半屏贴顶是「打开 App」，下半屏贴底是这一个场景的配件。
  // 贴底不是为了好看：拇指最短的那一段在下面，回来点工具时不用把手挪上去。
  Widget _openBody() {
    final r = widget.routine;
    return LayoutBuilder(builder: (context, box) {
      return SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 26),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: box.maxHeight),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 24),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 130),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: EventIcon(
                        r.icon.trim().isEmpty ? kDefaultEventIcon : r.icon,
                        size: 64,
                        fallbackFontSize: 40,
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(r.name,
                      style: const TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.w700,
                          color: _kInk,
                          letterSpacing: -0.5)),
                  const SizedBox(height: 12),
                  Text('到这就停：${r.endCondition}',
                      style: const TextStyle(
                          fontSize: 14, height: 1.6, color: _kAmber)),
                  const SizedBox(height: 6),
                  const Text('不用记账时长，玩完点一下就行',
                      style: TextStyle(fontSize: 11, color: _kSub)),
                  const SizedBox(height: 26),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: _openTarget,
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: Colors.black87,
                        padding: const EdgeInsets.symmetric(vertical: 15),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                      child: const Text('打开 App',
                          style: TextStyle(
                              fontSize: 14, fontWeight: FontWeight.w700)),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton(
                      onPressed: () {
                        setState(() => _finished = true);
                        unawaited(_checkpointPause(allowDiscard: false));
                      },
                      style: OutlinedButton.styleFrom(
                        foregroundColor: _kInk,
                        side: const BorderSide(color: Colors.white24),
                        padding: const EdgeInsets.symmetric(vertical: 15),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                      child: const Text('做完了 / 到点了',
                          style: TextStyle(fontSize: 13)),
                    ),
                  ),
                  if (_openStarted)
                    const Padding(
                      padding: EdgeInsets.only(top: 14),
                      child: Text('已经送你去 App 了，回来点上面那个就是',
                          style: TextStyle(fontSize: 10.5, color: _kSub)),
                    ),
                  Row(children: [
                    Expanded(
                      child: TextButton(
                        onPressed: _askAbort,
                        child: const Text('这次不做了',
                            style: TextStyle(fontSize: 12, color: _kAmber)),
                      ),
                    ),
                  ]),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(top: 24, bottom: 12),
                child: _tools.isEmpty ? _toolHint() : _toolShelf(),
              ),
            ],
          ),
        ),
      );
    });
  }

  /// 没配工具时不是空白，是一条能点的引导。
  Widget _toolHint() {
    return GestureDetector(
      onTap: _openTools,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Colors.white12),
        ),
        child: const Row(children: [
          Icon(Icons.widgets_outlined, size: 15, color: _kSub),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              '给它配个工具库：地图、攻略、今天要刷的',
              style: TextStyle(fontSize: 11, color: _kSub),
            ),
          ),
          Icon(Icons.chevron_right, size: 16, color: _kSub),
        ]),
      ),
    );
  }

  Widget _toolShelf() {
    // 电量不够的工具不摆出来——摆出来就是让人在「累」的时候做一个清醒的决定。
    // 但也不藏死：底下说一句还有几个，等缓过来它们自己回来。
    final usable = _tier < 0
        ? _tools
        : _tools.where((t) => t.usableAt(_tier)).toList();
    final held = _tools.length - usable.length;
    final shown = usable.take(6).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [
          const Text('辅助工具',
              style: TextStyle(
                  fontSize: 11,
                  letterSpacing: 0.6,
                  fontWeight: FontWeight.w600,
                  color: _kSub)),
          const SizedBox(width: 8),
          Text('${usable.length}',
              style: const TextStyle(fontSize: 10, color: Colors.white24)),
          const Spacer(),
          if (usable.length > shown.length)
            GestureDetector(
              onTap: _openTools,
              child: Text('全部 ${usable.length} 个 ›',
                  style: const TextStyle(fontSize: 10.5, color: _kBlue)),
            )
          else
            GestureDetector(
              onTap: _openTools,
              child: const Icon(Icons.tune, size: 14, color: Colors.white24),
            ),
        ]),
        const SizedBox(height: 10),
        LayoutBuilder(builder: (context, c) {
          final w = (c.maxWidth - 9) / 2;
          return Wrap(
            spacing: 9,
            runSpacing: 9,
            children: [
              for (final t in shown)
                SizedBox(width: w, child: _toolCard(t)),
            ],
          );
        }),
        if (_tools.isNotEmpty && shown.isEmpty) ...[
          const SizedBox(height: 8),
          const Text('这会儿一个都点不动，先做正事',
              style: TextStyle(fontSize: 10.5, color: _kSub)),
        ],
        if (held > 0) ...[
          const SizedBox(height: 9),
          Text('还有 $held 个等你缓过来',
              style: const TextStyle(fontSize: 10, color: Colors.white24)),
        ],
      ],
    );
  }

  Widget _toolCard(RoutineTool t) {
    return InkWell(
      borderRadius: BorderRadius.circular(11),
      onTap: () => _useTool(t),
      child: Container(
        height: 58,
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 8),
        decoration: BoxDecoration(
          color: _kCard,
          borderRadius: BorderRadius.circular(11),
          border: Border.all(color: _kLine),
        ),
        child: Row(children: [
          _toolBadge(t),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(t.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: _kInk)),
                const SizedBox(height: 2),
                Text(
                    t.useCount > 0
                        ? '${t.kindLabel} · ${t.useCount} 次'
                        : t.kindLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 9, color: _kSub)),
              ],
            ),
          ),
        ]),
      ),
    );
  }

  Widget _toolBadge(RoutineTool t) {
    final fallback = Container(
      width: 28,
      height: 28,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.05),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(toolKindIcon(t.kind),
          style: const TextStyle(fontSize: 14)),
    );
    if (!t.isImage) return fallback;
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Image.file(
        File(t.target),
        width: 28,
        height: 28,
        fit: BoxFit.cover,
        cacheWidth: 84,
        errorBuilder: (_, __, ___) => fallback,
      ),
    );
  }

  // ---- 收尾：手感 + 存档 ----
  Widget _feelPanel() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 26),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('完成了',
              style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                  color: _kInk,
                  letterSpacing: -0.4)),
          const SizedBox(height: 8),
          Text('做了 $_done 步，跳过 $_skipped 步。下次按这个改脚本。',
              style: const TextStyle(fontSize: 12, height: 1.6, color: _kSub)),
          const SizedBox(height: 26),
          const Text('这一次的强度',
              style: TextStyle(fontSize: 11, color: _kSub)),
          const SizedBox(height: 10),
          Row(children: [
            _feelChip('太简单', 0),
            const SizedBox(width: 8),
            _feelChip('刚好', 1),
            const SizedBox(width: 8),
            _feelChip('太难', 2),
          ]),
          const SizedBox(height: 30),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: () => _finish(completed: true, feel: _feel),
              style: FilledButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: Colors.black87,
                padding: const EdgeInsets.symmetric(vertical: 15),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
              child: const Text('存下来',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
            ),
          ),
        ],
      ),
    );
  }

  int _feel = -1;

  Widget _feelChip(String label, int v) {
    final on = _feel == v;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _feel = v),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 13),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? Colors.white.withOpacity(0.10) : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
                color: on ? Colors.white.withOpacity(0.3) : Colors.white12),
          ),
          child: Text(label,
              style: TextStyle(
                  fontSize: 12.5,
                  color: on ? _kInk : _kSub,
                  fontWeight: on ? FontWeight.w600 : FontWeight.w400)),
        ),
      ),
    );
  }
}

// ==================== 给外部用的统计 ====================

/// 今天完成了几件事件（给文化页顶部或以后接帝国用）。
Future<int> routinesDoneToday(Database db) async {
  try {
    final runs = await RoutineDb.runsToday(db, DateTime.now());
    return runs.where((e) => e.completed).length;
  } catch (_) {
    return 0;
  }
}

/// 本周执行记录，给「改一版」用。
Future<List<RoutineRun>> routineWeekRuns(Database db) async {
  try {
    return await RoutineDb.recentRuns(db, days: 7);
  } catch (_) {
    return const [];
  }
}

String routineSummaryJson(List<RoutineRun> runs) => jsonEncode(runs
    .map((e) => {
          'routine_id': e.routineId,
          'version': e.version,
          'date': e.date,
          'done': e.doneSteps,
          'total': e.totalSteps,
          'aborted_at': e.abortedAt,
          'feel': e.feel,
          'completed': e.completed,
        })
    .toList());
