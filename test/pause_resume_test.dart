import 'dart:convert';
import 'dart:io';

import 'package:daily_tracker/battery.dart';
import 'package:daily_tracker/event_reminders.dart';
import 'package:daily_tracker/routine.dart';
import 'package:daily_tracker/routine_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

DateTime _today([int h = 10, int m = 0]) => DateTime(2026, 12, 28, h, m);

String _dateKeyOf(DateTime t) =>
    '${t.year.toString().padLeft(4, '0')}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

Future<Database> _memDb() async {
  sqfliteFfiInit();
  final db = await databaseFactoryFfi.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(singleInstance: false),
  );
  await db.execute(
      'CREATE TABLE IF NOT EXISTS ui_states (state_key TEXT PRIMARY KEY, state_val TEXT NOT NULL)');
  await RoutineDb.ensureTables(db);
  await BatteryDb.ensureTables(db);
  return db;
}

RoutineDef _def(
  int id, {
  String name = '测试事件',
  String kind = 'neutral',
  List<RoutineStep> quick = const [],
  int quota = 1,
}) =>
    RoutineDef(
      id: id,
      name: name,
      kind: kind,
      icon: '',
      windowStart: 0,
      windowEnd: 1440,
      weekdays: '',
      endCondition: '做完',
      minEnergy: 0,
      quotaPerDay: quota,
      mode: 'steps',
      openPackage: '',
      openUrl: '',
      activeVersion: 1,
      material: '',
      quickSteps: quick,
    );

Future<RoutineDef> _seedRoutine(
  Database db, {
  String name = '测试事件',
  String kind = 'neutral',
  List<RoutineStep> steps = const [
    RoutineStep('第一步'),
    RoutineStep('第二步'),
    RoutineStep('第三步')
  ],
  List<RoutineStep> quick = const [RoutineStep('快一点')],
}) async {
  final saved = await RoutineDb.save(
    db,
    def: _def(0, name: name, kind: kind, quick: quick),
    steps: steps,
    quickSteps: quick,
  );
  final defs = await RoutineDb.load(db);
  return defs.singleWhere((d) => d.id == saved.id);
}

void main() {
  group('暂停 / 继续（DB）', () {
    late Database db;
    setUp(() async => db = await _memDb());
    tearDown(() async => db.close());

    test('暂停 checkpoint 保留现场：同一条 run、不写 ended_at、不转 unset', () async {
      final def = await _seedRoutine(db);
      final now = _today();
      final id = await RoutineDb.startRun(db, def, 3,
          quick: false, source: 'pick', startTier: 1, now: now);
      final log = jsonEncode([
        {'i': 1, 'at': now.toIso8601String()},
      ]);
      final end = now.add(const Duration(seconds: 90)).millisecondsSinceEpoch;
      await RoutineDb.checkpointRun(
        db,
        id,
        doneSteps: 1,
        totalSteps: 3,
        curStep: 1,
        timerEnd: end,
        timerStep: 1,
        stepLog: log,
      );
      final run = await RoutineDb.loadRun(db, id);
      expect(run, isNotNull);
      expect(run!.endState, kEndPaused);
      expect(run.endedAt, isEmpty);
      expect(run.doneSteps, 1);
      expect(run.totalSteps, 3);
      expect(run.curStep, 1);
      expect(run.timerEnd, end);
      expect(run.timerStep, 1);
      expect(run.quick, isFalse);
      expect(run.source, 'pick');
      expect(run.stepLog.length, 1);
      expect(run.skippedSteps, 0);

      // 未结束 run 仍是同一条，且按今天唯一占位。
      final un = await RoutineDb.unfinishedRun(db, now: now);
      expect(un?.id, id);

      // 续做：原 run 的原 version 步骤还在（不是最新版）。
      final saved2 = await RoutineDb.save(
        db,
        def: def.copyWith(),
        steps: const [RoutineStep('新版第一步')],
        quickSteps: const [],
      );
      expect(saved2.version, 2);
      final oldVer = await RoutineDb.loadVersion(db, def.id, run.version);
      expect(oldVer, isNotNull);
      expect(oldVer!.steps.map((e) => e.text).toList(), ['第一步', '第二步', '第三步']);
      final newVer = await RoutineDb.loadVersion(db, def.id, 2);
      expect(newVer!.steps.single.text, '新版第一步');
    });

    test('每步 checkpoint 字段（完成 / 跳过都在日志里）', () async {
      final def = await _seedRoutine(db);
      final now = _today();
      final id = await RoutineDb.startRun(db, def, 3, now: now);
      final log1 = jsonEncode([
        {'i': 1, 'at': now.toIso8601String()},
      ]);
      await RoutineDb.checkpointRun(
        db,
        id,
        doneSteps: 1,
        totalSteps: 3,
        curStep: 1,
        timerEnd: 0,
        timerStep: -1,
        stepLog: log1,
      );
      var run = await RoutineDb.loadRun(db, id);
      expect(run!.curStep, 1);
      expect(run.doneSteps, 1);
      expect(run.skippedSteps, 0);

      final log2 = jsonEncode([
        {'i': 1, 'at': now.toIso8601String()},
        {'i': 2, 'at': now.toIso8601String(), 'skip': true},
      ]);
      await RoutineDb.checkpointRun(
        db,
        id,
        doneSteps: 1,
        totalSteps: 3,
        curStep: 2,
        timerEnd: 0,
        timerStep: -1,
        stepLog: log2,
      );
      run = await RoutineDb.loadRun(db, id);
      expect(run!.curStep, 2);
      expect(run.doneSteps, 1);
      expect(run.skippedSteps, 1);
      expect(run.endedAt, isEmpty);
      expect(run.endState, kEndPaused);
    });

    test('跨天未结束的 run 下次进入转 unset，不再占今天的位', () async {
      final def = await _seedRoutine(db);
      final y = DateTime(2026, 12, 27, 22);
      final id = await RoutineDb.startRun(db, def, 3, now: y);
      await RoutineDb.checkpointRun(
        db,
        id,
        doneSteps: 1,
        totalSteps: 3,
        curStep: 1,
        timerEnd: 0,
        timerStep: -1,
        stepLog: jsonEncode([
          {'i': 1, 'at': y.toIso8601String()},
        ]),
      );
      // 昨天视角能找到它；今天视角不占位（还没过期时今天查不到）
      expect((await RoutineDb.unfinishedRun(db, now: y))?.id, id);
      expect(await RoutineDb.unfinishedRun(db, now: _today()), isNull);
      final n = await RoutineDb.expireUnfinishedRuns(db, now: _today());
      expect(n, 1);
      final old = await RoutineDb.loadRun(db, id);
      expect(old!.endState, kEndUnset);
      expect(old.endedAt, isEmpty);
      expect(await RoutineDb.unfinishedRun(db, now: _today()), isNull);
      // 今天可以开新的
      final id2 = await RoutineDb.startRun(db, def, 3, now: _today());
      expect(id2, isNot(id));
    });

    test('误触规则：0 步、无日志、<10 秒离开才 discard', () {
      expect(
        RoutineDb.isMistouch(
          doneSteps: 0,
          curStep: 0,
          stepLog: '',
          elapsed: const Duration(seconds: 3),
        ),
        isTrue,
      );
      expect(
        RoutineDb.isMistouch(
          doneSteps: 0,
          curStep: 0,
          stepLog: '',
          elapsed: const Duration(seconds: 11),
        ),
        isFalse,
      );
      // 续做同一条 run 不按误触丢现场
      expect(
        RoutineDb.isMistouch(
          doneSteps: 0,
          curStep: 0,
          stepLog: '',
          elapsed: const Duration(seconds: 2),
          resumed: true,
        ),
        isFalse,
      );
      // 有日志 / 有进度不算误触
      expect(
        RoutineDb.isMistouch(
          doneSteps: 1,
          curStep: 0,
          stepLog: '',
          elapsed: const Duration(seconds: 2),
        ),
        isFalse,
      );
      expect(
        RoutineDb.isMistouch(
          doneSteps: 0,
          curStep: 0,
          stepLog: '[{"i":1}]',
          elapsed: const Duration(seconds: 2),
        ),
        isFalse,
      );
    });

    test('有暂停（或进行中）run 时不能开第二条；结束后才可再开', () async {
      final a = await _seedRoutine(db, name: 'A');
      final b = await _seedRoutine(db, name: 'B');
      final now = _today();
      final id = await RoutineDb.startRun(db, a, 3, now: now);
      // end_state='' 也算未结束
      await expectLater(RoutineDb.startRun(db, b, 3, now: now),
          throwsA(isA<UnfinishedRunException>()));
      await RoutineDb.checkpointRun(
        db,
        id,
        doneSteps: 1,
        totalSteps: 3,
        curStep: 1,
        timerEnd: 0,
        timerStep: -1,
        stepLog: jsonEncode([
          {'i': 1, 'at': now.toIso8601String()},
        ]),
      );
      // paused 同样占位
      await expectLater(RoutineDb.startRun(db, b, 3, now: now),
          throwsA(isA<UnfinishedRunException>()));
      final rows = await db.query('routine_runs');
      expect(rows.length, 1);

      // 结束本次（aborted）后可以开新的
      await RoutineDb.finishRun(db, id,
          doneSteps: 1,
          totalSteps: 3,
          completed: false,
          abortedAt: 2,
          feel: 2,
          abortReason: '晚点再做',
          endState: kEndAborted,
          stepLog: '',
          curStep: 1);
      final after = await RoutineDb.loadRun(db, id);
      expect(after!.endState, kEndAborted);
      expect(after.timerEnd, 0);
      expect(after.timerStep, -1);
      final id2 = await RoutineDb.startRun(db, b, 3, now: now);
      expect(id2, isNot(id));
      expect((await db.query('routine_runs')).length, 2);
    });

    test('30 分钟自动回首页前把未结束 run 记为 paused', () async {
      final def = await _seedRoutine(db);
      final now = _today();
      final id = await RoutineDb.startRun(db, def, 3, now: now);
      expect((await RoutineDb.loadRun(db, id))!.endState, '');
      await RoutineDb.pauseUnfinishedRuns(db, now: now);
      final run = await RoutineDb.loadRun(db, id);
      expect(run!.endState, kEndPaused);
      expect(run.endedAt, isEmpty);
    });
  });

  group('推荐去重 avoidId', () {
    test('A→B→A；只剩唯一候选时 A→A 放行', () {
      final a = _def(1, name: 'A', kind: 'drain'); // energy=1 时分数更高
      final b = _def(2, name: 'B', kind: 'neutral');
      final all = [a, b];
      final versions = {
        1: const RoutineVersion(routineId: 1, version: 1, steps: []),
        2: const RoutineVersion(routineId: 2, version: 1, steps: []),
      };
      final now = _today();
      final p0 = pickRoutine(
          all: all,
          versions: versions,
          runsToday: const [],
          energy: 1,
          now: now);
      expect(p0!.routine.id, 1);
      final p1 = pickRoutine(
          all: all,
          versions: versions,
          runsToday: const [],
          energy: 1,
          now: now,
          avoidId: 1);
      expect(p1!.routine.id, 2);
      expect(p1.others.map((e) => e.id), contains(1));
      final p2 = pickRoutine(
          all: all,
          versions: versions,
          runsToday: const [],
          energy: 1,
          now: now,
          avoidId: 2);
      expect(p2!.routine.id, 1);
      // 唯一候选：即使 avoidId 是它也放行
      final p3 = pickRoutine(
          all: [a],
          versions: versions,
          runsToday: const [],
          energy: 1,
          now: now,
          avoidId: 1);
      expect(p3!.routine.id, 1);
    });
  });

  group('执行页：暂停 / 继续 / 计时 / 误触', () {
    late Database db;
    late List<String> calls;
    late List<Map<String, dynamic>> callArgs;

    setUp(() async {
      db = await _memDb();
      calls = [];
      callArgs = [];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(EventReminders.channel, (call) async {
        calls.add(call.method);
        if (call.arguments is Map) {
          callArgs.add(Map<String, dynamic>.from(call.arguments as Map));
        }
        if (call.method == 'status') {
          return <String, bool>{
            'notifications': true,
            'exact': true,
            'fullscreen': true,
            'overlay': true,
            'battery': true,
          };
        }
        if (call.method == 'takeOpenedStep') return null;
        return true;
      });
    });
    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(EventReminders.channel, null);
      await db.close();
    });

    Widget host(Widget page) => MaterialApp(
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => Navigator.of(ctx)
                      .push(MaterialPageRoute(builder: (_) => page)),
                  child: const Text('go'),
                ),
              ),
            ),
          ),
        );

    // DB 操作在 testWidgets 的 fakeAsync 里直接 await 会卡住，统一走 runAsync。
    Future<T> io<T>(WidgetTester tester, Future<T> Function() fn) async {
      final r = await tester.runAsync(fn);
      if (r == null) {
        throw StateError('runAsync returned null');
      }
      return r;
    }

    Future<(RoutineDef, RoutineVersion)> seed(
      WidgetTester tester, {
      List<RoutineStep> steps = const [
        RoutineStep('第一步'),
        RoutineStep('第二步'),
        RoutineStep('第三步'),
      ],
    }) async {
      return io(tester, () async {
        final def = await _seedRoutine(db, steps: steps);
        final version =
            (await RoutineDb.loadVersion(db, def.id, def.activeVersion))!;
        return (def, version);
      });
    }

    Future<List<Map<String, Object?>>> allRuns(WidgetTester tester) =>
        io(tester, () => db.query('routine_runs'));

    // 页面里的 DB 调用是真实异步：让真实事件循环跑一会儿，再 pump 让 setState 生效。
    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)));
        await tester.pump();
      }
    }

    Future<void> closePage(WidgetTester tester) async {
      await tester.pageBack();
      await tester.pump();
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);
      await settle(tester);
    }

    testWidgets('每步完成/跳过立刻 checkpoint 成 paused；离开不写 ended_at', (tester) async {
      final (def, version) = await seed(tester);
      await tester.pumpWidget(host(RoutineRunPage(
        db: db,
        routine: def,
        version: version,
        quick: false,
        tier: 1,
        source: 'pick',
      )));
      await tester.tap(find.text('go'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await settle(tester);
      expect(find.text('第一步'), findsOneWidget);

      await tester.tap(find.text('这一步做完了'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      await settle(tester);

      final runs = await allRuns(tester);
      expect(runs.length, 1);
      var run = RoutineRun.fromRow(runs.single);
      expect(run.endState, kEndPaused);
      expect(run.doneSteps, 1);
      expect(run.curStep, 1);
      expect(run.endedAt, isEmpty);
      expect(run.stepLog.length, 1);

      // 第二步跳过 → cur_step=2，skipped=1，立刻 checkpoint
      expect(find.text('第二步'), findsOneWidget);
      await tester.tap(find.text('跳过'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      await settle(tester);
      run = RoutineRun.fromRow((await allRuns(tester)).single);
      expect(run.endState, kEndPaused);
      expect(run.doneSteps, 1);
      expect(run.curStep, 2);
      expect(run.skippedSteps, 1);
      expect(run.endedAt, isEmpty);
    });

    testWidgets('误触：新开 run 0 步无日志 10 秒内离开 → discard；且先放着已删除', (tester) async {
      final (def, version) = await seed(tester);
      await tester.pumpWidget(host(RoutineRunPage(
        db: db,
        routine: def,
        version: version,
        quick: false,
        tier: 1,
      )));
      await tester.tap(find.text('go'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await settle(tester);
      expect(find.text('先放着'), findsNothing);
      expect(find.text('跳过'), findsOneWidget);
      expect(find.text('这次不做了'), findsOneWidget);

      await closePage(tester);
      final run = RoutineRun.fromRow((await allRuns(tester)).single);
      expect(run.endState, kEndDiscard);
      expect(run.endedAt, isNotEmpty);
    });

    testWidgets('离开（有进度）= 暂停，不取消系统计时；续做仍是同一条 run', (tester) async {
      final (def, version) = await seed(tester, steps: const [
        RoutineStep('第一步', secs: 120),
        RoutineStep('第二步'),
      ]);
      await tester.pumpWidget(host(RoutineRunPage(
        db: db,
        routine: def,
        version: version,
        quick: false,
        tier: 1,
        source: 'pick',
      )));
      await tester.tap(find.text('go'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await settle(tester);

      await tester.tap(find.text('这一步做完了'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      await settle(tester);
      var run = RoutineRun.fromRow((await allRuns(tester)).single);
      expect(run.endState, kEndPaused);
      expect(run.curStep, 1);

      // 离开 = 暂停，不写 ended_at，也不取消系统计时
      calls.clear();
      await closePage(tester);
      run = RoutineRun.fromRow((await allRuns(tester)).single);
      expect(run.endState, kEndPaused);
      expect(run.endedAt, isEmpty);
      expect(calls.contains('cancelStepTimer'), isFalse);

      // 续做：从第 2 步开始，不新建 run
      calls.clear();
      await tester.pumpWidget(host(RoutineRunPage(
        db: db,
        routine: def,
        version: version,
        quick: false,
        tier: 1,
        source: run.source,
        resumeRun: run,
      )));
      await tester.tap(find.text('go'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      await settle(tester);
      expect(find.text('第二步'), findsOneWidget);
      final rows = await allRuns(tester);
      expect(rows.length, 1);
      expect((rows.single['id'] as num).toInt(), run.id);
      expect((rows.single['cur_step'] as num).toInt(), 1);
    });

    testWidgets('计时未过期续做：重新排系统闹钟（带 runId）并走倒计时', (tester) async {
      final (def, version) = await seed(tester, steps: const [
        RoutineStep('第一步', secs: 120),
      ]);
      final now = DateTime.now();
      final timerEnd =
          now.add(const Duration(seconds: 90)).millisecondsSinceEpoch;
      final runId = await io(tester, () async {
        final id = await RoutineDb.startRun(db, def, 1, now: now);
        await RoutineDb.checkpointRun(
          db,
          id,
          doneSteps: 0,
          totalSteps: 1,
          curStep: 0,
          timerEnd: timerEnd,
          timerStep: 0,
          stepLog: '',
        );
        return id;
      });
      final run = await io(tester, () => RoutineDb.loadRun(db, runId));
      calls.clear();
      callArgs.clear();
      await tester.pumpWidget(host(RoutineRunPage(
        db: db,
        routine: def,
        version: version,
        quick: false,
        tier: 1,
        resumeRun: run,
      )));
      await tester.tap(find.text('go'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await settle(tester);

      expect(calls.contains('startStepTimer'), isTrue);
      final startArg =
          callArgs.firstWhere((e) => e.containsKey('runId'), orElse: () => {});
      expect(startArg['runId'], runId);
      expect(find.textContaining(':'), findsWidgets); // 倒计时在走
      expect(find.text('计时已到'), findsNothing);

      // 离开（暂停）不取消系统计时
      calls.clear();
      await closePage(tester);
      expect(calls.contains('cancelStepTimer'), isFalse);
      final after = await io(tester, () => RoutineDb.loadRun(db, runId));
      expect(after!.endState, kEndPaused);
      expect(after.timerEnd, timerEnd);
      expect(after.timerStep, 0);
    });

    testWidgets('计时已过期续做：显示计时已到，不重复排闹钟 / 不重复响', (tester) async {
      final (def, version) = await seed(tester, steps: const [
        RoutineStep('第一步', secs: 120),
      ]);
      final now = DateTime.now();
      final timerEnd =
          now.subtract(const Duration(seconds: 20)).millisecondsSinceEpoch;
      final runId = await io(tester, () async {
        final id = await RoutineDb.startRun(db, def, 1, now: now);
        await RoutineDb.checkpointRun(
          db,
          id,
          doneSteps: 0,
          totalSteps: 1,
          curStep: 0,
          timerEnd: timerEnd,
          timerStep: 0,
          stepLog: '',
        );
        return id;
      });
      final run = await io(tester, () => RoutineDb.loadRun(db, runId));
      calls.clear();
      callArgs.clear();
      await tester.pumpWidget(host(RoutineRunPage(
        db: db,
        routine: def,
        version: version,
        quick: false,
        tier: 1,
        resumeRun: run,
      )));
      await tester.tap(find.text('go'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await settle(tester);
      expect(find.text('计时已到'), findsWidgets);
      expect(calls.contains('startStepTimer'), isFalse);
      expect(calls.contains('ringNow'), isFalse);
      final rows = await allRuns(tester);
      expect(rows.length, 1);
    });

    testWidgets('原版本缺失：openResumeRun 过期成 unset，不打开页面', (tester) async {
      final def = await io(tester, () => _seedRoutine(db));
      final now = DateTime.now();
      final today = _dateKeyOf(now);
      final rid = await io(tester, () async {
        return db.insert('routine_runs', {
          'routine_id': def.id,
          'version': 9,
          'date': today,
          'started_at': now.toIso8601String(),
          'total_steps': 3,
          'cur_step': 1,
          'timer_end': 0,
          'timer_step': -1,
          'end_state': kEndPaused,
        });
      });
      final run = await io(tester, () => RoutineDb.loadRun(db, rid));
      late BuildContext ctx;
      await tester.pumpWidget(MaterialApp(
        home: Builder(builder: (c) {
          ctx = c;
          return const Scaffold(body: SizedBox());
        }),
      ));
      final res = await io(tester, () => openResumeRun(ctx, db, run!));
      expect(res, isFalse);
      final after = await io(tester, () => RoutineDb.loadRun(db, rid));
      expect(after!.endState, kEndUnset);
    });

    testWidgets('不做了：原因里有「晚点再做」，结束本次记 aborted', (tester) async {
      final (def, version) = await seed(tester);
      await tester.pumpWidget(host(RoutineRunPage(
        db: db,
        routine: def,
        version: version,
        quick: false,
        tier: 1,
      )));
      await tester.tap(find.text('go'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await settle(tester);
      await tester.tap(find.text('这一步做完了'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      await settle(tester);
      await tester.tap(find.text('这次不做了'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await settle(tester);
      expect(find.text('晚点再做'), findsOneWidget);
      await tester.tap(find.text('晚点再做'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await settle(tester);
      final run = RoutineRun.fromRow((await allRuns(tester)).single);
      expect(run.endState, kEndAborted);
      expect(run.abortReason, '晚点再做');
      expect(run.endedAt, isNotEmpty);
      expect(run.timerEnd, 0);
    });

    test('先放着入口与 _park 已从执行页删除', () {
      final src = File('lib/routine_page.dart').readAsStringSync();
      expect(src.contains('先放着'), isFalse);
      expect(src.contains('_park'), isFalse);
      expect(src.contains('晚点再做'), isTrue);
    });
  });
}
